#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Vision/Vision.h>
#import <mach/mach_time.h>
#import <pthread.h>
#import <sched.h>
#import <string.h>
#import <math.h>
#import <stdint.h>
#import <stdbool.h>
#import <objc/runtime.h>
#import <objc/message.h>

// ===================== IOHID PRIVATE API =====================
typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;
typedef struct __IOHIDEvent *IOHIDEventRef;
extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern void IOHIDEventSystemClientDispatchEvent(IOHIDEventSystemClientRef client, IOHIDEventRef event);
extern IOHIDEventRef IOHIDEventCreateDigitizerFingerEvent(
    CFAllocatorRef a, uint64_t ts, uint32_t idx, uint32_t id, uint32_t mask,
    double x, double y, double z, double p, double t, bool r, bool tt, uint32_t o);
#define kIOHIDRange (1<<0)
#define kIOHIDTouch (1<<1)
#define kIOHIDPos   (1<<2)

static double rnd(double a, double b) {
    return a + (arc4random_uniform(100000) / 100000.0) * (b - a);
}

// ===================== DATA =====================
@interface ACPoint : NSObject
@property (nonatomic, assign) CGPoint position;
@property (nonatomic, assign) BOOL enabled;
+ (instancetype)pointWithCGPoint:(CGPoint)pt;
@end
@implementation ACPoint
+ (instancetype)pointWithCGPoint:(CGPoint)pt {
    ACPoint *p = [ACPoint new]; p.position = pt; p.enabled = YES; return p;
}
@end

// ===================== ENGINE =====================
typedef NS_ENUM(NSInteger, ACDispatchMode) {
    ACDispatchModeUIKit = 0,
    ACDispatchModeIOHID = 1
};

@interface ACEngine : NSObject {
    IOHIDEventSystemClientRef _hidClient;
    NSThread *_workerThread;
    mach_timebase_info_data_t _tb;
    uint64_t _idx;
    BOOL _running;
    uint64_t _sinceBreak;
}
@property (nonatomic, assign) double intervalMs;
@property (nonatomic, assign) BOOL simultaneousMode;
@property (nonatomic, assign) ACDispatchMode mode;
@property (nonatomic, assign) BOOL humanize;
@property (nonatomic, assign, readonly) BOOL isRunning;
@property (nonatomic, assign) uint64_t totalClicks;
@property (nonatomic, strong) NSMutableArray<ACPoint *> *points;
+ (instancetype)shared;
- (void)addPoint:(CGPoint)pt;
- (void)removePointAtIndex:(NSUInteger)i;
- (void)clearPoints;
- (void)togglePointAtIndex:(NSUInteger)i;
- (void)start;
- (void)stop;
- (void)performOneClick:(CGPoint)basePt;
@end

@implementation ACEngine

+ (instancetype)shared {
    static ACEngine *inst; static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [ACEngine new]; });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _intervalMs = 120.0;
        _simultaneousMode = NO;
        _mode = ACDispatchModeUIKit;
        _humanize = YES;
        _points = [NSMutableArray array];
        _running = NO;
        _totalClicks = 0;
        _idx = 0;
        _sinceBreak = 0;
        mach_timebase_info(&_tb);
        _hidClient = IOHIDEventSystemClientCreate(kCFAllocatorDefault);

        NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:@"ClkZypainPoints"];
        for (NSString *s in saved) [_points addObject:[ACPoint pointWithCGPoint:CGPointFromString(s)]];
        if (_points.count == 0) {
            CGSize sz = UIScreen.mainScreen.bounds.size;
            [_points addObject:[ACPoint pointWithCGPoint:CGPointMake(sz.width * 0.5, sz.height * 0.78)]];
        }
    }
    return self;
}

- (void)savePoints {
    NSMutableArray *a = [NSMutableArray array];
    for (ACPoint *p in self.points) [a addObject:NSStringFromCGPoint(p.position)];
    [[NSUserDefaults standardUserDefaults] setObject:a forKey:@"ClkZypainPoints"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
- (void)addPoint:(CGPoint)pt { [self.points addObject:[ACPoint pointWithCGPoint:pt]]; [self savePoints]; }
- (void)removePointAtIndex:(NSUInteger)i { if (i < self.points.count) { [self.points removeObjectAtIndex:i]; [self savePoints]; } }
- (void)clearPoints { [self.points removeAllObjects]; [self savePoints]; }
- (void)togglePointAtIndex:(NSUInteger)i { if (i < self.points.count) { self.points[i].enabled = !self.points[i].enabled; [self savePoints]; } }

- (uint64_t)ns2mach:(uint64_t)ns { return (ns * _tb.denom) / _tb.numer; }

- (UIWindow *)keyWin {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)s;
        for (UIWindow *w in ws.windows) if (w.isKeyWindow && w.windowLevel == UIWindowLevelNormal) return w;
        if (ws.windows.count) return ws.windows.firstObject;
    }
    return UIApplication.sharedApplication.windows.firstObject;
}

- (UITouch *)makeTouch:(UIWindow *)win view:(UIView *)view pt:(CGPoint)pt phase:(UITouchPhase)phase {
    UITouch *t = [[UITouch alloc] init];
    SEL sw = NSSelectorFromString(@"setWindow:");
    if ([t respondsToSelector:sw]) ((void(*)(id,SEL,id))objc_msgSend)(t, sw, win);
    SEL sv = NSSelectorFromString(@"setView:");
    if ([t respondsToSelector:sv]) ((void(*)(id,SEL,id))objc_msgSend)(t, sv, view);
    SEL sl = NSSelectorFromString(@"_setLocationInWindow:resetPrevious:");
    if ([t respondsToSelector:sl]) {
        NSMethodSignature *sig = [t methodSignatureForSelector:sl];
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = t; inv.selector = sl;
        CGPoint p = pt; BOOL r = YES;
        [inv setArgument:&p atIndex:2]; [inv setArgument:&r atIndex:3];
        [inv invoke];
    }
    [t setValue:@(phase) forKey:@"_phase"];
    [t setValue:@(1) forKey:@"_tapCount"];
    [t setValue:@([NSProcessInfo processInfo].systemUptime) forKey:@"_timestamp"];
    [t setValue:@(0) forKey:@"_edgeType"];
    return t;
}

- (UIEvent *)wrapTouch:(UITouch *)touch {
    UIEvent *e = [[UIEvent alloc] init];
    SEL sa = NSSelectorFromString(@"_addTouch:forDelayedDelivery:");
    if ([e respondsToSelector:sa]) {
        NSMethodSignature *sig = [e methodSignatureForSelector:sa];
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = e; inv.selector = sa;
        [inv setArgument:&touch atIndex:2];
        BOOL d = NO; [inv setArgument:&d atIndex:3];
        [inv invoke];
    }
    return e;
}

- (void)sendUIKitTouch:(CGPoint)pt isDown:(BOOL)down {
    dispatch_sync(dispatch_get_main_queue(), ^{
        UIWindow *win = [self keyWin];
        if (!win) return;
        UIView *view = [win hitTest:pt withEvent:nil] ?: win;
        UITouch *t = [self makeTouch:win view:view pt:pt phase:(down ? UITouchPhaseBegan : UITouchPhaseEnded)];
        UIEvent *ev = [self wrapTouch:t];
        SEL se = NSSelectorFromString(@"_sendEvent:");
        if ([UIApplication.sharedApplication respondsToSelector:se]) {
            ((void(*)(id,SEL,id))objc_msgSend)(UIApplication.sharedApplication, se, ev);
        } else {
            [win sendEvent:ev];
        }
    });
}

- (void)sendIOHID:(CGPoint)pt isDown:(BOOL)down {
    if (!_hidClient) return;
    CGSize sz = UIScreen.mainScreen.bounds.size;
    uint64_t ts = mach_absolute_time();
    IOHIDEventRef ev = IOHIDEventCreateDigitizerFingerEvent(
        kCFAllocatorDefault, ts, 1, 2, kIOHIDRange|kIOHIDTouch|kIOHIDPos,
        pt.x / sz.width, pt.y / sz.height, 0.0,
        down ? 1.0 : 0.0, 0.0, down, down, 0);
    if (ev) { IOHIDEventSystemClientDispatchEvent(_hidClient, ev); CFRelease(ev); }
}

- (void)performOneClick:(CGPoint)basePt {
    CGPoint pt = basePt;
    double holdMs = 90.0;
    if (self.humanize) {
        pt.x += rnd(-8.0, 8.0);
        pt.y += rnd(-8.0, 8.0);
        holdMs = rnd(65.0, 185.0);
    }
    if (self.mode == ACDispatchModeUIKit) {
        [self sendUIKitTouch:pt isDown:YES];
        uint64_t wake = mach_absolute_time() + [self ns2mach:(uint64_t)(holdMs * 1e6)];
        mach_wait_until(wake);
        [self sendUIKitTouch:pt isDown:NO];
    } else {
        [self sendIOHID:pt isDown:YES];
        uint64_t wake = mach_absolute_time() + [self ns2mach:(uint64_t)(holdMs * 1e6)];
        mach_wait_until(wake);
        [self sendIOHID:pt isDown:NO];
    }
    _totalClicks++;
    _sinceBreak++;
}

- (void)worker {
    pthread_setname_np("com.zypain.clk");
    struct sched_param sp; memset(&sp, 0, sizeof(sp)); sp.sched_priority = 50;
    pthread_setschedparam(pthread_self(), SCHED_FIFO, &sp);

    uint64_t nextFire = mach_absolute_time();
    while (_running) {
        @autoreleasepool {
            double baseMs = MAX(30.0, self.intervalMs);
            if (!self.humanize) baseMs = MAX(0.5, self.intervalMs);

            double ms = self.humanize ? (baseMs * rnd(0.75, 1.25)) : baseMs;
            uint64_t interval = MAX([self ns2mach:(uint64_t)(ms * 1e6)], 1);

            if (_points.count > 0) {
                if (self.simultaneousMode) {
                    for (ACPoint *p in _points) if (p.enabled) [self performOneClick:p.position];
                } else {
                    NSUInteger c = _points.count;
                    for (NSUInteger i = 0; i < c; i++) {
                        NSUInteger idx = (_idx + i) % c;
                        ACPoint *p = _points[idx];
                        if (p.enabled) {
                            [self performOneClick:p.position];
                            _idx = (idx + 1) % c;
                            break;
                        }
                    }
                }
            }

            if (self.humanize && _sinceBreak >= 25) {
                double chance = rnd(0.0, 1.0);
                if (chance < 0.08) {
                    double pause = rnd(1.0, 2.5);
                    mach_wait_until(mach_absolute_time() + [self ns2mach:(uint64_t)(pause * 1e9)]);
                    _sinceBreak = 0;
                }
            }

            nextFire += interval;
            mach_wait_until(nextFire);
            if (mach_absolute_time() > nextFire + interval * 4) nextFire = mach_absolute_time();
        }
    }
}

- (void)start {
    if (_running) return;
    _running = YES;
    _workerThread = [[NSThread alloc] initWithTarget:self selector:@selector(worker) object:nil];
    _workerThread.qualityOfService = NSQualityOfServiceUserInteractive;
    [_workerThread start];
}
- (void)stop { _running = NO; _workerThread = nil; }
- (BOOL)isRunning { return _running; }
@end

// ===================== AUTO BATTLE (OCR - ĐÚNG CƠ CHẾ GAME) =====================
typedef NS_ENUM(NSInteger, ACBattlePhase) {
    ACBattlePhaseIdle = 0,       // chờ
    ACBattlePhaseSmashing,       // đang đập làng đối thủ (Attack)
    ACBattlePhaseDigging,        // đang đào điểm X (Raid)
};

@interface ACAutoRaid : NSObject
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, assign) BOOL busy;
@property (nonatomic, assign) ACBattlePhase phase;
@property (nonatomic, assign) NSTimeInterval battleStart;
@property (nonatomic, assign) NSTimeInterval lastOKTime;
@property (nonatomic, assign) NSInteger attacksDone;
@property (nonatomic, assign) NSInteger raidsDone;
@property (nonatomic, assign) NSInteger oksDone;
@property (nonatomic, assign) NSInteger smashClicks;
@property (nonatomic, copy) NSString *lastDetected;
+ (instancetype)shared;
- (void)startMonitoring;
- (void)stopMonitoring;
@end

@implementation ACAutoRaid

+ (instancetype)shared {
    static ACAutoRaid *i; static dispatch_once_t o;
    dispatch_once(&o, ^{ i = [ACAutoRaid new]; });
    return i;
}

- (void)startMonitoring {
    if (self.timer) return;
    self.enabled = YES;
    self.busy = NO;
    self.phase = ACBattlePhaseIdle;
    self.lastOKTime = 0;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(tick) userInfo:nil repeats:YES];
}

- (void)stopMonitoring {
    self.enabled = NO;
    [self.timer invalidate]; self.timer = nil;
    self.busy = NO;
    self.phase = ACBattlePhaseIdle;
}

// ============ OCR TICK ============
- (void)tick {
    if (!self.enabled || self.busy) return;
    self.busy = YES;

    // Timeout bảo vệ: nếu battle > 20s → force idle
    if (self.phase != ACBattlePhaseIdle) {
        if (CACurrentMediaTime() - self.battleStart > 20.0) {
            self.phase = ACBattlePhaseIdle;
            self.lastDetected = @"timeout";
        }
    }

    UIWindow *win = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)s;
        for (UIWindow *w in ws.windows) if (w.isKeyWindow && w.windowLevel == UIWindowLevelNormal) { win = w; break; }
        if (win) break;
    }
    if (!win) { self.busy = NO; return; }

    UIGraphicsImageRenderer *ren = [[UIGraphicsImageRenderer alloc] initWithSize:win.bounds.size];
    UIImage *img = [ren imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [win drawViewHierarchyInRect:win.bounds afterScreenUpdates:NO];
    }];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self processImage:img];
        self.busy = NO;
    });
}

- (void)processImage:(UIImage *)img {
    if (!img) return;
    VNImageRequestHandler *h = [[VNImageRequestHandler alloc] initWithCGImage:img.CGImage options:@{}];

    __block CGPoint okPt = CGPointZero;
    __block BOOL foundOK = NO;
    __block BOOL foundSmash = NO;   // chữ "SMASH"/"ATTACK"/"HIT" trong trận attack
    __block BOOL foundRaid = NO;    // chữ "RAID"/"STEAL" trong trận raid
    __block BOOL foundSpin = NO;    // chữ "SPIN" trên nút chính

    CGSize scr = UIScreen.mainScreen.bounds.size;

    // === Keywords tiếng Anh (game Coin Master EN) ===
    NSArray<NSString *> *okWords = @[
        @"ok", @"okay", @"collect", @"claim", @"continue",
        @"done", @"close", @"receive", @"take"
    ];
    NSArray<NSString *> *smashWords = @[
        @"smash", @"attack", @"hit", @"destroy", @"break"
    ];
    NSArray<NSString *> *raidWords = @[
        @"raid", @"steal", @"dig", @"loot"
    ];

    VNRecognizeTextRequest *req = [[VNRecognizeTextRequest alloc] initWithCompletionHandler:^(VNRequest *r, NSError *e) {
        for (VNRecognizedTextObservation *obs in r.results) {
            VNRecognizedText *top = [[obs topCandidates:1] firstObject];
            if (!top) continue;
            NSString *txt = top.string.lowercaseString;
            CGRect bb = obs.boundingBox;
            CGPoint c = CGPointMake((bb.origin.x + bb.size.width/2.0) * scr.width,
                                    (1.0 - bb.origin.y - bb.size.height/2.0) * scr.height);

            for (NSString *w in okWords) {
                if ([txt isEqualToString:w] || [txt containsString:w]) { foundOK = YES; okPt = c; }
            }
            for (NSString *w in smashWords) {
                if ([txt containsString:w]) foundSmash = YES;
            }
            for (NSString *w in raidWords) {
                if ([txt containsString:w]) foundRaid = YES;
            }
            if ([txt containsString:@"spin"]) foundSpin = YES;
        }
    }];
    req.recognitionLevel = VNRequestTextRecognitionLevelFast;
    req.recognitionLanguages = @[@"en-US"];
    req.usesLanguageCorrection = NO;
    [h performRequests:@[req] error:nil];

    self.lastDetected = [NSString stringWithFormat:@"S:%d R:%d OK:%d Spin:%d",
        foundSmash, foundRaid, foundOK, foundSpin];

    NSTimeInterval now = CACurrentMediaTime();

    // === Ưu tiên 1: Nút OK/Collect xuất hiện → kết thúc trận ===
    if (foundOK) {
        if (now - self.lastOKTime > 2.5) {
            self.lastOKTime = now;
            self.phase = ACBattlePhaseIdle;
            self.oksDone++;
            dispatch_async(dispatch_get_global_queue(0, 0), ^{
                [[ACEngine shared] performOneClick:okPt];
            });
        }
        return;
    }

    // === Ưu tiên 2: Chữ RAID/STEAL → vào phase đào điểm X ===
    if (foundRaid && self.phase == ACBattlePhaseIdle) {
        self.phase = ACBattlePhaseDigging;
        self.battleStart = now;
        self.raidsDone++;
        // Đợi 2s cho cảnh chuyển vào làng
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{
            [self startGridDig];
        });
        return;
    }

    // === Ưu tiên 3: Chữ SMASH/ATTACK → vào phase đập làng ===
    if (foundSmash && self.phase == ACBattlePhaseIdle) {
        self.phase = ACBattlePhaseSmashing;
        self.battleStart = now;
        self.attacksDone++;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{
            [self startGridSmash];
        });
        return;
    }
}

// ============ SMASH GRID (Attack - đập làng) ============
- (void)startGridSmash {
    if (!self.enabled || self.phase != ACBattlePhaseSmashing) return;

    CGSize scr = UIScreen.mainScreen.bounds.size;
    // Làng đối thủ: nửa trên màn hình, từ 25% đến 68% chiều cao
    CGFloat xMin = scr.width * 0.08;
    CGFloat xMax = scr.width * 0.92;
    CGFloat yMin = scr.height * 0.28;
    CGFloat yMax = scr.height * 0.68;

    // Lưới 4x3 = 12 ô, shuffle
    int cols = 4, rows = 3;
    CGFloat cw = (xMax - xMin) / cols;
    CGFloat ch = (yMax - yMin) / rows;
    NSMutableArray<NSValue *> *cells = [NSMutableArray array];
    for (int r = 0; r < rows; r++) {
        for (int c = 0; c < cols; c++) {
            CGPoint p = CGPointMake(xMin + c*cw + cw/2.0, yMin + r*ch + ch/2.0);
            [cells addObject:[NSValue valueWithCGPoint:p]];
        }
    }
    for (NSUInteger i = cells.count; i > 1; i--) {
        [cells exchangeObjectAtIndex:i-1 withObjectAtIndex:arc4random_uniform((uint32_t)i)];
    }

    __weak ACAutoRaid *ws = self;
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        for (int round = 0; round < 2; round++) {  // 2 vòng = 24 lần click
            for (NSValue *v in cells) {
                if (!ws.enabled) return;
                if (ws.phase != ACBattlePhaseSmashing) return;
                CGPoint pt = [v CGPointValue];
                pt.x += rnd(-25, 25);
                pt.y += rnd(-25, 25);
                pt.x = MAX(15, MIN(scr.width - 15, pt.x));
                pt.y = MAX(15, MIN(scr.height - 15, pt.y));
                [[ACEngine shared] performOneClick:pt];
                ws.smashClicks++;
                // Delay random 400-800ms giữa các lần đập
                usleep((useconds_t)(rnd(400000, 800000)));
            }
        }
    });
}

// ============ DIG GRID (Raid - đào 4 điểm X) ============
- (void)startGridDig {
    if (!self.enabled || self.phase != ACBattlePhaseDigging) return;

    CGSize scr = UIScreen.mainScreen.bounds.size;
    // 4 điểm X thường nằm giữa màn hình, xếp ngang hoặc 2x2
    // Ước lượng: 40%-62% chiều cao, 15%-85% chiều rộng
    CGFloat y1 = scr.height * 0.42;
    CGFloat y2 = scr.height * 0.58;
    CGFloat x1 = scr.width * 0.20;
    CGFloat x2 = scr.width * 0.40;
    CGFloat x3 = scr.width * 0.60;
    CGFloat x4 = scr.width * 0.80;

    NSArray<NSValue *> *digPoints = @[
        [NSValue valueWithCGPoint:CGPointMake(x1, y1)],
        [NSValue valueWithCGPoint:CGPointMake(x2, y1)],
        [NSValue valueWithCGPoint:CGPointMake(x3, y1)],
        [NSValue valueWithCGPoint:CGPointMake(x4, y1)],
        // Nếu bố cục khác (2x2), vẫn phủ vùng rộng
        [NSValue valueWithCGPoint:CGPointMake(x2, y2)],
        [NSValue valueWithCGPoint:CGPointMake(x3, y2)],
    ];

    __weak ACAutoRaid *ws = self;
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        // Chỉ cần 3-4 lần click, không cần nhiều như smash
        for (NSValue *v in digPoints) {
            if (!ws.enabled) return;
            if (ws.phase != ACBattlePhaseDigging) return;
            CGPoint pt = [v CGPointValue];
            pt.x += rnd(-20, 20);
            pt.y += rnd(-20, 20);
            pt.x = MAX(15, MIN(scr.width - 15, pt.x));
            pt.y = MAX(15, MIN(scr.height - 15, pt.y));
            [[ACEngine shared] performOneClick:pt];
            ws.smashClicks++;
            usleep((useconds_t)(rnd(600000, 900000)));  // 600-900ms
        }
    });
}

@end

// ===================== PASS-THROUGH WINDOW =====================
@interface ACPassWindow : UIWindow @end
@implementation ACPassWindow
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
    UIView *v = [super hitTest:p withEvent:e];
    if (v == self || v == self.rootViewController.view) return nil;
    return v;
}
@end

// ===================== UI =====================
#define C_PARCH  [UIColor colorWithRed:0.96 green:0.88 blue:0.76 alpha:1.0]
#define C_WOOD   [UIColor colorWithRed:0.55 green:0.30 blue:0.14 alpha:1.0]
#define C_CARD   [UIColor colorWithRed:1.00 green:0.97 blue:0.92 alpha:1.0]
#define C_TEXT   [UIColor colorWithRed:0.48 green:0.24 blue:0.11 alpha:1.0]
#define C_QUAY   [UIColor colorWithRed:0.88 green:0.29 blue:0.13 alpha:1.0]
#define C_QDARK  [UIColor colorWithRed:0.68 green:0.19 blue:0.07 alpha:1.0]
#define C_GOLD   [UIColor colorWithRed:0.98 green:0.78 blue:0.22 alpha:1.0]
#define C_GREEN  [UIColor colorWithRed:0.25 green:0.68 blue:0.34 alpha:1.0]

@interface ACOverlay : NSObject
@property (nonatomic, strong) ACPassWindow *window;
@property (nonatomic, strong) UIButton *fab;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *raidStatusLabel;
@property (nonatomic, strong) UILabel *speedLabel;
@property (nonatomic, strong) UISlider *speedSlider;
@property (nonatomic, strong) UISegmentedControl *modeSeg;
@property (nonatomic, strong) UISegmentedControl *methodSeg;
@property (nonatomic, strong) UISwitch *humanSwitch;
@property (nonatomic, strong) UISwitch *raidSwitch;
@property (nonatomic, strong) UIScrollView *pointsScroll;
@property (nonatomic, strong) UIButton *actionBtn;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, strong) UIView *captureView;
+ (instancetype)shared;
- (void)show;
@end

@implementation ACOverlay
+ (instancetype)shared {
    static ACOverlay *i; static dispatch_once_t o;
    dispatch_once(&o, ^{ i = [ACOverlay new]; });
    return i;
}

- (void)show {
    if (self.window) { self.window.hidden = NO; return; }
    UIWindowScene *scene = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
        if ([s isKindOfClass:[UIWindowScene class]]) { scene = (UIWindowScene *)s; break; }
    if (!scene) scene = UIApplication.sharedApplication.windows.firstObject.windowScene;
    if (!scene) return;

    self.window = [[ACPassWindow alloc] initWithWindowScene:scene];
    self.window.frame = UIScreen.mainScreen.bounds;
    self.window.windowLevel = UIWindowLevelAlert + 2000;
    self.window.backgroundColor = UIColor.clearColor;
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = UIColor.clearColor;
    self.window.rootViewController = vc;
    self.window.hidden = NO;

    [self buildFab];
    [self buildPanel];
    self.panel.hidden = YES;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.25 target:self selector:@selector(refresh) userInfo:nil repeats:YES];
}

- (UIButton *)tile:(NSString *)t f:(CGRect)f {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = f; b.backgroundColor = C_CARD; b.layer.cornerRadius = 12;
    b.layer.borderWidth = 2.5;
    b.layer.borderColor = [UIColor colorWithRed:0.76 green:0.58 blue:0.38 alpha:1].CGColor;
    b.layer.shadowColor = UIColor.blackColor.CGColor;
    b.layer.shadowOpacity = 0.18; b.layer.shadowOffset = CGSizeMake(0, 3); b.layer.shadowRadius = 2;
    [b setTitle:t forState:UIControlStateNormal];
    [b setTitleColor:C_TEXT forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    return b;
}

- (void)buildFab {
    CGFloat sz = 62;
    self.fab = [UIButton buttonWithType:UIButtonTypeCustom];
    self.fab.frame = CGRectMake(UIScreen.mainScreen.bounds.size.width - sz - 12,
                                UIScreen.mainScreen.bounds.size.height * 0.55, sz, sz);
    self.fab.backgroundColor = C_WOOD; self.fab.layer.cornerRadius = sz/2;
    self.fab.layer.borderWidth = 4; self.fab.layer.borderColor = C_GOLD.CGColor;
    self.fab.layer.shadowColor = UIColor.blackColor.CGColor;
    self.fab.layer.shadowOpacity = 0.4; self.fab.layer.shadowOffset = CGSizeMake(0, 3);
    [self.fab setTitle:@"⚡" forState:UIControlStateNormal];
    self.fab.titleLabel.font = [UIFont systemFontOfSize:28];
    [self.fab addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.window.rootViewController.view addSubview:self.fab];
    [self.fab addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragFab:)]];
}
- (void)dragFab:(UIPanGestureRecognizer *)pan {
    CGPoint t = [pan translationInView:self.window];
    CGPoint c = self.fab.center; c.x += t.x; c.y += t.y;
    CGSize b = UIScreen.mainScreen.bounds.size;
    c.x = MAX(34, MIN(b.width-34, c.x)); c.y = MAX(34, MIN(b.height-34, c.y));
    self.fab.center = c; [pan setTranslation:CGPointZero inView:self.window];
}
- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) [self reloadPoints];
}

- (void)buildPanel {
    CGFloat w = MIN(UIScreen.mainScreen.bounds.size.width - 24, 370);
    CGFloat h = 700;
    CGRect sc = UIScreen.mainScreen.bounds;
    self.panel = [[UIView alloc] initWithFrame:CGRectMake((sc.size.width-w)/2, (sc.size.height-h)/2, w, h)];
    self.panel.backgroundColor = C_PARCH; self.panel.layer.cornerRadius = 20;
    self.panel.layer.borderWidth = 5; self.panel.layer.borderColor = C_WOOD.CGColor;
    self.panel.layer.shadowColor = UIColor.blackColor.CGColor;
    self.panel.layer.shadowOpacity = 0.55; self.panel.layer.shadowOffset = CGSizeMake(0, 6); self.panel.layer.shadowRadius = 10;
    [self.window.rootViewController.view addSubview:self.panel];

    UIView *hd = [[UIView alloc] initWithFrame:CGRectMake(0,0,w,52)];
    hd.backgroundColor = C_WOOD; hd.layer.cornerRadius = 14;
    hd.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    [self.panel addSubview:hd];
    UILabel *tt = [[UILabel alloc] initWithFrame:CGRectMake(16,8,w-80,36)];
    tt.text = @"ClkZypain"; tt.textColor = C_GOLD;
    tt.font = [UIFont boldSystemFontOfSize:24];
    tt.shadowColor = UIColor.blackColor; tt.shadowOffset = CGSizeMake(0,2);
    [hd addSubview:tt];
    UIButton *cb = [UIButton buttonWithType:UIButtonTypeCustom];
    cb.frame = CGRectMake(w-52,10,36,32); cb.backgroundColor = C_QUAY; cb.layer.cornerRadius = 10;
    [cb setTitle:@"—" forState:UIControlStateNormal];
    cb.titleLabel.font = [UIFont boldSystemFontOfSize:20];
    [cb addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [hd addSubview:cb];

    // Status
    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(16,58,w-32,22)];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.textColor = C_TEXT; self.statusLabel.font = [UIFont boldSystemFontOfSize:12];
    [self.panel addSubview:self.statusLabel];

    self.raidStatusLabel = [[UILabel alloc] initWithFrame:CGRectMake(16,82,w-32,20)];
    self.raidStatusLabel.textAlignment = NSTextAlignmentCenter;
    self.raidStatusLabel.textColor = C_TEXT; self.raidStatusLabel.font = [UIFont boldSystemFontOfSize:11];
    [self.panel addSubview:self.raidStatusLabel];

    // Speed
    self.speedLabel = [[UILabel alloc] initWithFrame:CGRectMake(16,106,w-32,20)];
    self.speedLabel.textAlignment = NSTextAlignmentCenter;
    self.speedLabel.textColor = C_TEXT; self.speedLabel.font = [UIFont boldSystemFontOfSize:13];
    [self.panel addSubview:self.speedLabel];

    self.speedSlider = [[UISlider alloc] initWithFrame:CGRectMake(16,130,w-32,26)];
    self.speedSlider.minimumValue = 0.0; self.speedSlider.maximumValue = 1.0;
    self.speedSlider.value = 0.5;
    self.speedSlider.minimumTrackTintColor = C_QUAY;
    self.speedSlider.maximumTrackTintColor = [UIColor colorWithWhite:0.75 alpha:1];
    [self.speedSlider addTarget:self action:@selector(speedChanged) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.speedSlider];

    NSArray *presets = @[@"30", @"60", @"120", @"250", @"500", @"1000"];
    CGFloat bw = (w-32-25)/6.0;
    for (int i = 0; i < 6; i++) {
        UIButton *b = [self tile:presets[i] f:CGRectMake(16+i*(bw+5),160,bw,30)];
        b.titleLabel.font = [UIFont boldSystemFontOfSize:11];
        b.tag = 200+i;
        [b addTarget:self action:@selector(presetTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.panel addSubview:b];
    }

    self.modeSeg = [[UISegmentedControl alloc] initWithItems:@[@"Luân phiên", @"Cùng lúc"]];
    self.modeSeg.frame = CGRectMake(16,196,w-32,30);
    self.modeSeg.selectedSegmentIndex = 0;
    self.modeSeg.selectedSegmentTintColor = C_QUAY;
    [self.modeSeg setTitleTextAttributes:@{NSForegroundColorAttributeName:C_TEXT, NSFontAttributeName:[UIFont boldSystemFontOfSize:12]} forState:UIControlStateNormal];
    [self.modeSeg setTitleTextAttributes:@{NSForegroundColorAttributeName:UIColor.whiteColor, NSFontAttributeName:[UIFont boldSystemFontOfSize:12]} forState:UIControlStateSelected];
    [self.modeSeg addTarget:self action:@selector(modeChanged) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.modeSeg];

    self.methodSeg = [[UISegmentedControl alloc] initWithItems:@[@"UIKit (ổn định)", @"IOHID (TrollStore)"]];
    self.methodSeg.frame = CGRectMake(16,232,w-32,30);
    self.methodSeg.selectedSegmentIndex = 0;
    self.methodSeg.selectedSegmentTintColor = C_QUAY;
    [self.methodSeg setTitleTextAttributes:@{NSForegroundColorAttributeName:C_TEXT, NSFontAttributeName:[UIFont boldSystemFontOfSize:11]} forState:UIControlStateNormal];
    [self.methodSeg setTitleTextAttributes:@{NSForegroundColorAttributeName:UIColor.whiteColor, NSFontAttributeName:[UIFont boldSystemFontOfSize:11]} forState:UIControlStateSelected];
    [self.methodSeg addTarget:self action:@selector(methodChanged) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.methodSeg];

    UILabel *hl = [[UILabel alloc] initWithFrame:CGRectMake(16,268,220,26)];
    hl.text = @"Giống người thật (Random)"; hl.textColor = C_TEXT; hl.font = [UIFont boldSystemFontOfSize:12];
    [self.panel addSubview:hl];
    self.humanSwitch = [[UISwitch alloc] initWithFrame:CGRectMake(w-64,266,50,28)];
    self.humanSwitch.on = YES; self.humanSwitch.onTintColor = C_GREEN;
    self.humanSwitch.transform = CGAffineTransformMakeScale(0.85, 0.85);
    [self.humanSwitch addTarget:self action:@selector(humanChanged) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.humanSwitch];

    UILabel *rl = [[UILabel alloc] initWithFrame:CGRectMake(16,300,220,26)];
    rl.text = @"Auto Attack/Raid (OCR)"; rl.textColor = C_TEXT; rl.font = [UIFont boldSystemFontOfSize:12];
    [self.panel addSubview:rl];
    self.raidSwitch = [[UISwitch alloc] initWithFrame:CGRectMake(w-64,298,50,28)];
    self.raidSwitch.onTintColor = C_QUAY;
    self.raidSwitch.transform = CGAffineTransformMakeScale(0.85, 0.85);
    [self.raidSwitch addTarget:self action:@selector(raidChanged) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.raidSwitch];

    UIButton *addBtn = [self tile:@"+ Điểm" f:CGRectMake(16,332,80,32)];
    addBtn.backgroundColor = C_GOLD;
    [addBtn addTarget:self action:@selector(startCapture) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:addBtn];
    UIButton *clrBtn = [self tile:@"Xóa" f:CGRectMake(w-72,332,60,32)];
    clrBtn.backgroundColor = C_QUAY; [clrBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [clrBtn addTarget:self action:@selector(clearAll) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:clrBtn];

    self.pointsScroll = [[UIScrollView alloc] initWithFrame:CGRectMake(16,370,w-32,90)];
    self.pointsScroll.backgroundColor = [UIColor colorWithWhite:1 alpha:0.45];
    self.pointsScroll.layer.cornerRadius = 12;
    self.pointsScroll.layer.borderWidth = 1.5;
    self.pointsScroll.layer.borderColor = [UIColor colorWithRed:0.72 green:0.55 blue:0.36 alpha:1].CGColor;
    [self.panel addSubview:self.pointsScroll];

    UIButton *testBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    testBtn.frame = CGRectMake(16,468,w-32,34);
    testBtn.backgroundColor = C_GREEN; testBtn.layer.cornerRadius = 12;
    [testBtn setTitle:@"▶ TEST 1 CLICK" forState:UIControlStateNormal];
    [testBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    testBtn.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [testBtn addTarget:self action:@selector(testClick) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:testBtn];

    self.actionBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.actionBtn.frame = CGRectMake(28,516,w-56,72);
    self.actionBtn.backgroundColor = C_QUAY;
    self.actionBtn.layer.cornerRadius = 22; self.actionBtn.layer.borderWidth = 4;
    self.actionBtn.layer.borderColor = C_QDARK.CGColor;
    self.actionBtn.layer.shadowColor = UIColor.blackColor.CGColor;
    self.actionBtn.layer.shadowOpacity = 0.4; self.actionBtn.layer.shadowOffset = CGSizeMake(0,5);
    [self.actionBtn setTitle:@"QUAY (BẬT AUTO)" forState:UIControlStateNormal];
    [self.actionBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.actionBtn.titleLabel.font = [UIFont boldSystemFontOfSize:20];
    [self.actionBtn addTarget:self action:@selector(toggleAuto) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:self.actionBtn];

    UILabel *info = [[UILabel alloc] initWithFrame:CGRectMake(16,600,w-32,80)];
    info.numberOfLines = 0; info.font = [UIFont systemFontOfSize:10]; info.textColor = C_TEXT;
    info.textAlignment = NSTextAlignmentCenter;
    info.text = @"OCR đọc chữ trên nút game (EN):\n- SMASH/ATTACK → đập 12 ô lưới làng\n- RAID/STEAL → đào 4 điểm X\n- OK/COLLECT → đóng kết quả\nBật Auto Attack/Raid rồi quay bình thường.";
    [self.panel addSubview:info];

    [self updateSpeedLabel];
    [self reloadPoints];
    [self refresh];
}

- (void)speedChanged {
    double v = self.speedSlider.value;
    double ms = 30.0 * pow(166.6667, v);
    ms = round(ms);
    if (![ACEngine shared].humanize) ms = MAX(0.5, ms);
    [ACEngine shared].intervalMs = ms;
    [self updateSpeedLabel];
}
- (void)presetTapped:(UIButton *)s {
    NSArray *vals = @[@30.0, @60.0, @120.0, @250.0, @500.0, @1000.0];
    [ACEngine shared].intervalMs = [vals[s.tag - 200] doubleValue];
    [self updateSpeedLabel];
}
- (void)updateSpeedLabel {
    double ms = [ACEngine shared].intervalMs;
    self.speedLabel.text = [NSString stringWithFormat:@"Tốc độ: %.0f ms (%.1f Hz)", ms, 1000.0/ms];
}
- (void)modeChanged { [ACEngine shared].simultaneousMode = (self.modeSeg.selectedSegmentIndex == 1); }
- (void)methodChanged {
    [ACEngine shared].mode = (self.methodSeg.selectedSegmentIndex == 1) ? ACDispatchModeIOHID : ACDispatchModeUIKit;
}
- (void)humanChanged { [ACEngine shared].humanize = self.humanSwitch.isOn; [self updateSpeedLabel]; }

- (void)raidChanged {
    if (self.raidSwitch.isOn) [[ACAutoRaid shared] startMonitoring];
    else [[ACAutoRaid shared] stopMonitoring];
}

- (void)testClick {
    [ACEngine shared].mode = (self.methodSeg.selectedSegmentIndex == 1) ? ACDispatchModeIOHID : ACDispatchModeUIKit;
    if ([ACEngine shared].points.count == 0) return;
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        [[ACEngine shared] performOneClick:[ACEngine shared].points.firstObject.position];
    });
}

- (void)toggleAuto {
    ACEngine *e = [ACEngine shared];
    if (e.isRunning) {
        [e stop];
        [self.actionBtn setTitle:@"QUAY (BẬT AUTO)" forState:UIControlStateNormal];
        self.actionBtn.backgroundColor = C_QUAY;
    } else {
        if (e.points.count == 0) return;
        e.mode = (self.methodSeg.selectedSegmentIndex == 1) ? ACDispatchModeIOHID : ACDispatchModeUIKit;
        [e start];
        [self.actionBtn setTitle:@"ĐANG CHẠY - BẤM DỪNG" forState:UIControlStateNormal];
        self.actionBtn.backgroundColor = C_GREEN;
    }
    [self refresh];
}

- (void)refresh {
    ACEngine *e = [ACEngine shared];
    NSString *modeStr = e.mode == ACDispatchModeUIKit ? @"UIKit" : @"IOHID";
    NSString *hStr = e.humanize ? @"Human" : @"Fast";
    self.statusLabel.text = [NSString stringWithFormat:@"%@ | %@ | %@ | %llu",
        e.isRunning ? @"● ĐANG CHẠY" : @"○ ĐÃ DỪNG", modeStr, hStr, e.totalClicks];
    self.statusLabel.textColor = e.isRunning ? C_GREEN : C_TEXT;

    ACAutoRaid *r = [ACAutoRaid shared];
    if (r.enabled) {
        NSString *ph = @"Idle";
        switch (r.phase) {
            case ACBattlePhaseSmashing: ph = @"SMASH"; break;
            case ACBattlePhaseDigging: ph = @"DIG"; break;
            default: ph = @"Idle"; break;
        }
        self.raidStatusLabel.text = [NSString stringWithFormat:@"Raid: ON | %@ | A:%ld R:%ld OK:%ld",
            ph, (long)r.attacksDone, (long)r.raidsDone, (long)r.oksDone];
        self.raidStatusLabel.textColor = (r.phase == ACBattlePhaseIdle) ? C_GREEN : C_QUAY;
    } else {
        self.raidStatusLabel.text = @"Raid: OFF";
        self.raidStatusLabel.textColor = C_TEXT;
    }
}

- (void)reloadPoints {
    for (UIView *v in self.pointsScroll.subviews) [v removeFromSuperview];
    ACEngine *e = [ACEngine shared];
    CGFloat y = 6;
    for (int i = 0; i < e.points.count; i++) {
        ACPoint *p = e.points[i];
        UIView *row = [[UIView alloc] initWithFrame:CGRectMake(6, y, self.pointsScroll.bounds.size.width - 12, 36)];
        row.backgroundColor = C_CARD; row.layer.cornerRadius = 8;
        row.layer.borderWidth = 1.5;
        row.layer.borderColor = [UIColor colorWithRed:0.76 green:0.58 blue:0.38 alpha:1].CGColor;
        [self.pointsScroll addSubview:row];

        UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(8,0,row.bounds.size.width-100,36)];
        l.text = [NSString stringWithFormat:@"#%d  (%.0f, %.0f)", i+1, p.position.x, p.position.y];
        l.textColor = C_TEXT; l.font = [UIFont boldSystemFontOfSize:12];
        [row addSubview:l];

        UIButton *tg = [UIButton buttonWithType:UIButtonTypeCustom];
        tg.frame = CGRectMake(row.bounds.size.width-88,5,40,26);
        tg.backgroundColor = p.enabled ? C_GREEN : [UIColor grayColor];
        tg.layer.cornerRadius = 6;
        [tg setTitle:p.enabled ? @"ON" : @"OFF" forState:UIControlStateNormal];
        tg.titleLabel.font = [UIFont boldSystemFontOfSize:11];
        tg.tag = i;
        [tg addTarget:self action:@selector(rowToggle:) forControlEvents:UIControlEventTouchUpInside];
        [row addSubview:tg];

        UIButton *dl = [UIButton buttonWithType:UIButtonTypeCustom];
        dl.frame = CGRectMake(row.bounds.size.width-42,5,34,26);
        dl.backgroundColor = C_QUAY; dl.layer.cornerRadius = 6;
        [dl setTitle:@"✕" forState:UIControlStateNormal];
        dl.titleLabel.font = [UIFont boldSystemFontOfSize:12];
        dl.tag = i;
        [dl addTarget:self action:@selector(rowDelete:) forControlEvents:UIControlEventTouchUpInside];
        [row addSubview:dl];

        y += 40;
    }
    self.pointsScroll.contentSize = CGSizeMake(self.pointsScroll.bounds.size.width, MAX(y, self.pointsScroll.bounds.size.height));
}
- (void)rowToggle:(UIButton *)s { [[ACEngine shared] togglePointAtIndex:s.tag]; [self reloadPoints]; }
- (void)rowDelete:(UIButton *)s { [[ACEngine shared] removePointAtIndex:s.tag]; [self reloadPoints]; }
- (void)clearAll { [[ACEngine shared] clearPoints]; [self reloadPoints]; }

- (void)startCapture {
    self.panel.hidden = YES;
    self.captureView = [[UIView alloc] initWithFrame:self.window.bounds];
    self.captureView.backgroundColor = [UIColor colorWithRed:0 green:0.2 blue:0.4 alpha:0.35];
    [self.captureView addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(captureTap:)]];
    UILabel *h = [[UILabel alloc] initWithFrame:CGRectMake(20, UIScreen.mainScreen.bounds.size.height/2-40, UIScreen.mainScreen.bounds.size.width-40, 80)];
    h.numberOfLines = 2; h.textAlignment = NSTextAlignmentCenter;
    h.text = @"CHẠM VÀO VỊ TRÍ MUỐN CLICK";
    h.textColor = C_GOLD; h.font = [UIFont boldSystemFontOfSize:18];
    h.backgroundColor = [UIColor colorWithWhite:0 alpha:0.65];
    h.layer.cornerRadius = 14; h.layer.masksToBounds = YES;
    [self.captureView addSubview:h];
    [self.window.rootViewController.view addSubview:self.captureView];
}
- (void)captureTap:(UITapGestureRecognizer *)t {
    CGPoint pt = [t locationInView:self.window];
    [[ACEngine shared] addPoint:pt];
    [self.captureView removeFromSuperview];
    self.captureView = nil;
    self.panel.hidden = NO;
    [self reloadPoints];
}
@end

// ===================== ENTRY =====================
__attribute__((constructor))
static void ClkZypain_Init(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[ACOverlay shared] show];
    });
}