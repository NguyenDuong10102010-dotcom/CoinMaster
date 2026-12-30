#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <mach/mach_time.h>
#import <pthread.h>
#import <sched.h>
#import <string.h>
#import <math.h>
#import <stdint.h>
#import <stdbool.h>

// ===================== IOHID PRIVATE API (extern, không cần header) =====================
typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;
typedef struct __IOHIDEvent *IOHIDEventRef;

extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern void IOHIDEventSystemClientDispatchEvent(IOHIDEventSystemClientRef client, IOHIDEventRef event);
extern IOHIDEventRef IOHIDEventCreateDigitizerFingerEvent(
    CFAllocatorRef allocator,
    uint64_t timeStamp,
    uint32_t index,
    uint32_t identity,
    uint32_t eventMask,
    double x, double y, double z,
    double tipPressure, double twist,
    bool range, bool touch,
    uint32_t options
);

#define kIOHIDDigitizerEventRange    (1 << 0)
#define kIOHIDDigitizerEventTouch    (1 << 1)
#define kIOHIDDigitizerEventPosition (1 << 2)

// ===================== DATA MODEL =====================
@interface ACPoint : NSObject
@property (nonatomic, assign) CGPoint position;
@property (nonatomic, assign) BOOL enabled;
+ (instancetype)pointWithCGPoint:(CGPoint)pt;
@end
@implementation ACPoint
+ (instancetype)pointWithCGPoint:(CGPoint)pt {
    ACPoint *p = [ACPoint new];
    p.position = pt;
    p.enabled = YES;
    return p;
}
@end

// ===================== AUTO CLICK ENGINE =====================
@interface ACEngine : NSObject {
    IOHIDEventSystemClientRef _hidClient;
    NSThread *_workerThread;
    mach_timebase_info_data_t _timebase;
    uint64_t _currentIndex;
    BOOL _shouldRun;
}
@property (nonatomic, assign) double intervalMs;
@property (nonatomic, assign) BOOL simultaneousMode;
@property (nonatomic, assign, readonly) BOOL isRunning;
@property (nonatomic, assign) uint64_t totalClicks;
@property (nonatomic, strong) NSMutableArray<ACPoint *> *points;
+ (instancetype)shared;
- (void)addPoint:(CGPoint)pt;
- (void)removePointAtIndex:(NSUInteger)index;
- (void)clearPoints;
- (void)togglePointAtIndex:(NSUInteger)index;
- (void)start;
- (void)stop;
@end

@implementation ACEngine

+ (instancetype)shared {
    static ACEngine *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [ACEngine new]; });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _intervalMs = 0.5;
        _simultaneousMode = NO;
        _points = [NSMutableArray array];
        _shouldRun = NO;
        _totalClicks = 0;
        _currentIndex = 0;
        mach_timebase_info(&_timebase);
        _hidClient = IOHIDEventSystemClientCreate(kCFAllocatorDefault);

        NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:@"ClkZypainPoints"];
        for (NSString *str in saved) {
            CGPoint pt = CGPointFromString(str);
            [_points addObject:[ACPoint pointWithCGPoint:pt]];
        }
        if (_points.count == 0) {
            CGSize sz = UIScreen.mainScreen.bounds.size;
            [_points addObject:[ACPoint pointWithCGPoint:CGPointMake(sz.width * 0.5, sz.height * 0.78)]];
        }
    }
    return self;
}

- (void)savePoints {
    NSMutableArray *arr = [NSMutableArray array];
    for (ACPoint *p in self.points) [arr addObject:NSStringFromCGPoint(p.position)];
    [[NSUserDefaults standardUserDefaults] setObject:arr forKey:@"ClkZypainPoints"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
- (void)addPoint:(CGPoint)pt { [self.points addObject:[ACPoint pointWithCGPoint:pt]]; [self savePoints]; }
- (void)removePointAtIndex:(NSUInteger)i { if (i < self.points.count) { [self.points removeObjectAtIndex:i]; [self savePoints]; } }
- (void)clearPoints { [self.points removeAllObjects]; [self savePoints]; }
- (void)togglePointAtIndex:(NSUInteger)i { if (i < self.points.count) { self.points[i].enabled = !self.points[i].enabled; [self savePoints]; } }

- (uint64_t)nsToMach:(uint64_t)ns { return (ns * _timebase.denom) / _timebase.numer; }

- (void)sendTouchAtPoint:(CGPoint)pt isDown:(BOOL)isDown timestamp:(uint64_t)ts {
    CGSize screen = UIScreen.mainScreen.bounds.size;
    double nx = pt.x / screen.width;
    double ny = pt.y / screen.height;
    uint32_t mask = kIOHIDDigitizerEventRange | kIOHIDDigitizerEventTouch | kIOHIDDigitizerEventPosition;
    IOHIDEventRef ev = IOHIDEventCreateDigitizerFingerEvent(
        kCFAllocatorDefault, ts, 1, 2, mask,
        nx, ny, 0.0,
        isDown ? 1.0 : 0.0, 0.0,
        isDown, isDown, 0);
    if (ev && _hidClient) {
        IOHIDEventSystemClientDispatchEvent(_hidClient, ev);
        CFRelease(ev);
    }
}

- (void)performClickAtPoint:(CGPoint)pt {
    uint64_t now = mach_absolute_time();
    uint64_t upOffset = [self nsToMach:100000];
    [self sendTouchAtPoint:pt isDown:YES timestamp:now];
    [self sendTouchAtPoint:pt isDown:NO timestamp:now + upOffset];
}

- (void)workerLoop {
    pthread_setname_np("com.zypain.clkloop");
    struct sched_param sp;
    memset(&sp, 0, sizeof(sp));
    sp.sched_priority = 63;
    pthread_setschedparam(pthread_self(), SCHED_FIFO, &sp);

    uint64_t nextFire = mach_absolute_time();
    while (_shouldRun) {
        @autoreleasepool {
            double ms = MAX(0.5, self.intervalMs);
            uint64_t intervalMach = MAX([self nsToMach:(uint64_t)(ms * 1000000.0)], 1);

            if (_points.count > 0) {
                if (self.simultaneousMode) {
                    for (ACPoint *p in _points) if (p.enabled) [self performClickAtPoint:p.position];
                    _totalClicks += 1;
                } else {
                    NSUInteger count = _points.count;
                    for (NSUInteger i = 0; i < count; i++) {
                        NSUInteger idx = (_currentIndex + i) % count;
                        ACPoint *p = _points[idx];
                        if (p.enabled) {
                            [self performClickAtPoint:p.position];
                            _currentIndex = (idx + 1) % count;
                            _totalClicks += 1;
                            break;
                        }
                    }
                }
            }
            nextFire += intervalMach;
            mach_wait_until(nextFire);
            if (mach_absolute_time() > nextFire + intervalMach * 4) nextFire = mach_absolute_time();
        }
    }
}

- (void)start {
    if (_shouldRun) return;
    _shouldRun = YES;
    _workerThread = [[NSThread alloc] initWithTarget:self selector:@selector(workerLoop) object:nil];
    _workerThread.qualityOfService = NSQualityOfServiceUserInteractive;
    [_workerThread start];
}
- (void)stop { _shouldRun = NO; _workerThread = nil; }
- (BOOL)isRunning { return _shouldRun; }
@end

// ===================== PASS-THROUGH WINDOW =====================
@interface ACPassWindow : UIWindow
@end
@implementation ACPassWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    if (v == self || v == self.rootViewController.view) return nil;
    return v;
}
@end

// ===================== OVERLAY UI =====================
#define COLOR_PARCHMENT  [UIColor colorWithRed:0.96 green:0.88 blue:0.76 alpha:1.0]
#define COLOR_WOOD       [UIColor colorWithRed:0.55 green:0.30 blue:0.14 alpha:1.0]
#define COLOR_CARD       [UIColor colorWithRed:1.00 green:0.97 blue:0.92 alpha:1.0]
#define COLOR_TEXT       [UIColor colorWithRed:0.48 green:0.24 blue:0.11 alpha:1.0]
#define COLOR_QUAY       [UIColor colorWithRed:0.88 green:0.29 blue:0.13 alpha:1.0]
#define COLOR_QUAY_DARK  [UIColor colorWithRed:0.68 green:0.19 blue:0.07 alpha:1.0]
#define COLOR_GOLD       [UIColor colorWithRed:0.98 green:0.78 blue:0.22 alpha:1.0]
#define COLOR_GREEN      [UIColor colorWithRed:0.25 green:0.68 blue:0.34 alpha:1.0]

@interface ACOverlay : NSObject
@property (nonatomic, strong) ACPassWindow *window;
@property (nonatomic, strong) UIButton *floatingButton;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *speedValueLabel;
@property (nonatomic, strong) UISlider *speedSlider;
@property (nonatomic, strong) UISegmentedControl *modeSegment;
@property (nonatomic, strong) UIScrollView *pointsScroll;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, strong) NSTimer *uiTimer;
@property (nonatomic, strong) UIView *captureView;
+ (instancetype)shared;
- (void)show;
@end

@implementation ACOverlay
+ (instancetype)shared {
    static ACOverlay *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [ACOverlay new]; });
    return inst;
}

- (void)show {
    if (self.window) { self.window.hidden = NO; return; }

    UIWindowScene *scene = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]]) { scene = (UIWindowScene *)s; break; }
    }
    if (!scene) {
        scene = [UIApplication sharedApplication].windows.firstObject.windowScene;
    }
    if (!scene) return;

    self.window = [[ACPassWindow alloc] initWithWindowScene:scene];
    self.window.frame = UIScreen.mainScreen.bounds;
    self.window.windowLevel = UIWindowLevelAlert + 2000;
    self.window.backgroundColor = UIColor.clearColor;
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = UIColor.clearColor;
    self.window.rootViewController = vc;
    self.window.hidden = NO;

    [self buildFloatingButton];
    [self buildPanel];
    self.panel.hidden = YES;
    self.uiTimer = [NSTimer scheduledTimerWithTimeInterval:0.15 target:self selector:@selector(refreshStatus) userInfo:nil repeats:YES];
}

- (UIButton *)tileBtn:(NSString *)title frame:(CGRect)frame {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = frame;
    b.backgroundColor = COLOR_CARD;
    b.layer.cornerRadius = 14;
    b.layer.borderWidth = 2.5;
    b.layer.borderColor = [UIColor colorWithRed:0.76 green:0.58 blue:0.38 alpha:1].CGColor;
    b.layer.shadowColor = UIColor.blackColor.CGColor;
    b.layer.shadowOpacity = 0.18;
    b.layer.shadowOffset = CGSizeMake(0, 3);
    b.layer.shadowRadius = 2;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:COLOR_TEXT forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    return b;
}

- (void)buildFloatingButton {
    CGFloat sz = 62;
    self.floatingButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.floatingButton.frame = CGRectMake(UIScreen.mainScreen.bounds.size.width - sz - 12,
                                           UIScreen.mainScreen.bounds.size.height * 0.55, sz, sz);
    self.floatingButton.backgroundColor = COLOR_WOOD;
    self.floatingButton.layer.cornerRadius = sz / 2.0;
    self.floatingButton.layer.borderWidth = 4;
    self.floatingButton.layer.borderColor = COLOR_GOLD.CGColor;
    self.floatingButton.layer.shadowColor = UIColor.blackColor.CGColor;
    self.floatingButton.layer.shadowOpacity = 0.4;
    self.floatingButton.layer.shadowOffset = CGSizeMake(0, 3);
    [self.floatingButton setTitle:@"🕯️" forState:UIControlStateNormal];
    self.floatingButton.titleLabel.font = [UIFont systemFontOfSize:28];
    [self.floatingButton addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.window.rootViewController.view addSubview:self.floatingButton];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragFloating:)];
    [self.floatingButton addGestureRecognizer:pan];
}

- (void)dragFloating:(UIPanGestureRecognizer *)pan {
    CGPoint t = [pan translationInView:self.window];
    CGPoint c = self.floatingButton.center;
    c.x += t.x; c.y += t.y;
    CGSize b = UIScreen.mainScreen.bounds.size;
    c.x = MAX(34, MIN(b.width - 34, c.x));
    c.y = MAX(34, MIN(b.height - 34, c.y));
    self.floatingButton.center = c;
    [pan setTranslation:CGPointZero inView:self.window];
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) [self reloadPointsUI];
}

- (void)buildPanel {
    CGFloat w = MIN(UIScreen.mainScreen.bounds.size.width - 24, 370);
    CGFloat h = 560;
    CGRect screen = UIScreen.mainScreen.bounds;
    self.panel = [[UIView alloc] initWithFrame:CGRectMake((screen.size.width - w)/2, (screen.size.height - h)/2, w, h)];
    self.panel.backgroundColor = COLOR_PARCHMENT;
    self.panel.layer.cornerRadius = 20;
    self.panel.layer.borderWidth = 5;
    self.panel.layer.borderColor = COLOR_WOOD.CGColor;
    self.panel.layer.shadowColor = UIColor.blackColor.CGColor;
    self.panel.layer.shadowOpacity = 0.55;
    self.panel.layer.shadowOffset = CGSizeMake(0, 6);
    self.panel.layer.shadowRadius = 10;
    [self.window.rootViewController.view addSubview:self.panel];

    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 56)];
    header.backgroundColor = COLOR_WOOD;
    header.layer.cornerRadius = 14;
    header.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    [self.panel addSubview:header];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(16, 10, w - 80, 36)];
    title.text = @"ClkZypain";
    title.textColor = COLOR_GOLD;
    title.font = [UIFont boldSystemFontOfSize:26];
    title.shadowColor = UIColor.blackColor;
    title.shadowOffset = CGSizeMake(0, 2);
    [header addSubview:title];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    closeBtn.frame = CGRectMake(w - 52, 12, 36, 32);
    closeBtn.backgroundColor = COLOR_QUAY;
    closeBtn.layer.cornerRadius = 10;
    [closeBtn setTitle:@"—" forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:20];
    [closeBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:closeBtn];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 64, w - 32, 26)];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.textColor = COLOR_TEXT;
    self.statusLabel.font = [UIFont boldSystemFontOfSize:14];
    [self.panel addSubview:self.statusLabel];

    self.speedValueLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 96, w - 32, 24)];
    self.speedValueLabel.text = @"Tốc độ: 0.5 ms (2000 Hz)";
    self.speedValueLabel.textAlignment = NSTextAlignmentCenter;
    self.speedValueLabel.textColor = COLOR_TEXT;
    self.speedValueLabel.font = [UIFont boldSystemFontOfSize:15];
    [self.panel addSubview:self.speedValueLabel];

    self.speedSlider = [[UISlider alloc] initWithFrame:CGRectMake(16, 124, w - 32, 30)];
    self.speedSlider.minimumValue = 0.0;
    self.speedSlider.maximumValue = 1.0;
    self.speedSlider.value = 0.0;
    self.speedSlider.minimumTrackTintColor = COLOR_QUAY;
    self.speedSlider.maximumTrackTintColor = [UIColor colorWithWhite:0.75 alpha:1];
    [self.speedSlider addTarget:self action:@selector(speedChanged) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.speedSlider];

    NSArray *presets = @[@"0.5ms", @"1ms", @"5ms", @"10ms", @"50ms", @"100ms"];
    CGFloat bw = (w - 32 - 25) / 6.0;
    for (int i = 0; i < presets.count; i++) {
        UIButton *b = [self tileBtn:presets[i] frame:CGRectMake(16 + i*(bw+5), 158, bw, 34)];
        b.titleLabel.font = [UIFont boldSystemFontOfSize:11];
        b.tag = 100 + i;
        [b addTarget:self action:@selector(presetTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.panel addSubview:b];
    }

    self.modeSegment = [[UISegmentedControl alloc] initWithItems:@[@"Luân phiên", @"Cùng lúc"]];
    self.modeSegment.frame = CGRectMake(16, 202, w - 32, 34);
    self.modeSegment.selectedSegmentIndex = [ACEngine shared].simultaneousMode ? 1 : 0;
    self.modeSegment.selectedSegmentTintColor = COLOR_QUAY;
    [self.modeSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: COLOR_TEXT, NSFontAttributeName: [UIFont boldSystemFontOfSize:14]} forState:UIControlStateNormal];
    [self.modeSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: UIColor.whiteColor, NSFontAttributeName: [UIFont boldSystemFontOfSize:14]} forState:UIControlStateSelected];
    [self.modeSegment addTarget:self action:@selector(modeChanged) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.modeSegment];

    UIButton *addBtn = [self tileBtn:@"+ Thêm Điểm" frame:CGRectMake(16, 246, 120, 36)];
    addBtn.backgroundColor = COLOR_GOLD;
    [addBtn addTarget:self action:@selector(startCapturePoint) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:addBtn];

    UIButton *clearBtn = [self tileBtn:@"Xóa hết" frame:CGRectMake(w - 106, 246, 90, 36)];
    clearBtn.backgroundColor = COLOR_QUAY;
    [clearBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [clearBtn addTarget:self action:@selector(clearAllPoints) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:clearBtn];

    self.pointsScroll = [[UIScrollView alloc] initWithFrame:CGRectMake(16, 290, w - 32, 152)];
    self.pointsScroll.backgroundColor = [UIColor colorWithWhite:1 alpha:0.45];
    self.pointsScroll.layer.cornerRadius = 12;
    self.pointsScroll.layer.borderWidth = 1.5;
    self.pointsScroll.layer.borderColor = [UIColor colorWithRed:0.72 green:0.55 blue:0.36 alpha:1].CGColor;
    [self.panel addSubview:self.pointsScroll];

    self.actionButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.actionButton.frame = CGRectMake(28, 456, w - 56, 72);
    self.actionButton.backgroundColor = COLOR_QUAY;
    self.actionButton.layer.cornerRadius = 22;
    self.actionButton.layer.borderWidth = 4;
    self.actionButton.layer.borderColor = COLOR_QUAY_DARK.CGColor;
    self.actionButton.layer.shadowColor = UIColor.blackColor.CGColor;
    self.actionButton.layer.shadowOpacity = 0.4;
    self.actionButton.layer.shadowOffset = CGSizeMake(0, 5);
    [self.actionButton setTitle:@"QUAY (BẬT AUTO)" forState:UIControlStateNormal];
    [self.actionButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.actionButton.titleLabel.font = [UIFont boldSystemFontOfSize:22];
    [self.actionButton addTarget:self action:@selector(toggleAuto) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:self.actionButton];

    [self reloadPointsUI];
}

- (void)speedChanged {
    double v = self.speedSlider.value;
    double ms = 0.5 * pow(2000.0, v);
    ms = (ms < 1.0) ? round(ms * 10.0) / 10.0 : round(ms);
    [ACEngine shared].intervalMs = ms;
    [self updateSpeedLabel];
}
- (void)presetTapped:(UIButton *)sender {
    NSArray *values = @[@0.5, @1.0, @5.0, @10.0, @50.0, @100.0];
    [ACEngine shared].intervalMs = [values[sender.tag - 100] doubleValue];
    [self updateSpeedLabel];
}
- (void)updateSpeedLabel {
    double ms = [ACEngine shared].intervalMs;
    double hz = 1000.0 / MAX(0.5, ms);
    self.speedValueLabel.text = [NSString stringWithFormat:@"Tốc độ: %.1f ms (%.0f Hz)", ms, hz];
}
- (void)modeChanged { [ACEngine shared].simultaneousMode = (self.modeSegment.selectedSegmentIndex == 1); }

- (void)toggleAuto {
    ACEngine *eng = [ACEngine shared];
    if (eng.isRunning) {
        [eng stop];
        [self.actionButton setTitle:@"QUAY (BẬT AUTO)" forState:UIControlStateNormal];
        self.actionButton.backgroundColor = COLOR_QUAY;
    } else {
        if (eng.points.count == 0) return;
        [eng start];
        [self.actionButton setTitle:@"ĐANG CHẠY - BẤM DỪNG" forState:UIControlStateNormal];
        self.actionButton.backgroundColor = COLOR_GREEN;
    }
    [self refreshStatus];
}

- (void)refreshStatus {
    ACEngine *eng = [ACEngine shared];
    self.statusLabel.text = [NSString stringWithFormat:@"%@ | Tổng click: %llu", eng.isRunning ? @"● ĐANG CHẠY" : @"○ ĐÃ DỪNG", eng.totalClicks];
    self.statusLabel.textColor = eng.isRunning ? COLOR_GREEN : COLOR_TEXT;
}

- (void)reloadPointsUI {
    for (UIView *v in self.pointsScroll.subviews) [v removeFromSuperview];
    ACEngine *eng = [ACEngine shared];
    CGFloat y = 8;
    for (int i = 0; i < eng.points.count; i++) {
        ACPoint *p = eng.points[i];
        UIView *row = [[UIView alloc] initWithFrame:CGRectMake(8, y, self.pointsScroll.bounds.size.width - 16, 40)];
        row.backgroundColor = COLOR_CARD;
        row.layer.cornerRadius = 10;
        row.layer.borderWidth = 1.5;
        row.layer.borderColor = [UIColor colorWithRed:0.76 green:0.58 blue:0.38 alpha:1].CGColor;
        [self.pointsScroll addSubview:row];

        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(10, 0, row.bounds.size.width - 110, 40)];
        lbl.text = [NSString stringWithFormat:@"#%d  (%.0f, %.0f)", i+1, p.position.x, p.position.y];
        lbl.textColor = COLOR_TEXT;
        lbl.font = [UIFont boldSystemFontOfSize:13];
        [row addSubview:lbl];

        UIButton *toggle = [UIButton buttonWithType:UIButtonTypeCustom];
        toggle.frame = CGRectMake(row.bounds.size.width - 96, 6, 44, 28);
        toggle.backgroundColor = p.enabled ? COLOR_GREEN : [UIColor grayColor];
        toggle.layer.cornerRadius = 8;
        [toggle setTitle:p.enabled ? @"ON" : @"OFF" forState:UIControlStateNormal];
        toggle.titleLabel.font = [UIFont boldSystemFontOfSize:12];
        toggle.tag = i;
        [toggle addTarget:self action:@selector(rowToggleTapped:) forControlEvents:UIControlEventTouchUpInside];
        [row addSubview:toggle];

        UIButton *del = [UIButton buttonWithType:UIButtonTypeCustom];
        del.frame = CGRectMake(row.bounds.size.width - 46, 6, 38, 28);
        del.backgroundColor = COLOR_QUAY;
        del.layer.cornerRadius = 8;
        [del setTitle:@"✕" forState:UIControlStateNormal];
        del.titleLabel.font = [UIFont boldSystemFontOfSize:14];
        del.tag = i;
        [del addTarget:self action:@selector(rowDeleteTapped:) forControlEvents:UIControlEventTouchUpInside];
        [row addSubview:del];

        y += 46;
    }
    self.pointsScroll.contentSize = CGSizeMake(self.pointsScroll.bounds.size.width, MAX(y, self.pointsScroll.bounds.size.height));
}

- (void)rowToggleTapped:(UIButton *)sender { [[ACEngine shared] togglePointAtIndex:sender.tag]; [self reloadPointsUI]; }
- (void)rowDeleteTapped:(UIButton *)sender { [[ACEngine shared] removePointAtIndex:sender.tag]; [self reloadPointsUI]; }
- (void)clearAllPoints { [[ACEngine shared] clearPoints]; [self reloadPointsUI]; }

- (void)startCapturePoint {
    self.panel.hidden = YES;
    self.captureView = [[UIView alloc] initWithFrame:self.window.bounds];
    self.captureView.backgroundColor = [UIColor colorWithRed:0 green:0.2 blue:0.4 alpha:0.35];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(captureTapped:)];
    [self.captureView addGestureRecognizer:tap];

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(20, UIScreen.mainScreen.bounds.size.height/2 - 40, UIScreen.mainScreen.bounds.size.width - 40, 80)];
    hint.numberOfLines = 2;
    hint.textAlignment = NSTextAlignmentCenter;
    hint.text = @"CHẠM VÀO VỊ TRÍ MUỐN CLICK\n(Chạm bất kỳ đâu trên màn hình)";
    hint.textColor = COLOR_GOLD;
    hint.font = [UIFont boldSystemFontOfSize:18];
    hint.backgroundColor = [UIColor colorWithWhite:0 alpha:0.65];
    hint.layer.cornerRadius = 14;
    hint.layer.masksToBounds = YES;
    [self.captureView addSubview:hint];
    [self.window.rootViewController.view addSubview:self.captureView];
}

- (void)captureTapped:(UITapGestureRecognizer *)tap {
    CGPoint pt = [tap locationInView:self.window];
    [[ACEngine shared] addPoint:pt];
    [self.captureView removeFromSuperview];
    self.captureView = nil;
    self.panel.hidden = NO;
    [self reloadPointsUI];
}
@end

// ===================== ENTRY (thay cho %ctor) =====================
__attribute__((constructor))
static void ClkZypain_Init(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[ACOverlay shared] show];
    });
}