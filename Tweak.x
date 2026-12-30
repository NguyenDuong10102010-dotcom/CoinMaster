// CoinMasterSpeed.dylib - Speed 1x-1000x + Auto-play (AFK bot) cho Coin Master
// Fixed: fishhook chỉ rebind ảnh .app/ + vm_protect trước khi ghi __DATA_CONST

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <AudioToolbox/AudioToolbox.h>
#import <Vision/Vision.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <mach-o/dyld.h>
#import <mach-o/nlist.h>
#import <mach-o/loader.h>
#import <dispatch/dispatch.h>
#import <sys/mman.h>
#import <unistd.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

// ============================================================
// [1] STATE
// ============================================================
static float gSpeed = 3.0f;
static BOOL  gTimeWarp = YES;
static BOOL  gAutoPlay = NO;

static void loadPrefs(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d objectForKey:@"cmspeed.speed"]) gSpeed = [d floatForKey:@"cmspeed.speed"];
    if ([d objectForKey:@"cmspeed.timewarp"]) gTimeWarp = [d boolForKey:@"cmspeed.timewarp"];
    if (gSpeed < 1.0f) gSpeed = 1.0f;
    if (gSpeed > 1000.0f) gSpeed = 1000.0f;
}
static void savePrefs(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setFloat:gSpeed forKey:@"cmspeed.speed"];
    [d setBool:gTimeWarp forKey:@"cmspeed.timewarp"];
    [d synchronize];
}

// ============================================================
// [2] FISHHOOK-LITE — chỉ rebind ảnh nằm trong .app/
// ============================================================
static const struct mach_header_64 *g_own_hdr;

static void makeWritable(void *addr, size_t len) {
    uintptr_t ps = (uintptr_t)getpagesize();
    uintptr_t start = (uintptr_t)addr & ~(ps - 1);
    uintptr_t end = ((uintptr_t)addr + len + ps - 1) & ~(ps - 1);
    kern_return_t kr = vm_protect(mach_task_self(), start, end - start, false,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) {
        mprotect((void *)start, end - start, PROT_READ | PROT_WRITE);
    }
}

static void rebind_section(const struct section_64 *sec, intptr_t slide,
                           const struct nlist_64 *syms, const char *strs,
                           const struct symtab_command *st,
                           const uint32_t *ind, const char *name, void *repl,
                           void **orig, BOOL needWritable) {
    const uint32_t *isym = ind + sec->reserved1;
    void **bind = (void **)((uintptr_t)slide + sec->addr);
    size_t cnt = sec->size / sizeof(void *);
    for (size_t i = 0; i < cnt; i++) {
        uint32_t si = isym[i];
        if (si == INDIRECT_SYMBOL_ABS || si == INDIRECT_SYMBOL_LOCAL ||
            si == (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) continue;
        if (si >= st->nsyms) continue;
        uint32_t strx = syms[si].n_un.n_strx;
        if (strx >= st->strsize) continue;
        const char *nm = strs + strx;
        if (nm[0] != '_' || strcmp(nm + 1, name)) continue;
        if (bind[i] == repl) continue;
        if (orig && !*orig) *orig = bind[i];
        if (needWritable) makeWritable(&bind[i], sizeof(void *));
        bind[i] = repl;
    }
}

static void rebind_image(const struct mach_header *h, intptr_t slide,
                         const char *name, void *repl, void **orig) {
    if (!h || h->magic != MH_MAGIC_64 || (const void *)h == (const void *)g_own_hdr) return;

    // CHỈ đụng tới app binary và framework nhúng trong .app/
    Dl_info di;
    if (!dladdr((const void *)h, &di) || !di.dli_fname || !strstr(di.dli_fname, ".app/")) return;

    const struct mach_header_64 *mh = (const struct mach_header_64 *)h;
    const struct segment_command_64 *link = NULL;
    const struct symtab_command *st = NULL;
    const struct dysymtab_command *ds = NULL;
    uintptr_t cur = (uintptr_t)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const void *)cur;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *s = (const void *)lc;
            if (!strcmp(s->segname, "__LINKEDIT")) link = s;
        } else if (lc->cmd == LC_SYMTAB) st = (const void *)lc;
        else if (lc->cmd == LC_DYSYMTAB) ds = (const void *)lc;
        cur += lc->cmdsize;
    }
    if (!link || !st || !ds || !ds->nindirectsyms) return;

    uintptr_t base = (uintptr_t)slide + link->vmaddr - link->fileoff;
    const struct nlist_64 *syms = (const void *)(base + st->symoff);
    const char *strs = (const char *)(base + st->stroff);
    const uint32_t *ind = (const void *)(base + ds->indirectsymoff);

    cur = (uintptr_t)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const void *)cur;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *s = (const void *)lc;
            BOOL isData = !strcmp(s->segname, "__DATA");
            BOOL isConst = !strcmp(s->segname, "__DATA_CONST") ||
                           !strcmp(s->segname, "__AUTH_CONST");
            if (isData || isConst) {
                const struct section_64 *sec = (const void *)(s + 1);
                for (uint32_t j = 0; j < s->nsects; j++, sec++) {
                    uint32_t t = sec->flags & SECTION_TYPE;
                    if (t == S_LAZY_SYMBOL_POINTERS || t == S_NON_LAZY_SYMBOL_POINTERS)
                        rebind_section(sec, slide, syms, strs, st, ind,
                                       name, repl, orig, isConst);
                }
            }
        }
        cur += lc->cmdsize;
    }
}

static void rebind_all(const char *name, void *repl, void **orig) {
    Dl_info di;
    if (dladdr((void *)&rebind_all, &di)) g_own_hdr = (const void *)di.dli_fbase;
    uint32_t cnt = _dyld_image_count();
    for (uint32_t i = 0; i < cnt; i++) {
        rebind_image(_dyld_get_image_header(i), _dyld_get_image_vmaddr_slide(i),
                     name, repl, orig);
    }
}

// ============================================================
// [3] TIME WARP
// ============================================================
static uint64_t (*o_mat)(void);
static uint64_t h_mat(void) {
    if (!o_mat) return mach_absolute_time();
    static uint64_t base_real = 0, base_scaled = 0;
    static float base_speed = 1.0f;
    uint64_t real = o_mat();
    if (base_real == 0) { base_real = real; base_scaled = real; base_speed = gSpeed; }
    if (!gTimeWarp) {
        base_scaled += (uint64_t)((double)(real - base_real) * (double)base_speed);
        base_real = real; base_speed = gSpeed;
        return real;
    }
    if (fabsf(base_speed - gSpeed) > 0.01f) {
        base_scaled += (uint64_t)((double)(real - base_real) * (double)base_speed);
        base_real = real; base_speed = gSpeed;
    }
    return base_scaled + (uint64_t)((double)(real - base_real) * (double)gSpeed);
}

static double (*o_cmt)(void);
static double h_cmt(void) {
    if (!o_cmt) return CACurrentMediaTime();
    static double base_real = 0, base_scaled = 0;
    static float base_speed = 1.0f;
    double real = o_cmt();
    if (base_real == 0) { base_real = real; base_scaled = real; base_speed = gSpeed; }
    if (!gTimeWarp) {
        base_scaled += (real - base_real) * (double)base_speed;
        base_real = real; base_speed = gSpeed;
        return real;
    }
    if (fabsf(base_speed - gSpeed) > 0.01f) {
        base_scaled += (real - base_real) * (double)base_speed;
        base_real = real; base_speed = gSpeed;
    }
    return base_scaled + (real - base_real) * (double)gSpeed;
}

// ============================================================
// [4] UI KIT SPEED HOOKS
// ============================================================
static IMP o_dl, o_uivA, o_ctA, o_clAdd;
static CADisplayLink *h_dl(Class self, SEL _cmd, id t, SEL s) {
    CADisplayLink *dl = ((CADisplayLink *(*)(id, SEL, id, SEL))o_dl)(self, _cmd, t, s);
    if (@available(iOS 15.0, *)) dl.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
    else dl.preferredFramesPerSecond = 120;
    return dl;
}
static void h_uivA(Class self, SEL _cmd, NSTimeInterval d, void (^a)(void), void (^c)(BOOL)) {
    ((void (*)(id, SEL, NSTimeInterval, id, id))o_uivA)(self, _cmd, d / gSpeed, a, c);
}
static void h_ctA(Class self, SEL _cmd, CFTimeInterval d) {
    ((void (*)(id, SEL, CFTimeInterval))o_ctA)(self, _cmd, d / gSpeed);
}
static void h_clAdd(CALayer *self, SEL _cmd, CAAnimation *an, NSString *k) {
    if (an && an.speed < gSpeed) an.speed = gSpeed;
    ((void (*)(id, SEL, id, id))o_clAdd)(self, _cmd, an, k);
}

// ============================================================
// [5] TOUCH SIM (IOHIDEvent)
// ============================================================
typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;

static IOHIDEventSystemClientRef (*p_HIDCreate)(CFAllocatorRef);
static void (*p_HIDDispatch)(IOHIDEventSystemClientRef, IOHIDEventRef);
static IOHIDEventRef (*p_HIDDigi)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
                                  uint32_t, uint32_t, double, double, double,
                                  double, double, double, uint32_t, uint32_t, uint32_t,
                                  Boolean, CFArrayRef);
static IOHIDEventSystemClientRef gHIDClient;
static BOOL gHIDLoaded;

static void loadHID(void) {
    if (gHIDLoaded) return;
    gHIDLoaded = YES;
    void *h = RTLD_DEFAULT;
    p_HIDCreate = dlsym(h, "IOHIDEventSystemClientCreate");
    p_HIDDispatch = dlsym(h, "IOHIDEventSystemClientDispatchEvent");
    p_HIDDigi = dlsym(h, "IOHIDEventCreateDigitizerEvent");
    if (!p_HIDCreate) {
        void *lib = dlopen("/System/Library/PrivateFrameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (lib) {
            p_HIDCreate = dlsym(lib, "IOHIDEventSystemClientCreate");
            p_HIDDispatch = dlsym(lib, "IOHIDEventSystemClientDispatchEvent");
            p_HIDDigi = dlsym(lib, "IOHIDEventCreateDigitizerEvent");
        }
    }
    NSLog(@"[CMSpeed] HID loaded: create=%p dispatch=%p digi=%p", p_HIDCreate, p_HIDDispatch, p_HIDDigi);
}
static void sendTouch(CGPoint ptPoints, BOOL down) {
    loadHID();
    if (!p_HIDCreate || !p_HIDDispatch || !p_HIDDigi) return;
    if (!gHIDClient) gHIDClient = p_HIDCreate(kCFAllocatorDefault);
    if (!gHIDClient) return;
    CGFloat scale = UIScreen.mainScreen.scale;
    double x = ptPoints.x * scale;
    double y = ptPoints.y * scale;
    uint64_t ts = o_mat ? o_mat() : mach_absolute_time();
    IOHIDEventRef ev = p_HIDDigi(kCFAllocatorDefault, ts, 3, 0, 0, 1, 0,
                                  x, y, 0, 0, 0, 0, 0, down ? 1 : 0, 0, true, NULL);
    if (!ev) return;
    p_HIDDispatch(gHIDClient, ev);
    CFRelease(ev);
}
static void tapAt(CGPoint p) {
    sendTouch(p, YES);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{ sendTouch(p, NO); });
}

// ============================================================
// [6] MÀU GAME
// ============================================================
static UIColor *cDark (void) { return [UIColor colorWithRed:0.29 green:0.17 blue:0.06 alpha:1]; }
static UIColor *cWood (void) { return [UIColor colorWithRed:0.65 green:0.42 blue:0.22 alpha:1]; }
static UIColor *cCream(void) { return [UIColor colorWithRed:0.97 green:0.92 blue:0.78 alpha:1]; }
static UIColor *cGold (void) { return [UIColor colorWithRed:1.00 green:0.76 blue:0.04 alpha:1]; }
static UIColor *cRed  (void) { return [UIColor colorWithRed:0.83 green:0.20 blue:0.15 alpha:1]; }
static UIColor *cInk  (void) { return [UIColor colorWithRed:0.35 green:0.20 blue:0.08 alpha:1]; }

// ============================================================
// [7] AUTO-PLAY BOT
// ============================================================
static NSString *foldText(NSString *s) {
    if (!s) return @"";
    NSString *f = [s stringByFoldingWithOptions:NSDiacriticInsensitiveSearch
                                         locale:[NSLocale localeWithLocaleIdentifier:@"vi_VN"]];
    return f.uppercaseString;
}
static BOOL panelOpenFlag = NO;

@interface CMBot : NSObject
@property (nonatomic, assign) BOOL running, busy, hasTarget;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, assign) CGPoint lastTarget;
@property (nonatomic, assign) NSUInteger tickCount;
+ (instancetype)shared;
- (void)start;
- (void)stop;
@end

@implementation CMBot
+ (instancetype)shared {
    static CMBot *s; static dispatch_once_t o;
    dispatch_once(&o, ^{ s = [CMBot new]; });
    return s;
}
- (void)start {
    if (self.running) return;
    self.running = YES;
    self.tickCount = 0;
    self.hasTarget = NO;
    [self scheduleNext:0.3];
}
- (void)stop {
    self.running = NO;
    [self.timer invalidate];
    self.timer = nil;
    self.busy = NO;
}
- (void)scheduleNext:(NSTimeInterval)d {
    if (!self.running) return;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:d target:self selector:@selector(tick)
                                                userInfo:nil repeats:NO];
}
- (void)tick {
    if (!self.running) return;
    if (panelOpenFlag) { [self scheduleNext:0.5]; return; }
    self.tickCount++;
    if (self.tickCount % 4 == 1) {
        if (!self.busy) [self doOCR];
        [self scheduleNext:1.0];
    } else {
        if (self.hasTarget) {
            CGPoint p = self.lastTarget;
            p.x += (arc4random_uniform(20) - 10) * 0.4;
            p.y += (arc4random_uniform(20) - 10) * 0.4;
            tapAt(p);
        }
        [self scheduleNext:0.3];
    }
}
- (void)doOCR {
    self.busy = YES;
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        __block UIImage *shot = nil;
        __block CGSize sz = CGSizeZero;
        dispatch_sync(dispatch_get_main_queue(), ^{
            UIWindow *w = nil;
            for (UIWindow *win in UIApplication.sharedApplication.windows) {
                if (win.isKeyWindow) { w = win; break; }
            }
            if (!w) w = UIApplication.sharedApplication.windows.firstObject;
            if (!w) return;
            sz = w.bounds.size;
            UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:sz];
            shot = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                [w drawViewHierarchyInRect:w.bounds afterScreenUpdates:NO];
            }];
        });
        if (!shot) { self.busy = NO; return; }

        static const struct { const char *k; int prio; } tg[] = {
            {"DAP",1},{"TAN CONG",1},{"DANH",1},{"CUOP",1},{"TIEU DIET",1},{"CONG KICH",1},{"DOT KICH",1},
            {"NHAN",2},{"THU THAP",2},{"QUA TANG",2},{"LAY",2},{"THUONG",2},{"CHEST",2},{"DAU",2},
            {"TIEP TUC",3},{"CHOI",3},{"SAN SANG",3},{"MIEN PHI",3},{"XAC NHAN",3},{"DONG Y",3},{"PLAY",3},
            {"BO QUA",4},{"DONG",4},{"OK",4},{"SKIP",4},{"CLOSE",4},
            {"QUAY",5},{"SPIN",5},
        };
        int nTg = sizeof(tg) / sizeof(tg[0]);

        VNRecognizeTextRequest *req = [[VNRecognizeTextRequest alloc] init];
        req.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
        req.recognitionLanguages = @[@"en-US"];
        req.usesLanguageCorrection = NO;
        VNImageRequestHandler *h = [[VNImageRequestHandler alloc] initWithCGImage:shot.CGImage options:@{}];
        NSError *err = nil;
        [h performRequests:@[req] error:&err];

        int bestPrio = 999; CGPoint best = CGPointZero;
        for (VNRecognizedTextObservation *o in req.results) {
            VNRecognizedText *top = [[o topCandidates:1] firstObject];
            if (!top) continue;
            NSString *folded = foldText(top.string);
            for (int i = 0; i < nTg; i++) {
                NSString *key = [NSString stringWithUTF8String:tg[i].k];
                BOOL match = [folded isEqualToString:key] ||
                             (key.length >= 4 && [folded containsString:key]);
                if (!match) continue;
                if (tg[i].prio < bestPrio) {
                    bestPrio = tg[i].prio;
                    CGRect bb = o.boundingBox;
                    CGFloat cx = (bb.origin.x + bb.size.width / 2) * sz.width;
                    CGFloat cy = (1.0 - bb.origin.y - bb.size.height / 2) * sz.height;
                    best = CGPointMake(cx, cy);
                }
            }
        }
        if (bestPrio < 999) {
            self.lastTarget = best;
            self.hasTarget = YES;
        }
        self.busy = NO;
    });
}
@end

// ============================================================
// [8] UI
// ============================================================
static UIButton *gFab;
static UIView *gOverlay;
static CALayer *gBotDot;
static UILabel *gSpeedLbl;
static BOOL gFabMoved = NO;
static CGPoint gFabDragStart;
static const NSInteger kPanelTag = 0xC0A1;
static const int gPresets[] = {1, 3, 10, 100, 1000};
static const int gPresetCount = 5;

static UIImage *makeFabIcon(CGFloat sz) {
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat defaultFormat];
    f.scale = 3;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(sz, sz) format:f]
            imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGRect r = CGRectMake(3, 3, sz - 6, sz - 6);
        CGContextSetShadowWithColor(c, CGSizeMake(0, 3), 4, [UIColor colorWithWhite:0 alpha:0.5].CGColor);
        [cDark() setFill];
        [[UIBezierPath bezierPathWithOvalInRect:r] fill];
        CGRect inner = CGRectInset(r, 3, 3);
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGFloat cols[] = { 0.82,0.56,0.28,1, 0.55,0.32,0.14,1 };
        CGGradientRef gr = CGGradientCreateWithColorComponents(cs, cols, NULL, 2);
        [[UIBezierPath bezierPathWithOvalInRect:inner] addClip];
        CGContextDrawLinearGradient(c, gr,
                                    CGPointMake(CGRectGetMinX(inner), CGRectGetMinY(inner)),
                                    CGPointMake(CGRectGetMinX(inner), CGRectGetMaxY(inner)), 0);
        CGGradientRelease(gr); CGColorSpaceRelease(cs);
        CGFloat cx = sz / 2, cy = sz / 2 + 1, w = sz * 0.42, h = sz * 0.30;
        UIBezierPath *cr = [UIBezierPath bezierPath];
        [cr moveToPoint:CGPointMake(cx - w/2, cy + h/2)];
        [cr addLineToPoint:CGPointMake(cx - w/2 - w*0.05, cy - h/2)];
        [cr addLineToPoint:CGPointMake(cx - w/4, cy)];
        [cr addLineToPoint:CGPointMake(cx, cy - h/2)];
        [cr addLineToPoint:CGPointMake(cx + w/4, cy)];
        [cr addLineToPoint:CGPointMake(cx + w/2 + w*0.05, cy - h/2)];
        [cr addLineToPoint:CGPointMake(cx + w/2, cy + h/2)];
        [cr closePath];
        [cGold() setFill]; [cr fill];
        [cDark() setStroke]; cr.lineWidth = 2.2; [cr stroke];
        for (int i = 0; i < 3; i++) {
            CGFloat jx = cx + (i - 1) * w * 0.28;
            CGFloat jy = cy - h/2 + (i == 1 ? 0 : h*0.15);
            [cRed() setFill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(jx - 2.5, jy - 2.5, 5, 5)] fill];
        }
    }];
}

@interface CMUI : NSObject
+ (instancetype)shared;
- (void)installFab;
- (void)updateBotDot;
- (void)onFabTap;
- (void)onFabPan:(UIPanGestureRecognizer *)g;
- (void)showPanel;
- (void)closePanel;
- (void)onSlider:(UISlider *)s;
- (void)onPreset:(UIButton *)b;
- (void)onTw:(UISwitch *)sw;
- (void)onBotTw:(UISwitch *)sw;
- (void)onCloseBtn;
- (void)onOverlayTap:(UITapGestureRecognizer *)g;
- (void)refreshSpeedLabel;
@end

@implementation CMUI
+ (instancetype)shared {
    static CMUI *s; static dispatch_once_t o;
    dispatch_once(&o, ^{ s = [CMUI new]; });
    return s;
}

- (void)installFab {
    if (gFab) return;
    UIWindow *w = nil;
    for (UIWindow *win in UIApplication.sharedApplication.windows) {
        if (win.isKeyWindow) { w = win; break; }
    }
    if (!w) w = UIApplication.sharedApplication.windows.firstObject;
    if (!w || w.bounds.size.width < 100) return;

    CGFloat sz = 56;
    gFab = [UIButton buttonWithType:UIButtonTypeCustom];
    gFab.bounds = CGRectMake(0, 0, sz, sz);
    [gFab setImage:makeFabIcon(sz) forState:UIControlStateNormal];
    [gFab addTarget:self action:@selector(onFabTap) forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onFabPan:)];
    [gFab addGestureRecognizer:pan];

    gBotDot = [CALayer layer];
    gBotDot.frame = CGRectMake(sz - 16, 2, 14, 14);
    gBotDot.backgroundColor = [UIColor colorWithRed:0.20 green:0.85 blue:0.30 alpha:1].CGColor;
    gBotDot.cornerRadius = 7;
    gBotDot.borderWidth = 2;
    gBotDot.borderColor = [UIColor whiteColor].CGColor;
    gBotDot.hidden = YES;
    [gFab.layer addSublayer:gBotDot];

    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    CGPoint c;
    if ([d objectForKey:@"cmspeed.fabx"]) {
        c = CGPointMake([d floatForKey:@"cmspeed.fabx"], [d floatForKey:@"cmspeed.faby"]);
        c.x = MAX(sz/2 + 4, MIN(w.bounds.size.width - sz/2 - 4, c.x));
        c.y = MAX(sz/2 + w.safeAreaInsets.top + 4, MIN(w.bounds.size.height - sz/2 - w.safeAreaInsets.bottom - 4, c.y));
    } else {
        c = CGPointMake(w.bounds.size.width - 44, w.bounds.size.height * 0.55);
    }
    gFab.center = c;
    [w addSubview:gFab];
    gFab.alpha = 0;
    [UIView animateWithDuration:0.3 animations:^{ gFab.alpha = 0.9; }];
}
- (void)updateBotDot { gBotDot.hidden = !gAutoPlay; }
- (void)onFabTap {
    if (gFabMoved) { gFabMoved = NO; return; }
    [self showPanel];
}
- (void)onFabPan:(UIPanGestureRecognizer *)g {
    UIWindow *w = gFab.window; if (!w) return;
    CGPoint t = [g translationInView:w];
    if (g.state == UIGestureRecognizerStateBegan) { gFabDragStart = gFab.center; gFabMoved = NO; }
    else if (g.state == UIGestureRecognizerStateChanged) {
        if (fabs(t.x) > 3 || fabs(t.y) > 3) gFabMoved = YES;
        CGPoint c = CGPointMake(gFabDragStart.x + t.x, gFabDragStart.y + t.y);
        CGFloat hw = gFab.bounds.size.width / 2;
        c.x = MAX(hw + 4, MIN(w.bounds.size.width - hw - 4, c.x));
        c.y = MAX(hw + w.safeAreaInsets.top + 4, MIN(w.bounds.size.height - hw - w.safeAreaInsets.bottom - 4, c.y));
        gFab.center = c;
    } else if (g.state == UIGestureRecognizerStateEnded) {
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        [d setFloat:gFab.center.x forKey:@"cmspeed.fabx"];
        [d setFloat:gFab.center.y forKey:@"cmspeed.faby"];
        [d synchronize];
    }
}
- (void)refreshSpeedLabel {
    if (!gSpeedLbl) return;
    gSpeedLbl.text = [NSString stringWithFormat:@"Tốc độ: %.0fx", gSpeed];
    if (gSpeed > 100) gSpeedLbl.textColor = [UIColor redColor];
    else gSpeedLbl.textColor = cInk();
}

- (void)showPanel {
    if (panelOpenFlag) return;
    UIWindow *w = gFab.window ?: UIApplication.sharedApplication.windows.firstObject;
    if (!w) return;
    panelOpenFlag = YES;

    CGFloat pw = MIN(w.bounds.size.width - 40, 340);
    CGFloat ph = 440;
    CGFloat px = (w.bounds.size.width - pw) / 2;
    CGFloat py = (w.bounds.size.height - ph) / 2;

    UIView *ov = [[UIView alloc] initWithFrame:w.bounds];
    ov.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
    ov.alpha = 0;
    gOverlay = ov;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onOverlayTap:)];
    [ov addGestureRecognizer:tap];

    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(px, py, pw, ph)];
    panel.backgroundColor = cWood();
    panel.layer.cornerRadius = 22;
    panel.layer.borderWidth = 5;
    panel.layer.borderColor = cDark().CGColor;
    panel.layer.shadowColor = [UIColor blackColor].CGColor;
    panel.layer.shadowOpacity = 0.6;
    panel.layer.shadowRadius = 12;
    panel.layer.shadowOffset = CGSizeMake(0, 6);
    panel.tag = kPanelTag;
    [ov addSubview:panel];

    UIView *inner = [[UIView alloc] initWithFrame:CGRectInset(panel.bounds, 10, 10)];
    inner.backgroundColor = cCream();
    inner.layer.cornerRadius = 14;
    inner.layer.borderWidth = 2;
    inner.layer.borderColor = cDark().CGColor;
    [panel addSubview:inner];
    CGFloat iw = inner.bounds.size.width;
    CGFloat ih = inner.bounds.size.height;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(16, 12, iw - 32, 30)];
    title.text = @"👑 TỐC ĐỘ & TỰ ĐỘNG 👑";
    title.textAlignment = NSTextAlignmentCenter;
    title.font = [UIFont boldSystemFontOfSize:18];
    title.textColor = cDark();
    [inner addSubview:title];

    UILabel *sub = [[UILabel alloc] initWithFrame:CGRectMake(16, 44, iw - 32, 18)];
    sub.text = @"Chọn nhanh hoặc kéo để chỉnh";
    sub.textAlignment = NSTextAlignmentCenter;
    sub.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    sub.textColor = cInk();
    [inner addSubview:sub];

    CGFloat pad = 10, gap = 6;
    CGFloat bw = (iw - pad * 2 - gap * (gPresetCount - 1)) / gPresetCount;
    CGFloat bh = 40, by = 68;
    for (int i = 0; i < gPresetCount; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.frame = CGRectMake(pad + i * (bw + gap), by, bw, bh);
        b.layer.cornerRadius = 8;
        b.layer.borderWidth = 2.5;
        b.layer.borderColor = cDark().CGColor;
        BOOL sel = (fabsf(gSpeed - gPresets[i]) < 0.5f);
        b.backgroundColor = sel ? cRed() : cGold();
        [b setTitle:[NSString stringWithFormat:@"%dx", gPresets[i]] forState:UIControlStateNormal];
        [b setTitleColor:sel ? cCream() : cInk() forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont boldSystemFontOfSize:14];
        b.tag = 100 + i;
        [b addTarget:self action:@selector(onPreset:) forControlEvents:UIControlEventTouchUpInside];
        [inner addSubview:b];
    }

    gSpeedLbl = [[UILabel alloc] initWithFrame:CGRectMake(16, 118, iw - 32, 22)];
    gSpeedLbl.textAlignment = NSTextAlignmentCenter;
    gSpeedLbl.font = [UIFont boldSystemFontOfSize:16];
    gSpeedLbl.textColor = cInk();
    [self refreshSpeedLabel];
    [inner addSubview:gSpeedLbl];

    UISlider *sl = [[UISlider alloc] initWithFrame:CGRectMake(16, 144, iw - 32, 32)];
    sl.minimumValue = 0;
    sl.maximumValue = 3;
    sl.value = log10f(MAX(1.0f, gSpeed));
    sl.minimumTrackTintColor = cRed();
    sl.maximumTrackTintColor = [UIColor colorWithWhite:0.75 alpha:1];
    sl.thumbTintColor = cGold();
    [sl addTarget:self action:@selector(onSlider:) forControlEvents:UIControlEventValueChanged];
    [inner addSubview:sl];
    UILabel *mn = [[UILabel alloc] initWithFrame:CGRectMake(16, 172, 40, 14)];
    mn.text = @"1x"; mn.font = [UIFont systemFontOfSize:10]; mn.textColor = cInk();
    [inner addSubview:mn];
    UILabel *mx = [[UILabel alloc] initWithFrame:CGRectMake(iw - 56, 172, 40, 14)];
    mx.text = @"1000x"; mx.textAlignment = NSTextAlignmentRight;
    mx.font = [UIFont systemFontOfSize:10]; mx.textColor = cInk();
    [inner addSubview:mx];

    UILabel *twLbl = [[UILabel alloc] initWithFrame:CGRectMake(pad + 4, 198, 220, 34)];
    twLbl.text = @"⚡ Tăng tốc Unity";
    twLbl.font = [UIFont boldSystemFontOfSize:14];
    twLbl.textColor = cInk();
    [inner addSubview:twLbl];
    UISwitch *tw = [[UISwitch alloc] initWithFrame:CGRectMake(iw - 51 - pad - 4, 198, 51, 31)];
    tw.on = gTimeWarp; tw.onTintColor = cRed(); tw.thumbTintColor = cGold();
    [tw addTarget:self action:@selector(onTw:) forControlEvents:UIControlEventValueChanged];
    [inner addSubview:tw];

    UILabel *botLbl = [[UILabel alloc] initWithFrame:CGRectMake(pad + 4, 240, 220, 34)];
    botLbl.text = @"🤖 Tự động chơi (AFK)";
    botLbl.font = [UIFont boldSystemFontOfSize:14];
    botLbl.textColor = cInk();
    [inner addSubview:botLbl];
    UISwitch *bot = [[UISwitch alloc] initWithFrame:CGRectMake(iw - 51 - pad - 4, 240, 51, 31)];
    bot.on = gAutoPlay; bot.onTintColor = cRed(); bot.thumbTintColor = cGold();
    [bot addTarget:self action:@selector(onBotTw:) forControlEvents:UIControlEventValueChanged];
    [inner addSubview:bot];

    UILabel *info = [[UILabel alloc] initWithFrame:CGRectMake(pad + 4, 282, iw - pad * 2 - 8, 60)];
    info.numberOfLines = 3;
    info.text = @"Tự động: OCR tìm nút QUAY/Tấn công/Nhận...\nTăng tốc Unity >100x dễ lỗi mạng → dùng 10x-50x.\nKết quả spin vẫn do server quyết định.";
    info.font = [UIFont systemFontOfSize:10];
    info.textColor = cInk();
    [inner addSubview:info];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.frame = CGRectMake(pad, ih - 56, iw - pad * 2, 46);
    close.backgroundColor = cRed();
    close.layer.cornerRadius = 12;
    close.layer.borderWidth = 3;
    close.layer.borderColor = cDark().CGColor;
    [close setTitle:@"ĐÓNG" forState:UIControlStateNormal];
    [close setTitleColor:cCream() forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    [close addTarget:self action:@selector(onCloseBtn) forControlEvents:UIControlEventTouchUpInside];
    [inner addSubview:close];

    [w addSubview:ov];
    [UIView animateWithDuration:0.2 animations:^{ ov.alpha = 1; }];
}
- (void)closePanel {
    if (!gOverlay) { panelOpenFlag = NO; return; }
    UIView *ov = gOverlay; gOverlay = nil; panelOpenFlag = NO;
    [UIView animateWithDuration:0.18 animations:^{ ov.alpha = 0; }
                     completion:^(BOOL f) { [ov removeFromSuperview]; }];
}
- (void)onSlider:(UISlider *)s {
    float v = powf(10, s.value);
    gSpeed = roundf(v);
    if (gSpeed < 1) gSpeed = 1;
    if (gSpeed > 1000) gSpeed = 1000;
    [self refreshSpeedLabel];
    savePrefs();
}
- (void)onPreset:(UIButton *)b {
    int idx = (int)b.tag - 100;
    if (idx < 0 || idx >= gPresetCount) return;
    gSpeed = (float)gPresets[idx];
    savePrefs();
    [self refreshSpeedLabel];
    UIView *panel = [gOverlay viewWithTag:kPanelTag];
    UIView *inner = panel.subviews.firstObject;
    for (UIView *v in inner.subviews) {
        if ([v isKindOfClass:[UIButton class]] && v.tag >= 100 && v.tag < 110) {
            UIButton *bu = (UIButton *)v;
            int i2 = (int)v.tag - 100;
            BOOL sel = (i2 == idx);
            bu.backgroundColor = sel ? cRed() : cGold();
            [bu setTitleColor:sel ? cCream() : cInk() forState:UIControlStateNormal];
        }
    }
    for (UIView *v in inner.subviews) {
        if ([v isKindOfClass:[UISlider class]]) ((UISlider *)v).value = log10f(gSpeed);
    }
    AudioServicesPlaySystemSound(1104);
}
- (void)onTw:(UISwitch *)sw { gTimeWarp = sw.isOn; savePrefs(); AudioServicesPlaySystemSound(1104); }
- (void)onBotTw:(UISwitch *)sw {
    gAutoPlay = sw.isOn;
    if (gAutoPlay) [[CMBot shared] start]; else [[CMBot shared] stop];
    [self updateBotDot];
    AudioServicesPlaySystemSound(1104);
}
- (void)onCloseBtn { [self closePanel]; }
- (void)onOverlayTap:(UITapGestureRecognizer *)g {
    UIView *panel = [g.view viewWithTag:kPanelTag];
    if (panel) {
        CGPoint p = [g locationInView:panel];
        if ([panel pointInside:p withEvent:nil]) return;
    }
    [self closePanel];
}
@end

// ============================================================
// [9] KHỞI ĐỘNG
// ============================================================
static void scheduleUIInstall(void) {
    UIWindow *w = nil;
    for (UIWindow *win in UIApplication.sharedApplication.windows) {
        if (win.isKeyWindow) { w = win; break; }
    }
    if (!w || w.bounds.size.width < 100) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{ scheduleUIInstall(); });
        return;
    }
    [[CMUI shared] installFab];
}

__attribute__((constructor))
static void init_speed_hack(void) {
    loadPrefs();
    NSLog(@"[CMSpeed] loaded — speed=%.1fx, tw=%d", gSpeed, (int)gTimeWarp);

    Class c;
    if ((c = objc_getClass("CADisplayLink"))) {
        Method m = class_getClassMethod(c, @selector(displayLinkWithTarget:selector:));
        if (m) o_dl = method_setImplementation(m, (IMP)h_dl);
    }
    if ((c = objc_getClass("UIView"))) {
        Method m = class_getClassMethod(c, @selector(animateWithDuration:animations:completion:));
        if (m) o_uivA = method_setImplementation(m, (IMP)h_uivA);
    }
    if ((c = objc_getClass("CATransaction"))) {
        Method m = class_getClassMethod(c, @selector(setAnimationDuration:));
        if (m) o_ctA = method_setImplementation(m, (IMP)h_ctA);
    }
    if ((c = objc_getClass("CALayer"))) {
        Method m = class_getInstanceMethod(c, @selector(addAnimation:forKey:));
        if (m) o_clAdd = method_setImplementation(m, (IMP)h_clAdd);
    }

    // Chỉ rebind trong .app/ (CoinMaster + UnityFramework + frameworks nhúng)
    rebind_all("mach_absolute_time", (void *)h_mat, (void **)&o_mat);
    rebind_all("CACurrentMediaTime", (void *)h_cmt, (void **)&o_cmt);
    if (!o_mat) o_mat = dlsym(RTLD_DEFAULT, "mach_absolute_time");
    NSLog(@"[CMSpeed] rebind: mat=%p cmt=%p", o_mat, o_cmt);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{ scheduleUIInstall(); });
}