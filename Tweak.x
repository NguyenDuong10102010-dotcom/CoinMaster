#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Vision/Vision.h>
#import <mach/mach_time.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdlib.h>
#import <string.h>
#import <math.h>
#import <pthread.h>
#import <sched.h>

static double rnd(double a, double b) {
    return a + (arc4random_uniform(100000) / 100000.0) * (b - a);
}

// ===================== RUNTIME IVAR HELPERS =====================
static void setIvarObj(id obj, const char *name, id val) {
    Ivar iv = class_getInstanceVariable([obj class], name);
    if (iv) object_setIvar(obj, iv, val);
}
static void setIvarLong(id obj, const char *name, long long v) {
    Ivar iv = class_getInstanceVariable([obj class], name);
    if (!iv) return;
    const char *t = ivar_getTypeEncoding(iv);
    uint8_t *p = (uint8_t *)(__bridge void *)obj + ivar_getOffset(iv);
    switch (t[0]) {
        case 'q': case 'Q': *(long long *)p = v; break;
        case 'i': case 'I': *(int *)p = (int)v; break;
        case 's': case 'S': *(short *)p = (short)v; break;
        case 'c': case 'C': case 'B': *(uint8_t *)p = (uint8_t)v; break;
        case 'l': case 'L': *(long *)p = (long)v; break;
        case 'f': *(float *)p = (float)v; break;
        case 'd': *(double *)p = (double)v; break;
        default: break;
    }
}
static void setIvarPoint(id obj, const char *name, CGPoint pt) {
    Ivar iv = class_getInstanceVariable([obj class], name);
    if (!iv) return;
    *(CGPoint *)((uint8_t *)(__bridge void *)obj + ivar_getOffset(iv)) = pt;
}

// ===================== TOUCH INJECT =====================
static UIWindow *keyWin(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)s;
        for (UIWindow *w in ws.windows)
            if (w.isKeyWindow && w.windowLevel == UIWindowLevelNormal) return w;
        if (ws.windows.count) return ws.windows.firstObject;
    }
    return UIApplication.sharedApplication.windows.firstObject;
}

static void onMain(void (^blk)(void)) {
    if ([NSThread isMainThread]) blk();
    else dispatch_sync(dispatch_get_main_queue(), blk);
}

static UITouch *makeTouch(UIWindow *win, UIView *view, CGPoint pt, UITouchPhase phase) {
    UITouch *t = [[UITouch alloc] init];
    setIvarObj(t, "_window", win);
    setIvarObj(t, "_view", view);
    setIvarPoint(t, "_locationInWindow", pt);
    setIvarPoint(t, "_previousLocationInWindow", pt);
    setIvarLong(t, "_phase", (long long)phase);
    setIvarLong(t, "_tapCount", 1);
    setIvarLong(t, "_pathIndex", 0);
    setIvarLong(t, "_pathIdentity", 0);
    setIvarLong(t, "_isTap", 1);
    setIvarLong(t, "_isFirstTouchForView", 1);
    setIvarLong(t, "_edgeType", 0);
    setIvarLong(t, "_timestamp", (long long)([NSProcessInfo processInfo].systemUptime * 1e6));
    return t;
}

static UIEvent *makeEvent(UITouch *touch) {
    UIEvent *ev = [[UIEvent alloc] init];
    SEL sa = NSSelectorFromString(@"_addTouch:forDelayedDelivery:");
    if ([ev respondsToSelector:sa]) {
        NSMethodSignature *sig = [ev methodSignatureForSelector:sa];
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = ev; inv.selector = sa;
        [inv setArgument:&touch atIndex:2];
        BOOL d = NO; [inv setArgument:&d atIndex:3];
        [inv invoke];
    } else {
        setIvarObj(ev, "_touches", [NSSet setWithObject:touch]);
    }
    return ev;
}

static void injectOne(CGPoint pt, BOOL down) {
    UIWindow *win = keyWin();
    if (!win) return;
    UIView *view = [win hitTest:pt withEvent:nil] ?: win;
    UITouch *t = makeTouch(win, view, pt, down ? UITouchPhaseBegan : UITouchPhaseEnded);
    UIEvent *ev = makeEvent(t);
    [UIApplication.sharedApplication sendEvent:ev];
}

static void doClick(CGPoint pt, double holdMs) {
    onMain(^{ injectOne(pt, YES); });
    usleep((useconds_t)(holdMs * 1000.0));
    onMain(^{ injectOne(pt, NO); });
}

// ===================== DATA =====================
@interface ACPoint : NSObject
@property (nonatomic, assign) CGPoint position;
+ (instancetype)pt:(CGPoint)p;
@end
@implementation ACPoint
+ (instancetype)pt:(CGPoint)p { ACPoint *o = [ACPoint new]; o.position = p; return o; }
@end

// ===================== AUTO SPIN ENGINE =====================
@interface ACEngine : NSObject {
    NSThread *_thread;
    BOOL _running;
    uint64_t _idx;
    uint64_t _sinceBreak;
}
@property (nonatomic, assign) double intervalMs;
@property (nonatomic, assign) BOOL humanize;
@property (nonatomic, assign, readonly) BOOL isRunning;
@property (nonatomic, assign) uint64_t totalClicks;
@property (nonatomic, strong) NSMutableArray<ACPoint *> *points;
+ (instancetype)shared;
- (void)addPoint:(CGPoint)pt;
- (void)clearPoints;
- (void)start;
- (void)stop;
- (void)clickOnce:(CGPoint)pt;
@end

@implementation ACEngine
+ (instancetype)shared {
    static ACEngine *i; static dispatch_once_t o;
    dispatch_once(&o, ^{ i = [ACEngine new]; });
    return i;
}
- (instancetype)init {
    self = [super init];
    if (self) {
        _intervalMs = 150.0;
        _humanize = YES;
        _points = [NSMutableArray array];
        NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:@"ClkZypainPts"];
        for (NSString *s in saved) [_points addObject:[ACPoint pt:CGPointFromString(s)]];
        if (_points.count == 0) {
            CGSize sz = UIScreen.mainScreen.bounds.size;
            [_points addObject:[ACPoint pt:CGPointMake(sz.width*0.5, sz.height*0.88)]];
        }
    }
    return self;
}
- (void)save {
    NSMutableArray *a = [NSMutableArray array];
    for (ACPoint *p in _points) [a addObject:NSStringFromCGPoint(p.position)];
    [[NSUserDefaults standardUserDefaults] setObject:a forKey:@"ClkZypainPts"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
- (void)addPoint:(CGPoint)pt { [_points addObject:[ACPoint pt:pt]]; [self save]; }
- (void)clearPoints { [_points removeAllObjects]; [self save]; }

- (void)clickOnce:(CGPoint)base {
    CGPoint p = base;
    double hold = 90.0;
    if (self.humanize) {
        p.x += rnd(-8, 8); p.y += rnd(-8, 8);
        hold = rnd(65, 160);
    }
    doClick(p, hold);
    _totalClicks++;
    _sinceBreak++;
}

- (void)worker {
    pthread_setname_np("clkzypain");
    struct sched_param sp; memset(&sp,0,sizeof(sp)); sp.sched_priority = 50;
    pthread_setschedparam(pthread_self(), SCHED_FIFO, &sp);
    while (_running) {
        @autoreleasepool {
            double ms = MAX(30.0, self.intervalMs);
            if (self.humanize) ms *= rnd(0.8, 1.25);
            if (_points.count > 0) {
                NSUInteger idx = _idx % _points.count;
                [self clickOnce:_points[idx].position];
                _idx = (idx + 1) % _points.count;
            }
            if (self.humanize && _sinceBreak >= 25 && rnd(0,1) < 0.07) {
                usleep((useconds_t)(rnd(1.0, 2.5) * 1e6));
                _sinceBreak = 0;
            }
            usleep((useconds_t)(ms * 1000.0));
        }
    }
}
- (void)start {
    if (_running) return;
    _running = YES;
    _thread = [[NSThread alloc] initWithTarget:self selector:@selector(worker) object:nil];
    _thread.qualityOfService = NSQualityOfServiceUserInteractive;
    [_thread start];
}
- (void)stop { _running = NO; _thread = nil; }
- (BOOL)isRunning { return _running; }
@end

// ===================== CROSSHAIR DETECTOR =====================
static UIImage *snapshot(UIWindow *win) {
    UIGraphicsImageRenderer *ren = [[UIGraphicsImageRenderer alloc] initWithSize:win.bounds.size];
    return [ren imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [win drawViewHierarchyInRect:win.bounds afterScreenUpdates:NO];
    }];
}

// Quét pixel đỏ + trắng → tìm vòng ngắm (crosshair)
static NSArray<NSValue *> *detectCrosshairs(UIImage *img, CGSize screenSize) {
    NSMutableArray<NSValue *> *out = [NSMutableArray array];
    if (!img.CGImage) return out;

    const size_t SW = 180;
    size_t SH = (size_t)round((double)SW * img.size.height / MAX(1.0, img.size.width));
    if (SH > 420) SH = 420;
    uint8_t *buf = calloc(SW * SH * 4, 1);
    if (!buf) return out;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buf, SW, SH, 8, SW*4, cs, kCGImageAlphaPremultipliedLast);
    CGContextTranslateCTM(ctx, 0, SH);
    CGContextScaleCTM(ctx, 1, -1);
    CGContextDrawImage(ctx, CGRectMake(0, 0, SW, SH), img.CGImage);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);

    const int CELL = 8;
    int cols = (int)(SW / CELL), rows = (int)(SH / CELL);
    if (cols < 1 || rows < 1) { free(buf); return out; }

    int *redCnt   = calloc(cols * rows, sizeof(int));
    int *whiteCnt = calloc(cols * rows, sizeof(int));
    unsigned char *cand = calloc(cols * rows, 1);

    for (int cy = 0; cy < rows; cy++) {
        for (int cx = 0; cx < cols; cx++) {
            int rc = 0, wc = 0;
            for (int y = cy*CELL; y < cy*CELL+CELL && y < (int)SH; y++) {
                for (int x = cx*CELL; x < cx*CELL+CELL && x < (int)SW; x++) {
                    uint8_t *p = buf + (y*SW + x)*4;
                    int r = p[0], g = p[1], b = p[2];
                    if (r > 160 && g < 105 && b < 105) rc++;
                    else if (r > 200 && g > 200 && b > 200) wc++;
                }
            }
            redCnt[cy*cols+cx] = rc;
            whiteCnt[cy*cols+cx] = wc;
            if (rc >= 6 && wc >= 3 && wc >= rc * 0.18) cand[cy*cols+cx] = 1;
        }
    }

    // BFS gom cụm
    unsigned char *vis = calloc(cols*rows, 1);
    int dx[8] = {-1,0,1,-1,1,-1,0,1};
    int dy[8] = {-1,-1,-1,0,0,1,1,1};
    for (int i = 0; i < cols*rows; i++) {
        if (!cand[i] || vis[i]) continue;
        int stack[512]; int sp = 0; stack[sp++] = i; vis[i] = 1;
        int totalR = 0, totalW = 0, area = 0;
        double sx = 0, sy = 0;
        while (sp > 0) {
            int cur = stack[--sp];
            int cx = cur % cols, cy = cur / cols;
            totalR += redCnt[cur]; totalW += whiteCnt[cur];
            area++;
            double wx = redCnt[cur];
            sx += (cx*CELL + CELL/2.0) * wx;
            sy += (cy*CELL + CELL/2.0) * wx;
            for (int k = 0; k < 8; k++) {
                int nx = cx + dx[k], ny = cy + dy[k];
                if (nx < 0 || ny < 0 || nx >= cols || ny >= rows) continue;
                int ni = ny*cols + nx;
                if (cand[ni] && !vis[ni]) { vis[ni] = 1; if (sp < 512) stack[sp++] = ni; }
            }
        }
        if (area >= 2 && area <= 25 && totalR >= 15 && totalW >= 6 && totalR > 0) {
            double px = sx / totalR;
            double py = sy / totalR;
            double xPt = px / SW * screenSize.width;
            double yPt = py / SH * screenSize.height;
            [out addObject:[NSValue valueWithCGPoint:CGPointMake(xPt, yPt)]];
        }
    }
    free(vis); free(redCnt); free(whiteCnt); free(cand); free(buf);

    [out sortUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b) {
        CGPoint p1 = [a CGPointValue], p2 = [b CGPointValue];
        if (p1.y < p2.y) return NSOrderedAscending;
        if (p1.y > p2.y) return NSOrderedDescending;
        return p1.x < p2.x ? NSOrderedAscending : NSOrderedDescending;
    }];
    return out;
}

// OCR tìm nút OK / COLLECT / CLAIM / CONTINUE / DONE
static CGPoint detectOKButton(UIImage *img, CGSize screenSize, BOOL *found) {
    *found = NO;
    if (!img) return CGPointZero;
    VNImageRequestHandler *h = [[VNImageRequestHandler alloc] initWithCGImage:img.CGImage options:@{}];
    __block CGPoint result = CGPointZero;
    __block BOOL hit = NO;
    NSArray<NSString *> *words = @[@"ok", @"okay", @"collect", @"claim", @"continue", @"done", @"close"];
    VNRecognizeTextRequest *req = [[VNRecognizeTextRequest alloc] initWithCompletionHandler:^(VNRequest *r, NSError *e) {
        for (VNRecognizedTextObservation *obs in r.results) {
            VNRecognizedText *top = [[obs topCandidates:1] firstObject];
            if (!top) continue;
            NSString *txt = top.string.lowercaseString;
            for (NSString *w in words) {
                if ([txt isEqualToString:w] || [txt containsString:w]) {
                    CGRect bb = obs.boundingBox;
                    result = CGPointMake((bb.origin.x + bb.size.width/2.0) * screenSize.width,
                                         (1.0 - bb.origin.y - bb.size.height/2.0) * screenSize.height);
                    hit = YES;
                }
            }
        }
    }];
    req.recognitionLevel = VNRequestTextRecognitionLevelFast;
    req.recognitionLanguages = @[@"en-US"];
    req.usesLanguageCorrection = NO;
    [h performRequests:@[req] error:nil];
    *found = hit;
    return result;
}

// ===================== AUTO BATTLE =====================
@interface ACAutoBattle : NSObject
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) NSInteger targetsSeen;
@property (nonatomic, assign) NSInteger clickedCount;
@property (nonatomic, assign) NSInteger okClicks;
@property (nonatomic, strong) NSString *lastStatus;
@property (nonatomic, strong) NSMutableArray<NSValue *> *recentClicks;
+ (instancetype)shared;
- (void)start;
- (void)stop;
@end

@implementation ACAutoBattle {
    NSTimer *_timer;
    BOOL _busy;
    BOOL _wasInBattle;
    NSTimeInterval _lastTargetSeen;
    NSTimeInterval _lastOK;
}
+ (instancetype)shared {
    static ACAutoBattle *i; static dispatch_once_t o;
    dispatch_once(&o, ^{
        i = [ACAutoBattle new];
        i.recentClicks = [NSMutableArray array];
        i.lastStatus = @"idle";
    });
    return i;
}
- (void)start {
    if (_timer) return;
    self.enabled = YES;
    _lastTargetSeen = 0; _lastOK = 0; _wasInBattle = NO;
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.75 target:self selector:@selector(tick) userInfo:nil repeats:YES];
}
- (void)stop {
    self.enabled = NO;
    [_timer invalidate]; _timer = nil;
    _busy = NO;
}
- (void)tick {
    if (!self.enabled || _busy) return;
    _busy = YES;
    onMain(^{
        UIWindow *win = keyWin();
        if (!win) { _busy = NO; return; }
        UIImage *img = snapshot(win);
        CGSize sz = win.bounds.size;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            [self process:img size:sz];
            _busy = NO;
        });
    });
}
- (void)process:(UIImage *)img size:(CGSize)sz {
    NSTimeInterval now = CACurrentMediaTime();
    NSArray<NSValue *> *targets = detectCrosshairs(img, sz);
    self.targetsSeen = targets.count;

    // Dọn recent clicks > 3s
    NSMutableArray *keep = [NSMutableArray array];
    for (NSValue *v in self.recentClicks) {
        // Lưu thời gian kèm trong 1 mảng song song? Đơn giản: dùng count giới hạn
        [keep addObject:v];
        if (keep.count > 20) break;
    }
    self.recentClicks = keep;

    if (targets.count > 0) {
        _wasInBattle = YES;
        _lastTargetSeen = now;
        // Chọn target chưa click gần đây (cách > 40pt)
        NSValue *chosen = nil;
        for (NSValue *t in targets) {
            CGPoint p = [t CGPointValue];
            BOOL near = NO;
            for (NSValue *c in self.recentClicks) {
                CGPoint q = [c CGPointValue];
                if (hypot(p.x-q.x, p.y-q.y) < 40) { near = YES; break; }
            }
            if (!near) { chosen = t; break; }
        }
        if (!chosen) {
            // Tất cả đã click → coi như xong, đợi nhảy màn hình
            self.lastStatus = [NSString stringWithFormat:@"targets=%ld (all clicked)", (long)targets.count];
            return;
        }
        CGPoint p = [chosen CGPointValue];
        p.x += rnd(-8, 8); p.y += rnd(-8, 8);
        // giới hạn trong màn hình
        p.x = MAX(20, MIN(sz.width-20, p.x));
        p.y = MAX(20, MIN(sz.height-20, p.y));
        [self.recentClicks addObject:[NSValue valueWithCGPoint:p]];
        self.clickedCount++;
        self.lastStatus = [NSString stringWithFormat:@"targets=%ld clicked=%ld", (long)targets.count, (long)self.clickedCount];
        double hold = rnd(70, 140);
        doClick(p, hold);
        return;
    }

    // Không có target
    if (_wasInBattle && (now - _lastTargetSeen > 1.0)) {
        // Có thể vừa xong battle → tìm nút OK
        BOOL found = NO;
        CGPoint okPt = detectOKButton(img, sz, &found);
        if (found && (now - _lastOK > 2.5)) {
            _lastOK = now;
            self.okClicks++;
            self.lastStatus = [NSString stringWithFormat:@"OK clicked (#%ld)", (long)self.okClicks];
            doClick(okPt, rnd(70, 140));
            self.recentClicks = [NSMutableArray array];
            _wasInBattle = NO;
            return;
        }
        // Không thấy OK, vẫn để _wasInBattle=YES chờ thêm
        self.lastStatus = [NSString stringWithFormat:@"waiting OK... (%ld)", (long)targets.count];
    } else {
        self.lastStatus = [NSString stringWithFormat:@"idle | targets=%ld", (long)targets.count];
    }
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
#define C_PARCH [UIColor colorWithRed:0.96 green:0.88 blue:0.76 alpha:1]
#define C_WOOD  [UIColor colorWithRed:0.55 green:0.30 blue:0.14 alpha:1]
#define C_CARD  [UIColor colorWithRed:1.00 green:0.97 blue:0.92 alpha:1]
#define C_TEXT  [UIColor colorWithRed:0.48 green:0.24 blue:0.11 alpha:1]
#define C_QUAY  [UIColor colorWithRed:0.88 green:0.29 blue:0.13 alpha:1]
#define C_GOLD  [UIColor colorWithRed:0.98 green:0.78 blue:0.22 alpha:1]
#define C_GREEN [UIColor colorWithRed:0.25 green:0.68 blue:0.34 alpha:1]

@interface ACOverlay : NSObject
@property (nonatomic, strong) ACPassWindow *win;
@property (nonatomic, strong) UIButton *fab;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UILabel *status;
@property (nonatomic, strong) UILabel *battleStatus;
@property (nonatomic, strong) UILabel *speedLabel;
@property (nonatomic, strong) UISlider *slider;
@property (nonatomic, strong) UISwitch *spinSw;
@property (nonatomic, strong) UISwitch *battleSw;
@property (nonatomic, strong) UISwitch *humanSw;
@property (nonatomic, strong) NSTimer *uiTimer;
@property (nonatomic, strong) UIView *capture;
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
    if (self.win) { self.win.hidden = NO; return; }
    UIWindowScene *sc = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
        if ([s isKindOfClass:[UIWindowScene class]]) { sc = (UIWindowScene *)s; break; }
    if (!sc) sc = UIApplication.sharedApplication.windows.firstObject.windowScene;
    if (!sc) return;
    self.win = [[ACPassWindow alloc] initWithWindowScene:sc];
    self.win.frame = UIScreen.mainScreen.bounds;
    self.win.windowLevel = UIWindowLevelAlert + 2000;
    self.win.backgroundColor = UIColor.clearColor;
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = UIColor.clearColor;
    self.win.rootViewController = vc;
    self.win.hidden = NO;

    [self buildFab];
    [self buildPanel];
    self.panel.hidden = YES;
    self.uiTimer = [NSTimer scheduledTimerWithTimeInterval:0.2 target:self selector:@selector(refresh) userInfo:nil repeats:YES];
}
- (UIButton *)tile:(NSString *)t f:(CGRect)f {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = f; b.backgroundColor = C_CARD; b.layer.cornerRadius = 12;
    b.layer.borderWidth = 2.5;
    b.layer.borderColor = [UIColor colorWithRed:0.76 green:0.58 blue:0.38 alpha:1].CGColor;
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
    [self.fab setTitle:@"⚡" forState:UIControlStateNormal];
    self.fab.titleLabel.font = [UIFont systemFontOfSize:28];
    [self.fab addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.win.rootViewController.view addSubview:self.fab];
    [self.fab addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
}
- (void)drag:(UIPanGestureRecognizer *)g {
    CGPoint t = [g translationInView:self.win];
    CGPoint c = self.fab.center; c.x += t.x; c.y += t.y;
    CGSize b = UIScreen.mainScreen.bounds.size;
    c.x = MAX(34, MIN(b.width-34, c.x)); c.y = MAX(34, MIN(b.height-34, c.y));
    self.fab.center = c; [g setTranslation:CGPointZero inView:self.win];
}
- (void)togglePanel { self.panel.hidden = !self.panel.hidden; }

- (void)buildPanel {
    CGFloat w = MIN(UIScreen.mainScreen.bounds.size.width - 24, 370);
    CGFloat h = 560;
    CGRect sc = UIScreen.mainScreen.bounds;
    self.panel = [[UIView alloc] initWithFrame:CGRectMake((sc.size.width-w)/2, (sc.size.height-h)/2, w, h)];
    self.panel.backgroundColor = C_PARCH;
    self.panel.layer.cornerRadius = 20;
    self.panel.layer.borderWidth = 5;
    self.panel.layer.borderColor = C_WOOD.CGColor;
    [self.win.rootViewController.view addSubview:self.panel];

    UIView *hd = [[UIView alloc] initWithFrame:CGRectMake(0,0,w,52)];
    hd.backgroundColor = C_WOOD;
    hd.layer.cornerRadius = 14;
    hd.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    [self.panel addSubview:hd];
    UILabel *tt = [[UILabel alloc] initWithFrame:CGRectMake(16,8,w-80,36)];
    tt.text = @"ClkZypain"; tt.textColor = C_GOLD;
    tt.font = [UIFont boldSystemFontOfSize:24];
    [hd addSubview:tt];
    UIButton *cb = [UIButton buttonWithType:UIButtonTypeCustom];
    cb.frame = CGRectMake(w-52,10,36,32);
    cb.backgroundColor = C_QUAY; cb.layer.cornerRadius = 10;
    [cb setTitle:@"—" forState:UIControlStateNormal];
    cb.titleLabel.font = [UIFont boldSystemFontOfSize:20];
    [cb addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [hd addSubview:cb];

    self.status = [[UILabel alloc] initWithFrame:CGRectMake(16,58,w-32,22)];
    self.status.textAlignment = NSTextAlignmentCenter;
    self.status.textColor = C_TEXT; self.status.font = [UIFont boldSystemFontOfSize:12];
    [self.panel addSubview:self.status];

    self.battleStatus = [[UILabel alloc] initWithFrame:CGRectMake(16,82,w-32,20)];
    self.battleStatus.textAlignment = NSTextAlignmentCenter;
    self.battleStatus.textColor = C_TEXT; self.battleStatus.font = [UIFont boldSystemFontOfSize:11];
    [self.panel addSubview:self.battleStatus];

    self.speedLabel = [[UILabel alloc] initWithFrame:CGRectMake(16,106,w-32,20)];
    self.speedLabel.textAlignment = NSTextAlignmentCenter;
    self.speedLabel.textColor = C_TEXT; self.speedLabel.font = [UIFont boldSystemFontOfSize:13];
    [self.panel addSubview:self.speedLabel];

    self.slider = [[UISlider alloc] initWithFrame:CGRectMake(16,130,w-32,26)];
    self.slider.minimumValue = 0; self.slider.maximumValue = 1; self.slider.value = 0.5;
    self.slider.minimumTrackTintColor = C_QUAY;
    [self.slider addTarget:self action:@selector(speedChanged) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.slider];

    // Presets
    NSArray *presets = @[@"50", @"100", @"150", @"300", @"500", @"1000"];
    CGFloat bw = (w-32-25)/6.0;
    for (int i = 0; i < 6; i++) {
        UIButton *b = [self tile:presets[i] f:CGRectMake(16+i*(bw+5),160,bw,30)];
        b.titleLabel.font = [UIFont boldSystemFontOfSize:11];
        b.tag = 200+i;
        [b addTarget:self action:@selector(preset:) forControlEvents:UIControlEventTouchUpInside];
        [self.panel addSubview:b];
    }

    // Human switch
    UILabel *hl = [[UILabel alloc] initWithFrame:CGRectMake(16,200,220,26)];
    hl.text = @"Giống người (Random)"; hl.textColor = C_TEXT; hl.font = [UIFont boldSystemFontOfSize:13];
    [self.panel addSubview:hl];
    self.humanSw = [[UISwitch alloc] initWithFrame:CGRectMake(w-64,198,50,28)];
    self.humanSw.on = YES; self.humanSw.onTintColor = C_GREEN;
    [self.humanSw addTarget:self action:@selector(humanChanged) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.humanSw];

    // Auto Spin
    UILabel *sl = [[UILabel alloc] initWithFrame:CGRectMake(16,236,220,26)];
    sl.text = @"Auto Spin (điểm đã chọn)"; sl.textColor = C_TEXT; sl.font = [UIFont boldSystemFontOfSize:13];
    [self.panel addSubview:sl];
    self.spinSw = [[UISwitch alloc] initWithFrame:CGRectMake(w-64,234,50,28)];
    self.spinSw.onTintColor = C_GREEN;
    [self.spinSw addTarget:self action:@selector(spinChanged) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.spinSw];

    // Auto Battle
    UILabel *bl = [[UILabel alloc] initWithFrame:CGRectMake(16,272,220,26)];
    bl.text = @"Auto Attack/Raid (Crosshair)"; bl.textColor = C_TEXT; bl.font = [UIFont boldSystemFontOfSize:13];
    [self.panel addSubview:bl];
    self.battleSw = [[UISwitch alloc] initWithFrame:CGRectMake(w-64,270,50,28)];
    self.battleSw.onTintColor = C_QUAY;
    [self.battleSw addTarget:self action:@selector(battleChanged) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.battleSw];

    // Buttons
    UIButton *addBtn = [self tile:@"+ Điểm Spin" f:CGRectMake(16,310,110,36)];
    addBtn.backgroundColor = C_GOLD;
    [addBtn addTarget:self action:@selector(startCapture) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:addBtn];
    UIButton *clrBtn = [self tile:@"Xóa điểm" f:CGRectMake(w-116,310,100,36)];
    clrBtn.backgroundColor = C_QUAY; [clrBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [clrBtn addTarget:self action:@selector(clearPts) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:clrBtn];

    UIButton *testBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    testBtn.frame = CGRectMake(16,358,w-32,44);
    testBtn.backgroundColor = C_GREEN; testBtn.layer.cornerRadius = 12;
    [testBtn setTitle:@"▶ TEST CLICK (1 lần)" forState:UIControlStateNormal];
    [testBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    testBtn.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [testBtn addTarget:self action:@selector(testClick) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:testBtn];

    UILabel *info = [[UILabel alloc] initWithFrame:CGRectMake(16,414,w-32,130)];
    info.numberOfLines = 0; info.font = [UIFont systemFontOfSize:11]; info.textColor = C_TEXT;
    info.textAlignment = NSTextAlignmentCenter;
    info.text = @"HƯỚNG DẪN:\n1. '+ Điểm Spin' → chạm nút SPIN (màn chính)\n2. Bật Auto Spin → tool tự quay\n3. Bật Auto Attack/Raid → tự đập khi\n   thấy vòng ngắm đỏ trong màn Attack\n   và tự bấm OK khi xong\n\nĐang phát hiện: 0 vòng ngắm";
    [self.panel addSubview:info];
    info.tag = 999;

    [self updateSpeed];
    [self refresh];
}
- (void)speedChanged {
    double v = self.slider.value;
    double ms = round(50.0 * pow(20.0, v)); // 50 → 1000ms
    [ACEngine shared].intervalMs = ms;
    [self updateSpeed];
}
- (void)preset:(UIButton *)s {
    NSArray *vals = @[@50.0, @100.0, @150.0, @300.0, @500.0, @1000.0];
    [ACEngine shared].intervalMs = [vals[s.tag-200] doubleValue];
    [self updateSpeed];
}
- (void)updateSpeed {
    double ms = [ACEngine shared].intervalMs;
    self.speedLabel.text = [NSString stringWithFormat:@"Tốc độ Spin: %.0f ms", ms];
}
- (void)humanChanged { [ACEngine shared].humanize = self.humanSw.isOn; }
- (void)spinChanged {
    if (self.spinSw.isOn) [[ACEngine shared] start];
    else [[ACEngine shared] stop];
}
- (void)battleChanged {
    if (self.battleSw.isOn) [[ACAutoBattle shared] start];
    else [[ACAutoBattle shared] stop];
}
- (void)testClick {
    CGPoint p = CGPointMake(UIScreen.mainScreen.bounds.size.width*0.5,
                            UIScreen.mainScreen.bounds.size.height*0.88);
    dispatch_async(dispatch_get_global_queue(0,0), ^{
        doClick(p, 100);
    });
}
- (void)clearPts { [[ACEngine shared] clearPoints]; }
- (void)startCapture {
    self.panel.hidden = YES;
    self.capture = [[UIView alloc] initWithFrame:self.win.bounds];
    self.capture.backgroundColor = [UIColor colorWithRed:0 green:0.2 blue:0.4 alpha:0.35];
    [self.capture addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(captureTap:)]];
    UILabel *h = [[UILabel alloc] initWithFrame:CGRectMake(20, UIScreen.mainScreen.bounds.size.height/2-40, UIScreen.mainScreen.bounds.size.width-40, 80)];
    h.numberOfLines = 2; h.textAlignment = NSTextAlignmentCenter;
    h.text = @"CHẠM VÀO NÚT SPIN";
    h.textColor = C_GOLD; h.font = [UIFont boldSystemFontOfSize:18];
    h.backgroundColor = [UIColor colorWithWhite:0 alpha:0.65];
    h.layer.cornerRadius = 14; h.layer.masksToBounds = YES;
    [self.capture addSubview:h];
    [self.win.rootViewController.view addSubview:self.capture];
}
- (void)captureTap:(UITapGestureRecognizer *)t {
    CGPoint p = [t locationInView:self.win];
    [[ACEngine shared] addPoint:p];
    [self.capture removeFromSuperview];
    self.capture = nil;
    self.panel.hidden = NO;
}
- (void)refresh {
    ACEngine *e = [ACEngine shared];
    self.status.text = [NSString stringWithFormat:@"%@ | Spin clicks: %llu | Points: %lu",
        e.isRunning ? @"● SPIN ON" : @"○ SPIN OFF", e.totalClicks, (unsigned long)e.points.count];
    self.status.textColor = e.isRunning ? C_GREEN : C_TEXT;
    ACAutoBattle *b = [ACAutoBattle shared];
    self.battleStatus.text = [NSString stringWithFormat:@"Battle: %@ | %@",
        b.enabled ? @"ON" : @"OFF", b.lastStatus ?: @"idle"];
    self.battleStatus.textColor = b.enabled ? C_QUAY : C_TEXT;
    UILabel *info = [self.panel viewWithTag:999];
    if (info) {
        info.text = [NSString stringWithFormat:
            @"HƯỚNG DẪN:\n1. '+ Điểm Spin' → chạm nút SPIN\n2. Bật Auto Spin → tool tự quay\n3. Bật Auto Attack/Raid → tự đập\n   khi thấy vòng ngắm đỏ và bấm OK\n\nĐang phát hiện: %ld vòng ngắm\nĐã click target: %ld | OK: %ld",
            (long)b.targetsSeen, (long)b.clickedCount, (long)b.okClicks];
    }
}
@end

// ===================== ENTRY =====================
__attribute__((constructor))
static void ClkZypain_Init(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[ACOverlay shared] show];
    });
}