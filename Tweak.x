// CoinMasterSpeed v4 - full features, safe constructor
// No fishhook, no mach_absolute_time warp. Unity timeScale via symbol scan.
// UI attaches to keyWindow with pass-through view.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Vision/Vision.h>
#import <AudioToolbox/AudioToolbox.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <dispatch/dispatch.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

// ============================================================
// [1] STATE
// ============================================================
static float gSpeed = 3.0f;
static BOOL  gUnityWarp = NO;   // opt-in
static BOOL  gAutoPlay  = NO;   // opt-in

static void loadPrefs(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d objectForKey:@"cmspeed.speed"])  gSpeed     = [d floatForKey:@"cmspeed.speed"];
    if ([d objectForKey:@"cmspeed.uwarp"])  gUnityWarp = [d boolForKey:@"cmspeed.uwarp"];
    if (gSpeed < 1.0f) gSpeed = 1.0f;
    if (gSpeed > 1000.0f) gSpeed = 1000.0f;
}
static void savePrefs(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setFloat:gSpeed forKey:@"cmspeed.speed"];
    [d setBool:gUnityWarp forKey:@"cmspeed.uwarp"];
    [d synchronize];
}

// ============================================================
// [2] HOOK ANIMATION UIKIT (an toàn)
// ============================================================
static IMP o_a3, o_a2, o_a5, o_ct, o_la;

static void h_a3(id self, SEL _cmd, NSTimeInterval d, id a, id c) {
    NSTimeInterval nd = d / MAX(1.0f, gSpeed);
    if (nd < 0.001) nd = 0.001;
    ((void (*)(id, SEL, NSTimeInterval, id, id))o_a3)(self, _cmd, nd, a, c);
}
static void h_a2(id self, SEL _cmd, NSTimeInterval d, id a) {
    NSTimeInterval nd = d / MAX(1.0f, gSpeed);
    if (nd < 0.001) nd = 0.001;
    ((void (*)(id, SEL, NSTimeInterval, id))o_a2)(self, _cmd, nd, a);
}
static void h_a5(id self, SEL _cmd, NSTimeInterval d, NSTimeInterval dl,
                 NSUInteger o, id a, id c) {
    NSTimeInterval nd = d / MAX(1.0f, gSpeed);
    NSTimeInterval nl = dl / MAX(1.0f, gSpeed);
    if (nd < 0.001) nd = 0.001;
    ((void (*)(id, SEL, NSTimeInterval, NSTimeInterval, NSUInteger, id, id))o_a5)
        (self, _cmd, nd, nl, o, a, c);
}
static void h_ct(id self, SEL _cmd, CFTimeInterval d) {
    CFTimeInterval nd = d / MAX(1.0f, gSpeed);
    if (nd < 0.001) nd = 0.001;
    ((void (*)(id, SEL, CFTimeInterval))o_ct)(self, _cmd, nd);
}
static void h_la(id self, SEL _cmd, CAAnimation *an, NSString *k) {
    if (an && gSpeed > 1.0f && an.speed > 0.01f) an.speed *= gSpeed;
    ((void (*)(id, SEL, id, id))o_la)(self, _cmd, an, k);
}

static void ndInstallHooks(void) {
    Class c;
    if ((c = objc_getClass("UIView"))) {
        Method m;
        m = class_getClassMethod(c, @selector(animateWithDuration:animations:completion:));
        if (m && !o_a3) o_a3 = method_setImplementation(m, (IMP)h_a3);
        m = class_getClassMethod(c, @selector(animateWithDuration:animations:));
        if (m && !o_a2) o_a2 = method_setImplementation(m, (IMP)h_a2);
        m = class_getClassMethod(c, @selector(animateWithDuration:delay:options:animations:completion:));
        if (m && !o_a5) o_a5 = method_setImplementation(m, (IMP)h_a5);
    }
    if ((c = objc_getClass("CATransaction"))) {
        Method m = class_getClassMethod(c, @selector(setAnimationDuration:));
        if (m && !o_ct) o_ct = method_setImplementation(m, (IMP)h_ct);
    }
    if ((c = objc_getClass("CALayer"))) {
        Method m = class_getInstanceMethod(c, @selector(addAnimation:forKey:));
        if (m && !o_la) o_la = method_setImplementation(m, (IMP)h_la);
    }
}

// ============================================================
// [3] UNITY Time.timeScale QUA SYMBOL SCAN
// ============================================================
static void (*p_setTimeScale)(float) = NULL;
static float (*p_getTimeScale)(void) = NULL;
static int  gScanTries = 0;
static BOOL gScanDone  = NO;

static void ndScanUnity(void) {
    if (gScanDone) return;
    if (gScanTries++ > 30) { gScanDone = YES; return; }

    uint32_t cnt = _dyld_image_count();
    for (uint32_t i = 0; i < cnt && !gScanDone; i++) {
        const char *nm = _dyld_get_image_name(i);
        if (!nm || !strstr(nm, "UnityFramework")) continue;

        const struct mach_header_64 *hdr = (const void *)_dyld_get_image_header(i);
        if (!hdr || hdr->magic != MH_MAGIC_64) continue;
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);

        const struct segment_command_64 *link = NULL;
        const struct symtab_command *st = NULL;
        uintptr_t cur = (uintptr_t)(hdr + 1);
        for (uint32_t j = 0; j < hdr->ncmds; j++) {
            const struct load_command *lc = (const void *)cur;
            if (lc->cmd == LC_SEGMENT_64) {
                const struct segment_command_64 *s = (const void *)lc;
                if (!strcmp(s->segname, "__LINKEDIT")) link = s;
            } else if (lc->cmd == LC_SYMTAB) st = (const void *)lc;
            cur += lc->cmdsize;
        }
        if (!link || !st || !st->nsyms) continue;

        uintptr_t linkRuntime = (link->vmaddr + slide);
        const struct nlist_64 *syms = (const struct nlist_64 *)(linkRuntime + (st->symoff - link->fileoff));
        const char *strs = (const char *)(linkRuntime + (st->stroff - link->fileoff));

        for (uint32_t j = 0; j < st->nsyms; j++) {
            const char *sn = strs + syms[j].n_un.n_strx;
            if (!sn) continue;
            if (strstr(sn, "Time_set_timeScale")) p_setTimeScale = (void *)(syms[j].n_value + slide);
            if (strstr(sn, "Time_get_timeScale")) p_getTimeScale = (float *)(syms[j].n_value + slide);
        }
        if (p_setTimeScale) {
            gScanDone = YES;
            NSLog(@"[CMSpeed] Unity timeScale set=%p get=%p", p_setTimeScale, p_getTimeScale);
            break;
        }
    }
}

// ============================================================
// [4] TAP QUA UITOUCH KVC (best-effort, không cần entitlement)
// ============================================================
static UIWindow *ndKeyWindow(void) {
    UIApplication *app = UIApplication.sharedApplication;
    if (!app) return nil;
    UIWindow *best = nil;
    for (UIWindow *w in app.windows) {
        if (w.hidden || w.bounds.size.width < 100) continue;
        if (w.isKeyWindow) return w;
        if (!best) best = w;
    }
    return best;
}

static void ndTap(CGPoint p) {
    UIWindow *w = ndKeyWindow(); if (!w) return;
    UIView *target = [w hitTest:p withEvent:nil];
    if (!target) target = w;

    Class tc = NSClassFromString(@"_UITouch") ?: NSClassFromString(@"UITouch");
    if (!tc) return;

    @try {
        UITouch *t = [tc new];
        [t setValue:@(UITouchPhaseBegan) forKey:@"_phase"];
        [t setValue:w forKey:@"_window"];
        [t setValue:target forKey:@"_view"];
        [t setValue:[NSValue valueWithCGPoint:p] forKey:@"_locationInWindow"];
        [t setValue:[NSValue valueWithCGPoint:p] forKey:@"_previousLocationInWindow"];
        [t setValue:@1 forKey:@"_tapCount"];

        UIEvent *e = [UIEvent new];
        [e setValue:[NSSet setWithObject:t] forKey:@"_touches"];
        [e setValue:@(UIEventTypeTouches) forKey:@"_type"];

        [UIApplication.sharedApplication sendEvent:e];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            @try {
                UITouch *t2 = [tc new];
                [t2 setValue:@(UITouchPhaseEnded) forKey:@"_phase"];
                [t2 setValue:w forKey:@"_window"];
                [t2 setValue:target forKey:@"_view"];
                [t2 setValue:[NSValue valueWithCGPoint:p] forKey:@"_locationInWindow"];
                [t2 setValue:@1 forKey:@"_tapCount"];

                UIEvent *e2 = [UIEvent new];
                [e2 setValue:[NSSet setWithObject:t2] forKey:@"_touches"];
                [e2 setValue:@(UIEventTypeTouches) forKey:@"_type"];

                [UIApplication.sharedApplication sendEvent:e2];
            } @catch (NSException *ex) {}
        });
    } @catch (NSException *ex) { NSLog(@"[CMSpeed] tap err: %@", ex); }
}

// ============================================================
// [5] OCR AFK BOT
// ============================================================
static NSString *fold(NSString *s) {
    if (!s) return @"";
    NSString *f = [s stringByFoldingWithOptions:NSDiacriticInsensitiveSearch
                                         locale:[NSLocale localeWithLocaleIdentifier:@"vi_VN"]];
    return f.uppercaseString;
}
static BOOL gPanelOpen = NO;

@interface CMBot : NSObject
@property (nonatomic, assign) BOOL busy;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, assign) CGPoint lastTarget;
@property (nonatomic, assign) BOOL hasTarget;
@property (nonatomic, assign) NSUInteger tick;
+ (instancetype)shared;
- (void)start;
- (void)stop;
@end
@implementation CMBot
+ (instancetype)shared { static CMBot *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [CMBot new]; }); return s; }
- (void)start {
    if (self.timer) return;
    self.tick = 0; self.hasTarget = NO;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.4 target:self selector:@selector(step) userInfo:nil repeats:YES];
}
- (void)stop { [self.timer invalidate]; self.timer = nil; self.busy = NO; }
- (void)step {
    if (!gAutoPlay || gPanelOpen) return;
    self.tick++;
    if (self.tick % 5 == 1) {
        if (!self.busy) [self ocr];
    } else if (self.hasTarget) {
        CGPoint p = self.lastTarget;
        p.x += (arc4random_uniform(21) - 10) * 0.4;
        p.y += (arc4random_uniform(21) - 10) * 0.4;
        ndTap(p);
    }
}
- (void)ocr {
    self.busy = YES;
    __block UIImage *shot = nil;
    __block CGSize sz = CGSizeZero;
    dispatch_sync(dispatch_get_main_queue(), ^{
        UIWindow *w = ndKeyWindow(); if (!w) return;
        sz = w.bounds.size;
        CGFloat sc = 0.4;
        UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat defaultFormat];
        f.scale = sc; f.opaque = YES;
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc]
            initWithSize:CGSizeMake(sz.width * sc, sz.height * sc) format:f];
        shot = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            CGContextRef c = ctx.CGContext;
            CGContextScaleCTM(c, sc, sc);
            [w drawViewHierarchyInRect:CGRectMake(0, 0, sz.width, sz.height) afterScreenUpdates:NO];
        }];
    });
    if (!shot) { self.busy = NO; return; }
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        @autoreleasepool {
            static const struct { const char *k; int prio; } tg[] = {
                {"DAP",1},{"TAN CONG",1},{"DANH",1},{"CUOP",1},{"TIEU DIET",1},{"CONG KICH",1},
                {"NHAN",2},{"THU THAP",2},{"QUA TANG",2},{"LAY",2},{"THUONG",2},
                {"TIEP TUC",3},{"CHOI",3},{"SAN SANG",3},{"MIEN PHI",3},{"XAC NHAN",3},
                {"BO QUA",4},{"DONG",4},{"OK",4},{"SKIP",4},
                {"QUAY",5},{"SPIN",5},
            };
            static const char *bad[] = {"NAP","MUA","CUA HANG","SHOP","BUY","PURCHASE","CARD","THE"};
            int nTg = sizeof(tg)/sizeof(tg[0]);
            VNRecognizeTextRequest *req = [VNRecognizeTextRequest new];
            req.recognitionLevel = VNRequestTextRecognitionLevelFast;
            req.recognitionLanguages = @[@"en-US"];
            req.usesLanguageCorrection = NO;
            VNImageRequestHandler *h = [[VNImageRequestHandler alloc] initWithCGImage:shot.CGImage options:@{}];
            [h performRequests:@[req] error:nil];

            int bp = 999; CGPoint best = CGPointZero;
            for (VNRecognizedTextObservation *o in req.results) {
                VNRecognizedText *t = [[o topCandidates:1] firstObject];
                if (!t) continue;
                NSString *f = fold(t.string);
                BOOL badHit = NO;
                for (int b = 0; b < 8; b++) if ([f isEqualToString:[NSString stringWithUTF8String:bad[b]]]) { badHit = YES; break; }
                if (badHit) continue;
                for (int i = 0; i < nTg; i++) {
                    NSString *k = [NSString stringWithUTF8String:tg[i].k];
                    BOOL match = [f isEqualToString:k] || (k.length >= 4 && [f containsString:k]);
                    if (!match) continue;
                    if (tg[i].prio < bp) {
                        bp = tg[i].prio;
                        CGRect bb = o.boundingBox;
                        best = CGPointMake((bb.origin.x + bb.size.width/2) * sz.width,
                                           (1.0 - bb.origin.y - bb.size.height/2) * sz.height);
                    }
                }
            }
            if (bp < 999) { self.lastTarget = best; self.hasTarget = YES; }
            self.busy = NO;
        }
    });
}
@end

// ============================================================
// [6] MÀU MONOCHROME
// ============================================================
static UIColor *MBlack(void) { return [UIColor colorWithWhite:0.04 alpha:0.98]; }
static UIColor *MWhite(void) { return [UIColor colorWithWhite:0.96 alpha:1.0]; }
static UIColor *MGrey (void) { return [UIColor colorWithWhite:0.60 alpha:1.0]; }

// ============================================================
// [7] AVATAR (ảnh 2) — vector + fallback file
// ============================================================
static UIImage *gAvatarImg;
static UIImage *ndAvatar(CGFloat sz) {
    if (gAvatarImg) return gAvatarImg;
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    for (NSString *fn in @[@"nd_avatar.png", @"nd_avatar.jpg"]) {
        UIImage *ext = [UIImage imageWithContentsOfFile:[doc stringByAppendingPathComponent:fn]];
        if (ext) { gAvatarImg = ext; return ext; }
    }
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat defaultFormat];
    f.scale = 3;
    UIImage *img = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(sz, sz) format:f]
        imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGFloat W = sz, H = sz;
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGFloat bgc[] = {0.18,0.23,0.27,1, 0.36,0.45,0.52,1};
        CGGradientRef bg = CGGradientCreateWithColorComponents(cs, bgc, NULL, 2);
        CGContextDrawLinearGradient(c, bg, CGPointMake(0,0), CGPointMake(W,H), 0);
        CGGradientRelease(bg);

        [[UIColor colorWithWhite:0.86 alpha:1] setFill];
        UIBezierPath *col = [UIBezierPath bezierPath];
        [col moveToPoint:CGPointMake(0, H)]; [col addLineToPoint:CGPointMake(0, H*0.72)];
        [col addLineToPoint:CGPointMake(W*0.25, H*0.82)]; [col addLineToPoint:CGPointMake(W*0.35, H)];
        [col closePath]; [col fill];

        [[UIColor colorWithRed:0.94 green:0.86 blue:0.82 alpha:1] setFill];
        UIBezierPath *face = [UIBezierPath bezierPath];
        [face moveToPoint:CGPointMake(W*0.26, H*0.36)];
        [face addCurveToPoint:CGPointMake(W*0.22, H*0.72) controlPoint1:CGPointMake(W*0.22, H*0.50) controlPoint2:CGPointMake(W*0.20, H*0.62)];
        [face addCurveToPoint:CGPointMake(W*0.45, H*0.80) controlPoint1:CGPointMake(W*0.28, H*0.78) controlPoint2:CGPointMake(W*0.36, H*0.81)];
        [face addCurveToPoint:CGPointMake(W*0.70, H*0.74) controlPoint1:CGPointMake(W*0.54, H*0.80) controlPoint2:CGPointMake(W*0.63, H*0.78)];
        [face addCurveToPoint:CGPointMake(W*0.74, H*0.40) controlPoint1:CGPointMake(W*0.76, H*0.62) controlPoint2:CGPointMake(W*0.77, H*0.50)];
        [face closePath]; [face fill];

        [[UIColor colorWithRed:0.80 green:0.66 blue:0.62 alpha:0.55] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(W*0.24, H*0.56, W*0.20, H*0.10)] fill];

        [[UIColor colorWithRed:0.04 green:0.04 blue:0.06 alpha:1] setFill];
        UIBezierPath *hair = [UIBezierPath bezierPath];
        [hair moveToPoint:CGPointMake(W*0.02, H*0.40)]; [hair addLineToPoint:CGPointMake(W*0.06, H*0.10)];
        [hair addLineToPoint:CGPointMake(W*0.30, H*0.02)]; [hair addLineToPoint:CGPointMake(W*0.62, H*0.00)];
        [hair addLineToPoint:CGPointMake(W*0.92, H*0.08)]; [hair addLineToPoint:CGPointMake(W*1.00, H*0.30)];
        [hair addLineToPoint:CGPointMake(W*0.96, H*0.62)]; [hair addLineToPoint:CGPointMake(W*0.88, H*0.48)];
        [hair addLineToPoint:CGPointMake(W*0.84, H*0.72)]; [hair addLineToPoint:CGPointMake(W*0.78, H*0.46)];
        [hair addLineToPoint:CGPointMake(W*0.64, H*0.42)]; [hair addLineToPoint:CGPointMake(W*0.56, H*0.64)];
        [hair addLineToPoint:CGPointMake(W*0.48, H*0.44)]; [hair addLineToPoint:CGPointMake(W*0.34, H*0.66)];
        [hair addLineToPoint:CGPointMake(W*0.30, H*0.42)]; [hair addLineToPoint:CGPointMake(W*0.16, H*0.62)];
        [hair addLineToPoint:CGPointMake(W*0.12, H*0.42)]; [hair closePath]; [hair fill];

        [[UIColor colorWithRed:0.16 green:0.17 blue:0.19 alpha:1] setFill];
        UIBezierPath *eye = [UIBezierPath bezierPath];
        [eye moveToPoint:CGPointMake(W*0.56, H*0.50)];
        [eye addQuadCurveToPoint:CGPointMake(W*0.72, H*0.52) controlPoint:CGPointMake(W*0.64, H*0.47)];
        [eye addQuadCurveToPoint:CGPointMake(W*0.56, H*0.50) controlPoint:CGPointMake(W*0.65, H*0.57)];
        [eye closePath]; [eye fill];
        [[UIColor colorWithWhite:0.90 alpha:1] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(W*0.61, H*0.495, W*0.07, H*0.045)] fill];
        [[UIColor colorWithWhite:0.08 alpha:1] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(W*0.635, H*0.495, W*0.035, H*0.045)] fill];

        [[UIColor colorWithWhite:0.02 alpha:1] setStroke];
        UIBezierPath *lid = [UIBezierPath bezierPath];
        [lid moveToPoint:CGPointMake(W*0.55, H*0.505)];
        [lid addQuadCurveToPoint:CGPointMake(W*0.73, H*0.52) controlPoint:CGPointMake(W*0.64, H*0.47)];
        lid.lineWidth = MAX(1.5, sz*0.018); [lid stroke];

        [[UIColor colorWithWhite:0.05 alpha:0.85] setStroke];
        UIBezierPath *leye = [UIBezierPath bezierPath];
        [leye moveToPoint:CGPointMake(W*0.28, H*0.51)];
        [leye addQuadCurveToPoint:CGPointMake(W*0.44, H*0.54) controlPoint:CGPointMake(W*0.36, H*0.49)];
        leye.lineWidth = MAX(1.5, sz*0.018); [leye stroke];

        [[UIColor colorWithRed:0.62 green:0.05 blue:0.08 alpha:1] setFill];
        UIBezierPath *mark = [UIBezierPath bezierPath];
        [mark moveToPoint:CGPointMake(W*0.60, H*0.20)];
        [mark addCurveToPoint:CGPointMake(W*0.74, H*0.16) controlPoint1:CGPointMake(W*0.66, H*0.12) controlPoint2:CGPointMake(W*0.74, H*0.11)];
        [mark addCurveToPoint:CGPointMake(W*0.64, H*0.36) controlPoint1:CGPointMake(W*0.78, H*0.24) controlPoint2:CGPointMake(W*0.70, H*0.33)];
        [mark addCurveToPoint:CGPointMake(W*0.60, H*0.20) controlPoint1:CGPointMake(W*0.58, H*0.30) controlPoint2:CGPointMake(W*0.56, H*0.24)];
        [mark closePath]; [mark fill];

        void (^drop)(CGFloat, CGFloat, CGFloat) = ^(CGFloat x, CGFloat y, CGFloat r) {
            [[UIColor colorWithRed:0.62 green:0.05 blue:0.08 alpha:0.95] setFill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(x-r, y-r, r*2, r*2)] fill];
        };
        drop(W*0.26, H*0.58, W*0.025);
        drop(W*0.33, H*0.85, W*0.035);
        drop(W*0.86, H*0.72, W*0.020);
        drop(W*0.82, H*0.96, W*0.040);
        CGColorSpaceRelease(cs);
    }];
    gAvatarImg = img;
    return img;
}

// ============================================================
// [8] UI
// ============================================================
@interface NDPassView : UIView @end
@implementation NDPassView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    return (v == self) ? nil : v;
}
@end

static UIView *gRoot, *gIntro, *gDim, *gPanel;
static UIButton *gFab;
static UILabel *gSpeedLbl;
static UISlider *gSlider;
static BOOL gIntroDone = NO;
static BOOL gFabMoved = NO;
static CGPoint gDragStart;

static void ndEnsure(void);
static void ndShowPanel(void);
static void ndClosePanel(void);
static void ndRefresh(void);
static void ndDismissIntro(void);

@interface NDHelp : NSObject @end
@implementation NDHelp
+ (instancetype)shared { static NDHelp *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [NDHelp new]; }); return s; }
- (void)onFab {
    if (gFabMoved) { gFabMoved = NO; return; }
    ndShowPanel();
}
- (void)onPan:(UIPanGestureRecognizer *)g {
    if (!gRoot || !gFab) return;
    CGPoint t = [g translationInView:gRoot];
    if (g.state == UIGestureRecognizerStateBegan) { gDragStart = gFab.center; gFabMoved = NO; }
    else if (g.state == UIGestureRecognizerStateChanged) {
        if (fabs(t.x) > 3 || fabs(t.y) > 3) gFabMoved = YES;
        CGPoint c = CGPointMake(gDragStart.x + t.x, gDragStart.y + t.y);
        CGFloat hw = gFab.bounds.size.width / 2;
        c.x = MAX(hw + 4, MIN(gRoot.bounds.size.width - hw - 4, c.x));
        c.y = MAX(hw + 4, MIN(gRoot.bounds.size.height - hw - 4, c.y));
        gFab.center = c;
    } else if (g.state == UIGestureRecognizerStateEnded) {
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        [d setFloat:gFab.center.x forKey:@"cmspeed.fabx"];
        [d setFloat:gFab.center.y forKey:@"cmspeed.faby"];
        [d synchronize];
    }
}
- (void)onSlider:(UISlider *)s {
    float v = powf(10, s.value);
    gSpeed = roundf(v);
    if (gSpeed < 1) gSpeed = 1;
    if (gSpeed > 1000) gSpeed = 1000;
    savePrefs();
    ndRefresh();
}
- (void)onPreset:(UIButton *)b {
    static const float pre[] = {1, 10, 100, 1000};
    NSInteger i = b.tag - 100;
    if (i < 0 || i > 3) return;
    gSpeed = pre[i];
    savePrefs();
    ndRefresh();
}
- (void)onUWarp:(UIButton *)b {
    gUnityWarp = !gUnityWarp;
    savePrefs();
    if (gUnityWarp && !p_setTimeScale) ndScanUnity();
    ndRefresh();
}
- (void)onAuto:(UIButton *)b {
    gAutoPlay = !gAutoPlay;
    if (gAutoPlay) [[CMBot shared] start]; else [[CMBot shared] stop];
    ndRefresh();
}
- (void)onClose { ndClosePanel(); }
- (void)onDimTap:(UITapGestureRecognizer *)g {
    if (gPanel) {
        CGPoint p = [g locationInView:gPanel];
        if ([gPanel pointInside:p withEvent:nil]) return;
    }
    ndClosePanel();
}
- (void)introTap { ndDismissIntro(); }
@end

static UIButton *ndMonoBtn(NSString *title, NSInteger tag, SEL sel) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = tag;
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightBold];
    b.layer.borderWidth = 1.5;
    b.layer.borderColor = MWhite().CGColor;
    b.layer.cornerRadius = 6;
    b.backgroundColor = MBlack();
    [b setTitleColor:MWhite() forState:UIControlStateNormal];
    [b addTarget:[NDHelp shared] action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

static void ndEnsure(void) {
    UIWindow *w = ndKeyWindow();
    if (!w) return;
    if (!gRoot) {
        gRoot = [[NDPassView alloc] initWithFrame:w.bounds];
        gRoot.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        gRoot.backgroundColor = UIColor.clearColor;
    }
    if (gRoot.superview != w) {
        gRoot.frame = w.bounds;
        [w addSubview:gRoot];
    }
    if (!gFab) {
        CGFloat sz = 56;
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.bounds = CGRectMake(0, 0, sz, sz);
        [b setImage:ndAvatar(sz) forState:UIControlStateNormal];
        b.imageView.contentMode = UIViewContentModeScaleAspectFill;
        b.imageView.layer.cornerRadius = 14;
        b.imageView.clipsToBounds = YES;
        b.layer.cornerRadius = 16;
        b.layer.borderWidth = 2;
        b.layer.borderColor = MWhite().CGColor;
        b.layer.shadowColor = UIColor.blackColor.CGColor;
        b.layer.shadowOpacity = 0.7;
        b.layer.shadowRadius = 8;
        b.layer.shadowOffset = CGSizeMake(0, 3);
        [b addTarget:[NDHelp shared] action:@selector(onFab) forControlEvents:UIControlEventTouchUpInside];
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:[NDHelp shared] action:@selector(onPan:)];
        [b addGestureRecognizer:pan];
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        if ([ud objectForKey:@"cmspeed.fabx"])
            b.center = CGPointMake([ud floatForKey:@"cmspeed.fabx"], [ud floatForKey:@"cmspeed.faby"]);
        else
            b.center = CGPointMake(gRoot.bounds.size.width - 42, gRoot.bounds.size.height * 0.55);
        [gRoot addSubview:b];
        gFab = b;
    }
    if (!gIntroDone && !gDim && !gIntro) {
        // intro card
        CGFloat cw = MIN(gRoot.bounds.size.width - 40, 320);
        UIView *card = [[UIView alloc] initWithFrame:CGRectMake((gRoot.bounds.size.width - cw)/2, 16, cw, 84)];
        card.backgroundColor = MBlack();
        card.layer.borderWidth = 2;
        card.layer.borderColor = MWhite().CGColor;
        card.layer.cornerRadius = 12;
        card.layer.shadowColor = UIColor.blackColor.CGColor;
        card.layer.shadowOpacity = 0.8;
        card.layer.shadowRadius = 10;
        card.layer.shadowOffset = CGSizeMake(0, 4);
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:[NDHelp shared] action:@selector(introTap)];
        [card addGestureRecognizer:tap];
        UIImageView *av = [[UIImageView alloc] initWithImage:ndAvatar(52)];
        av.frame = CGRectMake(14, 16, 52, 52);
        av.layer.cornerRadius = 10; av.clipsToBounds = YES;
        av.layer.borderWidth = 1.5; av.layer.borderColor = MWhite().CGColor;
        [card addSubview:av];
        UILabel *t1 = [[UILabel alloc] initWithFrame:CGRectMake(78, 12, cw - 90, 22)];
        t1.text = @"TOOL ĐÃ KÍCH HOẠT";
        t1.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightHeavy];
        t1.textColor = MWhite(); [card addSubview:t1];
        UILabel *t2 = [[UILabel alloc] initWithFrame:CGRectMake(78, 36, cw - 90, 16)];
        t2.text = @"UI Speed 1x–1000x";
        t2.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightMedium];
        t2.textColor = MGrey(); [card addSubview:t2];
        UILabel *t3 = [[UILabel alloc] initWithFrame:CGRectMake(78, 54, cw - 90, 16)];
        t3.text = @"Chạm avatar để mở menu";
        t3.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightBold];
        t3.textColor = MWhite(); [card addSubview:t3];
        card.alpha = 0;
        [gRoot addSubview:card];
        gIntro = card;
        [UIView animateWithDuration:0.25 animations:^{ card.alpha = 1; } completion:^(BOOL f) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3000 * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{ ndDismissIntro(); });
        }];
    }
}

static void ndDismissIntro(void) {
    if (!gIntro) return;
    gIntroDone = YES;
    UIView *c = gIntro; gIntro = nil;
    [UIView animateWithDuration:0.2 animations:^{ c.alpha = 0; } completion:^(BOOL f) { [c removeFromSuperview]; }];
}

static void ndShowPanel(void) {
    if (gPanelOpen || !gRoot) return;
    gPanelOpen = YES;
    ndDismissIntro();

    UIView *dim = [[UIView alloc] initWithFrame:gRoot.bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
    dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    dim.alpha = 0;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:[NDHelp shared] action:@selector(onDimTap:)];
    [dim addGestureRecognizer:tap];
    gDim = dim;

    CGFloat pw = MIN(gRoot.bounds.size.width - 36, 320);
    CGFloat ph = 460;
    UIView *p = [[UIView alloc] initWithFrame:CGRectMake((gRoot.bounds.size.width - pw)/2,
                                                         (gRoot.bounds.size.height - ph)/2, pw, ph)];
    p.backgroundColor = MBlack();
    p.layer.borderWidth = 2;
    p.layer.borderColor = MWhite().CGColor;
    p.layer.cornerRadius = 14;
    p.layer.shadowColor = UIColor.blackColor.CGColor;
    p.layer.shadowOpacity = 0.9;
    p.layer.shadowRadius = 16;
    p.layer.shadowOffset = CGSizeMake(0, 6);
    gPanel = p;
    [dim addSubview:p];

    UIImageView *av = [[UIImageView alloc] initWithImage:ndAvatar(46)];
    av.frame = CGRectMake(14, 14, 46, 46);
    av.layer.cornerRadius = 8; av.clipsToBounds = YES;
    av.layer.borderWidth = 1.5; av.layer.borderColor = MWhite().CGColor;
    [p addSubview:av];
    UILabel *h1 = [[UILabel alloc] initWithFrame:CGRectMake(70, 14, pw - 82, 22)];
    h1.text = @"MONOCHROME TOOL";
    h1.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightHeavy];
    h1.textColor = MWhite(); [p addSubview:h1];
    UILabel *h2 = [[UILabel alloc] initWithFrame:CGRectMake(70, 38, pw - 82, 18)];
    h2.text = @"COIN MASTER SPEED";
    h2.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightMedium];
    h2.textColor = MGrey(); [p addSubview:h2];

    UIView *line = [[UIView alloc] initWithFrame:CGRectMake(14, 68, pw - 28, 1)];
    line.backgroundColor = [UIColor colorWithWhite:1 alpha:0.25];
    [p addSubview:line];

    UILabel *sl = [[UILabel alloc] initWithFrame:CGRectMake(14, 74, pw - 28, 26)];
    sl.textAlignment = NSTextAlignmentCenter;
    sl.font = [UIFont monospacedSystemFontOfSize:18 weight:UIFontWeightHeavy];
    sl.textColor = MWhite();
    gSpeedLbl = sl;
    [p addSubview:sl];

    CGFloat pad = 14, gap = 6;
    CGFloat bw = (pw - pad*2 - gap*3) / 4.0;
    static const int pre[] = {1, 10, 100, 1000};
    for (int i = 0; i < 4; i++) {
        UIButton *b = ndMonoBtn([NSString stringWithFormat:@"%dx", pre[i]], 100 + i, @selector(onPreset:));
        b.frame = CGRectMake(pad + i*(bw+gap), 104, bw, 30);
        [p addSubview:b];
    }

    UISlider *s = [[UISlider alloc] initWithFrame:CGRectMake(14, 142, pw - 28, 30)];
    s.minimumValue = 0; s.maximumValue = 3;
    s.minimumTrackTintColor = MWhite();
    s.maximumTrackTintColor = [UIColor colorWithWhite:0.3 alpha:1];
    s.thumbTintColor = MWhite();
    [s addTarget:[NDHelp shared] action:@selector(onSlider:) forControlEvents:UIControlEventValueChanged];
    gSlider = s;
    [p addSubview:s];

    UILabel *mn = [[UILabel alloc] initWithFrame:CGRectMake(14, 172, 40, 14)];
    mn.text = @"1x"; mn.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightBold]; mn.textColor = MGrey();
    [p addSubview:mn];
    UILabel *mx = [[UILabel alloc] initWithFrame:CGRectMake(pw - 58, 172, 44, 14)];
    mx.text = @"1000x"; mx.textAlignment = NSTextAlignmentRight;
    mx.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightBold]; mx.textColor = MGrey();
    [p addSubview:mx];

    UIView *line2 = [[UIView alloc] initWithFrame:CGRectMake(14, 194, pw - 28, 1)];
    line2.backgroundColor = [UIColor colorWithWhite:1 alpha:0.25];
    [p addSubview:line2];

    UILabel *l1 = [[UILabel alloc] initWithFrame:CGRectMake(14, 204, pw - 100, 30)];
    l1.text = @"UNITY TIME WARP";
    l1.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightBold];
    l1.textColor = MWhite(); [p addSubview:l1];
    UIButton *b1 = ndMonoBtn(@"OFF", 201, @selector(onUWarp:));
    b1.frame = CGRectMake(pw - 80, 206, 66, 26);
    [p addSubview:b1];

    UILabel *l2 = [[UILabel alloc] initWithFrame:CGRectMake(14, 242, pw - 100, 30)];
    l2.text = @"AUTO PLAY (OCR)";
    l2.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightBold];
    l2.textColor = MWhite(); [p addSubview:l2];
    UIButton *b2 = ndMonoBtn(@"OFF", 202, @selector(onAuto:));
    b2.frame = CGRectMake(pw - 80, 244, 66, 26);
    [p addSubview:b2];

    UILabel *info = [[UILabel alloc] initWithFrame:CGRectMake(14, 284, pw - 28, 118)];
    info.numberOfLines = 8;
    info.text = @"• SPEED: áp dụng cho animation UIKit\n  (overlay, popup, dialog).\n• UNITY TIME WARP: đặt Time.timeScale\n  cho Unity — thử ON, nếu văng thì OFF.\n• AUTO PLAY: OCR tìm nút QUAY / TẤN CÔNG\n  / NHẬN rồi tap. Có thể không hoạt\n  động nếu app không nhận fake touch.\n• Kết quả spin vẫn do server.";
    info.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightMedium];
    info.textColor = MGrey(); [p addSubview:info];

    UIButton *close = ndMonoBtn(@"ĐÓNG", 299, @selector(onClose));
    close.frame = CGRectMake(14, ph - 48, pw - 28, 34);
    [p addSubview:close];

    [gRoot addSubview:dim];
    ndRefresh();
    [UIView animateWithDuration:0.2 animations:^{ dim.alpha = 1; }];
}

static void ndClosePanel(void) {
    if (!gDim) { gPanelOpen = NO; return; }
    UIView *d = gDim;
    gDim = nil; gPanel = nil; gSpeedLbl = nil; gSlider = nil;
    gPanelOpen = NO;
    [UIView animateWithDuration:0.18 animations:^{ d.alpha = 0; } completion:^(BOOL f) { [d removeFromSuperview]; }];
}

static void ndRefresh(void) {
    if (!gPanel) return;
    if (gSpeedLbl) gSpeedLbl.text = [NSString stringWithFormat:@"SPEED %.0fx", gSpeed];
    static const float pre[] = {1, 10, 100, 1000};
    for (int i = 0; i < 4; i++) {
        UIButton *b = [gPanel viewWithTag:100 + i];
        if (!b) continue;
        BOOL sel = fabsf(gSpeed - pre[i]) < 0.5f;
        b.backgroundColor = sel ? MWhite() : MBlack();
        [b setTitleColor:sel ? MBlack() : MWhite() forState:UIControlStateNormal];
    }
    UIButton *b1 = [gPanel viewWithTag:201];
    if (b1) {
        b1.backgroundColor = gUnityWarp ? MWhite() : MBlack();
        [b1 setTitleColor:gUnityWarp ? MBlack() : MWhite() forState:UIControlStateNormal];
        [b1 setTitle:(gUnityWarp ? @"ON" : @"OFF") forState:UIControlStateNormal];
    }
    UIButton *b2 = [gPanel viewWithTag:202];
    if (b2) {
        b2.backgroundColor = gAutoPlay ? MWhite() : MBlack();
        [b2 setTitleColor:gAutoPlay ? MBlack() : MWhite() forState:UIControlStateNormal];
        [b2 setTitle:(gAutoPlay ? @"ON" : @"OFF") forState:UIControlStateNormal];
    }
    if (gSlider) gSlider.value = log10f(MAX(1.0f, gSpeed));
}

// ============================================================
// [9] POLLING / UNITY APPLY
// ============================================================
static void ndPoll(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        @autoreleasepool {
            ndEnsure();
            if (gUnityWarp && !p_setTimeScale) ndScanUnity();
            if (gUnityWarp && p_setTimeScale) {
                float ts = MIN(MAX(1.0f, gSpeed), 5.0f);
                p_setTimeScale(ts);
            }
        }
        ndPoll();
    });
}

__attribute__((constructor))
static void ndInit(void) {
    @autoreleasepool {
        loadPrefs();
        ndInstallHooks();
        ndPoll();
    }
}