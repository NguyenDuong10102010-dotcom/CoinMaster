// CoinMasterSpeed.dylib - Speed 1x-1000x + Auto AFK + Menu nổi Monochrome
// UI: UIWindow riêng (pass-through) + Avatar vector + Intro + Monochrome Alert Box

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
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
static BOOL  gWarpReset = NO;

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
// [2] FISHHOOK-LITE (chỉ ảnh trong .app/)
// ============================================================
static const struct mach_header_64 *g_own_hdr;

static void makeWritable(void *addr, size_t len) {
    uintptr_t ps = (uintptr_t)getpagesize();
    uintptr_t start = (uintptr_t)addr & ~(ps - 1);
    uintptr_t end = ((uintptr_t)addr + len + ps - 1) & ~(ps - 1);
    vm_protect(mach_task_self(), start, end - start, false,
               VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
}

static void rebind_section(const struct section_64 *sec, intptr_t slide,
                           const struct nlist_64 *syms, const char *strs,
                           const struct symtab_command *st,
                           const uint32_t *ind, const char *name, void *repl,
                           void **orig, BOOL needW) {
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
        if (needW) makeWritable(&bind[i], sizeof(void *));
        bind[i] = repl;
    }
}

static void rebind_image(const struct mach_header *h, intptr_t slide,
                         const char *name, void *repl, void **orig) {
    if (!h || h->magic != MH_MAGIC_64 || (const void *)h == (const void *)g_own_hdr) return;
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
                        rebind_section(sec, slide, syms, strs, st, ind, name, repl, orig, isConst);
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
    for (uint32_t i = 0; i < cnt; i++)
        rebind_image(_dyld_get_image_header(i), _dyld_get_image_vmaddr_slide(i), name, repl, orig);
}

// ============================================================
// [3] TIME WARP
// ============================================================
static uint64_t (*o_mat)(void);
static uint64_t h_mat(void) {
    if (!o_mat) return mach_absolute_time();
    static uint64_t base_real = 0, base_scaled = 0;
    static float base_speed = 1.0f;
    if (gWarpReset) { gWarpReset = NO; base_real = 0; base_scaled = 0; }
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
    if (gWarpReset) { gWarpReset = NO; base_real = 0; base_scaled = 0; }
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
    dl.preferredFramesPerSecond = 120;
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
// [5] TOUCH SIM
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
}
static void sendTouch(CGPoint pt, BOOL down) {
    loadHID();
    if (!p_HIDCreate || !p_HIDDispatch || !p_HIDDigi) return;
    if (!gHIDClient) gHIDClient = p_HIDCreate(kCFAllocatorDefault);
    if (!gHIDClient) return;
    CGFloat sc = UIScreen.mainScreen.scale;
    uint64_t ts = o_mat ? o_mat() : mach_absolute_time();
    IOHIDEventRef ev = p_HIDDigi(kCFAllocatorDefault, ts, 3, 0, 0, 1, 0,
                                  pt.x * sc, pt.y * sc, 0, 0, 0, 0, 0, down ? 1 : 0, 0, true, NULL);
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
// [6] AVATAR (vẽ lại ảnh 2) + fallback file
// ============================================================
static UIImage *NDAvatarImage(CGFloat sz) {
    // Nếu người dùng đặt file thật vào Documents/nd_avatar.png thì dùng
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    for (NSString *fn in @[@"nd_avatar.png", @"nd_avatar.jpg"]) {
        NSString *p = [doc stringByAppendingPathComponent:fn];
        UIImage *ext = [UIImage imageWithContentsOfFile:p];
        if (ext) return ext;
    }

    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat defaultFormat];
    f.scale = 3;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(sz, sz) format:f]
            imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGFloat W = sz, H = sz;

        // nền xám xanh nhạt
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGFloat bgc[] = {0.18,0.23,0.27,1, 0.36,0.45,0.52,1};
        CGGradientRef bg = CGGradientCreateWithColorComponents(cs, bgc, NULL, 2);
        CGContextDrawLinearGradient(c, bg, CGPointMake(0,0), CGPointMake(W,H), 0);
        CGGradientRelease(bg);

        // áo/cổ trắng xám góc dưới trái
        [[UIColor colorWithWhite:0.86 alpha:1] setFill];
        UIBezierPath *col = [UIBezierPath bezierPath];
        [col moveToPoint:CGPointMake(0, H)];
        [col addLineToPoint:CGPointMake(0, H*0.72)];
        [col addLineToPoint:CGPointMake(W*0.25, H*0.82)];
        [col addLineToPoint:CGPointMake(W*0.35, H)];
        [col closePath]; [col fill];

        // mặt
        [[UIColor colorWithRed:0.94 green:0.86 blue:0.82 alpha:1] setFill];
        UIBezierPath *face = [UIBezierPath bezierPath];
        [face moveToPoint:CGPointMake(W*0.26, H*0.36)];
        [face addCurveToPoint:CGPointMake(W*0.22, H*0.72)
                controlPoint1:CGPointMake(W*0.22, H*0.50)
                controlPoint2:CGPointMake(W*0.20, H*0.62)];
        [face addCurveToPoint:CGPointMake(W*0.45, H*0.80)
                controlPoint1:CGPointMake(W*0.28, H*0.78)
                controlPoint2:CGPointMake(W*0.36, H*0.81)];
        [face addCurveToPoint:CGPointMake(W*0.70, H*0.74)
                controlPoint1:CGPointMake(W*0.54, H*0.80)
                controlPoint2:CGPointMake(W*0.63, H*0.78)];
        [face addCurveToPoint:CGPointMake(W*0.74, H*0.40)
                controlPoint1:CGPointMake(W*0.76, H*0.62)
                controlPoint2:CGPointMake(W*0.77, H*0.50)];
        [face closePath]; [face fill];

        // bóng má
        [[UIColor colorWithRed:0.80 green:0.66 blue:0.62 alpha:0.55] setFill];
        UIBezierPath *cheek = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(W*0.24, H*0.56, W*0.20, H*0.10)];
        [cheek fill];

        // tóc đen lớn phủ trán + xõa
        [[UIColor colorWithRed:0.04 green:0.04 blue:0.06 alpha:1] setFill];
        UIBezierPath *hair = [UIBezierPath bezierPath];
        [hair moveToPoint:CGPointMake(W*0.02, H*0.40)];
        [hair addLineToPoint:CGPointMake(W*0.06, H*0.10)];
        [hair addLineToPoint:CGPointMake(W*0.30, H*0.02)];
        [hair addLineToPoint:CGPointMake(W*0.62, H*0.00)];
        [hair addLineToPoint:CGPointMake(W*0.92, H*0.08)];
        [hair addLineToPoint:CGPointMake(W*1.00, H*0.30)];
        [hair addLineToPoint:CGPointMake(W*0.96, H*0.62)];
        [hair addLineToPoint:CGPointMake(W*0.88, H*0.48)];
        [hair addLineToPoint:CGPointMake(W*0.84, H*0.72)];
        [hair addLineToPoint:CGPointMake(W*0.78, H*0.46)];
        // mái chữ V đổ sang trái che mắt
        [hair addLineToPoint:CGPointMake(W*0.64, H*0.42)];
        [hair addLineToPoint:CGPointMake(W*0.56, H*0.64)];
        [hair addLineToPoint:CGPointMake(W*0.48, H*0.44)];
        [hair addLineToPoint:CGPointMake(W*0.34, H*0.66)];
        [hair addLineToPoint:CGPointMake(W*0.30, H*0.42)];
        [hair addLineToPoint:CGPointMake(W*0.16, H*0.62)];
        [hair addLineToPoint:CGPointMake(W*0.12, H*0.42)];
        [hair closePath];
        [hair fill];

        // lọn tóc trái rủ dài
        UIBezierPath *bang = [UIBezierPath bezierPath];
        [bang moveToPoint:CGPointMake(W*0.22, H*0.30)];
        [bang addLineToPoint:CGPointMake(W*0.34, H*0.52)];
        [bang addLineToPoint:CGPointMake(W*0.26, H*0.80)];
        [bang addLineToPoint:CGPointMake(W*0.18, H*0.50)];
        [bang closePath]; [bang fill];

        // mắt phải (nhìn rõ)
        [[UIColor colorWithRed:0.16 green:0.17 blue:0.19 alpha:1] setFill];
        UIBezierPath *eye = [UIBezierPath bezierPath];
        [eye moveToPoint:CGPointMake(W*0.56, H*0.50)];
        [eye addQuadCurveToPoint:CGPointMake(W*0.72, H*0.52) controlPoint:CGPointMake(W*0.64, H*0.47)];
        [eye addQuadCurveToPoint:CGPointMake(W*0.56, H*0.50) controlPoint:CGPointMake(W*0.65, H*0.57)];
        [eye closePath]; [eye fill];
        // lòng trắng mắt
        [[UIColor colorWithWhite:0.90 alpha:1] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(W*0.61, H*0.495, W*0.07, H*0.045)] fill];
        [[UIColor colorWithWhite:0.08 alpha:1] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(W*0.635, H*0.495, W*0.035, H*0.045)] fill];
        // mí trên đậm
        [[UIColor colorWithWhite:0.02 alpha:1] setStroke];
        UIBezierPath *lid = [UIBezierPath bezierPath];
        [lid moveToPoint:CGPointMake(W*0.55, H*0.505)];
        [lid addQuadCurveToPoint:CGPointMake(W*0.73, H*0.52) controlPoint:CGPointMake(W*0.64, H*0.47)];
        lid.lineWidth = MAX(1.5, sz*0.018); [lid stroke];

        // mắt trái ẩn dưới tóc (chỉ nét tối)
        [[UIColor colorWithWhite:0.05 alpha:0.85] setStroke];
        UIBezierPath *leye = [UIBezierPath bezierPath];
        [leye moveToPoint:CGPointMake(W*0.28, H*0.51)];
        [leye addQuadCurveToPoint:CGPointMake(W*0.44, H*0.54) controlPoint:CGPointMake(W*0.36, H*0.49)];
        leye.lineWidth = MAX(1.5, sz*0.018); [leye stroke];

        // mũi + miệng
        [[UIColor colorWithRed:0.66 green:0.52 blue:0.48 alpha:1] setStroke];
        UIBezierPath *nose = [UIBezierPath bezierPath];
        [nose moveToPoint:CGPointMake(W*0.52, H*0.62)];
        [nose addLineToPoint:CGPointMake(W*0.55, H*0.66)];
        nose.lineWidth = MAX(1, sz*0.01); [nose stroke];
        [[UIColor colorWithRed:0.45 green:0.32 blue:0.30 alpha:1] setStroke];
        UIBezierPath *mouth = [UIBezierPath bezierPath];
        [mouth moveToPoint:CGPointMake(W*0.46, H*0.73)];
        [mouth addQuadCurveToPoint:CGPointMake(W*0.55, H*0.735) controlPoint:CGPointMake(W*0.50, H*0.745)];
        mouth.lineWidth = MAX(1.2, sz*0.012); [mouth stroke];

        // vết đỏ trên trán/tóc phải
        [[UIColor colorWithRed:0.62 green:0.05 blue:0.08 alpha:1] setFill];
        UIBezierPath *mark = [UIBezierPath bezierPath];
        [mark moveToPoint:CGPointMake(W*0.60, H*0.20)];
        [mark addCurveToPoint:CGPointMake(W*0.74, H*0.16)
               controlPoint1:CGPointMake(W*0.66, H*0.12)
               controlPoint2:CGPointMake(W*0.74, H*0.11)];
        [mark addCurveToPoint:CGPointMake(W*0.64, H*0.36)
               controlPoint1:CGPointMake(W*0.78, H*0.24)
               controlPoint2:CGPointMake(W*0.70, H*0.33)];
        [mark addCurveToPoint:CGPointMake(W*0.60, H*0.20)
               controlPoint1:CGPointMake(W*0.58, H*0.30)
               controlPoint2:CGPointMake(W*0.56, H*0.24)];
        [mark closePath]; [mark fill];
        [[UIColor colorWithRed:0.95 green:0.25 blue:0.30 alpha:0.75] setFill];
        UIBezierPath *markHi = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(W*0.64, H*0.16, W*0.08, H*0.06)];
        [markHi fill];

        // giọt đỏ
        void (^drop)(CGFloat, CGFloat, CGFloat) = ^(CGFloat x, CGFloat y, CGFloat r) {
            [[UIColor colorWithRed:0.62 green:0.05 blue:0.08 alpha:0.95] setFill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(x-r, y-r, r*2, r*2)] fill];
            [[UIColor colorWithRed:0.95 green:0.30 blue:0.35 alpha:0.8] setFill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(x-r*0.4, y-r*0.5, r*0.7, r*0.7)] fill];
        };
        drop(W*0.26, H*0.58, W*0.025);
        drop(W*0.33, H*0.85, W*0.035);
        drop(W*0.86, H*0.72, W*0.020);
        drop(W*0.82, H*0.96, W*0.040);
        drop(W*0.75, H*0.42, W*0.014);

        // viền tối nhẹ
        CGColorSpaceRelease(cs);
    }];
}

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
+ (instancetype)shared { static CMBot *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [CMBot new]; }); return s; }
- (void)start { if (self.running) return; self.running = YES; self.tickCount = 0; self.hasTarget = NO; [self scheduleNext:0.3]; }
- (void)stop { self.running = NO; [self.timer invalidate]; self.timer = nil; self.busy = NO; }
- (void)scheduleNext:(NSTimeInterval)d { if (!self.running) return; self.timer = [NSTimer scheduledTimerWithTimeInterval:d target:self selector:@selector(tick) userInfo:nil repeats:NO]; }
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
        __block UIImage *shot = nil; __block CGSize sz = CGSizeZero;
        dispatch_sync(dispatch_get_main_queue(), ^{
            UIWindow *w = nil;
            for (UIWindow *win in UIApplication.sharedApplication.windows)
                if (win.isKeyWindow && win.bounds.size.width > 100) { w = win; break; }
            if (!w) w = UIApplication.sharedApplication.windows.firstObject;
            if (!w) return;
            sz = w.bounds.size;
            UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:sz];
            shot = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) { [w drawViewHierarchyInRect:w.bounds afterScreenUpdates:NO]; }];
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
        VNRecognizeTextRequest *req = [VNRecognizeTextRequest new];
        req.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
        req.recognitionLanguages = @[@"en-US"];
        req.usesLanguageCorrection = NO;
        VNImageRequestHandler *h = [[VNImageRequestHandler alloc] initWithCGImage:shot.CGImage options:@{}];
        [h performRequests:@[req] error:nil];

        int bestPrio = 999; CGPoint best = CGPointZero;
        for (VNRecognizedTextObservation *o in req.results) {
            VNRecognizedText *top = [[o topCandidates:1] firstObject];
            if (!top) continue;
            NSString *folded = foldText(top.string);
            for (int i = 0; i < nTg; i++) {
                NSString *key = [NSString stringWithUTF8String:tg[i].k];
                BOOL match = [folded isEqualToString:key] || (key.length >= 4 && [folded containsString:key]);
                if (!match) continue;
                if (tg[i].prio < bestPrio) {
                    bestPrio = tg[i].prio;
                    CGRect bb = o.boundingBox;
                    best = CGPointMake((bb.origin.x + bb.size.width/2) * sz.width,
                                       (1.0 - bb.origin.y - bb.size.height/2) * sz.height);
                }
            }
        }
        if (bestPrio < 999) { self.lastTarget = best; self.hasTarget = YES; }
        self.busy = NO;
    });
}
@end

// ============================================================
// [8] WINDOW RIÊNG + UI MONOCHROME
// ============================================================
static UIColor *MBlack(void) { return [UIColor colorWithWhite:0.04 alpha:0.98]; }
static UIColor *MWhite(void) { return [UIColor colorWithWhite:0.96 alpha:1.0]; }
static UIColor *MGrey (void) { return [UIColor colorWithWhite:0.58 alpha:1.0]; }

@interface NDPassWindow : UIWindow @end
@implementation NDPassWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    if (v == self || v == self.rootViewController.view) return nil;
    return v;
}
@end

@interface NDUI : NSObject
@property (nonatomic, strong) UIWindow *win;
@property (nonatomic, strong) UIView *host;
@property (nonatomic, strong) UIButton *fab;
@property (nonatomic, strong) CALayer *dot;
@property (nonatomic, strong) UIView *intro;
@property (nonatomic, strong) UIView *dim;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UILabel *speedLbl;
@property (nonatomic, strong) UISlider *slider;
@property (nonatomic, assign) BOOL moved;
@property (nonatomic, assign) CGPoint dragStart;
@property (nonatomic, assign) BOOL introShown;
+ (instancetype)shared;
- (void)ensureWindow;
- (void)installFab;
- (void)showIntro;
- (void)showPanel;
- (void)closePanel;
- (void)refreshUI;
- (void)onFabTap;
- (void)onPan:(UIPanGestureRecognizer *)g;
@end

@implementation NDUI
+ (instancetype)shared { static NDUI *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [NDUI new]; }); return s; }

static UIWindowScene *ndActiveScene(void) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:[UIWindowScene class]]) continue;
        if (sc.activationState == UISceneActivationStateForegroundActive) return (UIWindowScene *)sc;
    }
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]]) return (UIWindowScene *)sc;
    }
    return nil;
}

- (void)ensureWindow {
    UIWindowScene *sc = ndActiveScene();
    if (!sc) return;
    if (self.win && self.win.windowScene == sc && !self.win.hidden) return;

    if (self.win) self.win.hidden = YES;
    NDPassWindow *w = [[NDPassWindow alloc] initWithWindowScene:sc];
    w.frame = sc.coordinateSpace.bounds;
    w.backgroundColor = UIColor.clearColor;
    w.windowLevel = UIWindowLevelAlert + 100;
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = UIColor.clearColor;
    w.rootViewController = vc;
    w.hidden = NO;
    self.win = w;
    self.host = vc.view;
    [self installFab];
    if (!self.introShown) { self.introShown = YES; [self showIntro]; }
}

- (void)installFab {
    if (self.fab || !self.host) return;
    CGFloat sz = 58;
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.bounds = CGRectMake(0, 0, sz, sz);
    [b setImage:NDAvatarImage(sz) forState:UIControlStateNormal];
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
    [b addTarget:self action:@selector(onFabTap) forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan:)];
    [b addGestureRecognizer:pan];

    CALayer *d = [CALayer layer];
    d.frame = CGRectMake(sz - 14, 2, 12, 12);
    d.backgroundColor = MWhite().CGColor;
    d.cornerRadius = 6;
    d.borderWidth = 2;
    d.borderColor = MBlack().CGColor;
    d.hidden = !gAutoPlay;
    [b.layer addSublayer:d];
    self.dot = d;

    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    CGPoint c;
    if ([ud objectForKey:@"cmspeed.fabx"]) {
        c = CGPointMake([ud floatForKey:@"cmspeed.fabx"], [ud floatForKey:@"cmspeed.faby"]);
        c.x = MAX(sz/2+6, MIN(self.host.bounds.size.width - sz/2 - 6, c.x));
        c.y = MAX(sz/2+self.win.safeAreaInsets.top+6, MIN(self.host.bounds.size.height - sz/2 - self.win.safeAreaInsets.bottom - 6, c.y));
    } else {
        c = CGPointMake(self.host.bounds.size.width - 42, self.host.bounds.size.height * 0.55);
    }
    b.center = c;
    [self.host addSubview:b];
    self.fab = b;
    b.alpha = 0;
    [UIView animateWithDuration:0.3 animations:^{ b.alpha = 1; }];
}

- (void)onFabTap {
    if (self.moved) { self.moved = NO; return; }
    [self showPanel];
}
- (void)onPan:(UIPanGestureRecognizer *)g {
    UIView *sup = self.host; if (!sup) return;
    CGPoint t = [g translationInView:sup];
    if (g.state == UIGestureRecognizerStateBegan) { self.dragStart = self.fab.center; self.moved = NO; }
    else if (g.state == UIGestureRecognizerStateChanged) {
        if (fabs(t.x) > 3 || fabs(t.y) > 3) self.moved = YES;
        CGPoint c = CGPointMake(self.dragStart.x + t.x, self.dragStart.y + t.y);
        CGFloat hw = self.fab.bounds.size.width / 2;
        c.x = MAX(hw + 6, MIN(sup.bounds.size.width - hw - 6, c.x));
        c.y = MAX(hw + self.win.safeAreaInsets.top + 6, MIN(sup.bounds.size.height - hw - self.win.safeAreaInsets.bottom - 6, c.y));
        self.fab.center = c;
    } else if (g.state == UIGestureRecognizerStateEnded) {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        [ud setFloat:self.fab.center.x forKey:@"cmspeed.fabx"];
        [ud setFloat:self.fab.center.y forKey:@"cmspeed.faby"];
        [ud synchronize];
    }
}

- (void)showIntro {
    if (!self.host || self.intro) return;
    CGFloat w = MIN(self.host.bounds.size.width - 40, 320);
    CGFloat h = 92;
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake((self.host.bounds.size.width - w)/2,
                                                           self.win.safeAreaInsets.top + 18, w, h)];
    card.backgroundColor = MBlack();
    card.layer.borderWidth = 2;
    card.layer.borderColor = MWhite().CGColor;
    card.layer.cornerRadius = 12;
    card.layer.shadowColor = UIColor.blackColor.CGColor;
    card.layer.shadowOpacity = 0.8;
    card.layer.shadowRadius = 10;
    card.layer.shadowOffset = CGSizeMake(0, 4);

    UIImageView *av = [[UIImageView alloc] initWithImage:NDAvatarImage(58)];
    av.frame = CGRectMake(14, 17, 58, 58);
    av.layer.cornerRadius = 10;
    av.clipsToBounds = YES;
    av.layer.borderWidth = 1.5;
    av.layer.borderColor = MWhite().CGColor;
    [card addSubview:av];

    UILabel *t1 = [[UILabel alloc] initWithFrame:CGRectMake(84, 14, w - 96, 22)];
    t1.text = @"TOOL ĐÃ KÍCH HOẠT";
    t1.font = [UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightHeavy];
    t1.textColor = MWhite();
    [card addSubview:t1];

    UILabel *t2 = [[UILabel alloc] initWithFrame:CGRectMake(84, 38, w - 96, 18)];
    t2.text = @"Speed 1x–1000x + Auto AFK";
    t2.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
    t2.textColor = MGrey();
    [card addSubview:t2];

    UILabel *t3 = [[UILabel alloc] initWithFrame:CGRectMake(84, 58, w - 96, 18)];
    t3.text = @"Chạm avatar để mở menu";
    t3.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightBold];
    t3.textColor = MWhite();
    [card addSubview:t3];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissIntro)];
    [card addGestureRecognizer:tap];

    card.alpha = 0;
    [self.host addSubview:card];
    self.intro = card;
    [UIView animateWithDuration:0.25 animations:^{ card.alpha = 1; } completion:^(BOOL f) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3200 * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{ [self dismissIntro]; });
    }];
}
- (void)dismissIntro {
    if (!self.intro) return;
    UIView *c = self.intro; self.intro = nil;
    [UIView animateWithDuration:0.25 animations:^{ c.alpha = 0; } completion:^(BOOL f) { [c removeFromSuperview]; }];
}

- (UIButton *)monoBtn:(NSString *)title tag:(NSInteger)tag {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = tag;
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightBold];
    b.layer.borderWidth = 1.5;
    b.layer.borderColor = MWhite().CGColor;
    b.layer.cornerRadius = 6;
    [b addTarget:self action:@selector(onBtn:) forControlEvents:UIControlEventTouchUpInside];
    return b;
}
- (void)styleBtn:(UIButton *)b selected:(BOOL)sel {
    b.backgroundColor = sel ? MWhite() : MBlack();
    [b setTitleColor:sel ? MBlack() : MWhite() forState:UIControlStateNormal];
}

- (void)showPanel {
    if (panelOpenFlag || !self.host) return;
    panelOpenFlag = YES;
    [self dismissIntro];

    UIView *dim = [[UIView alloc] initWithFrame:self.host.bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
    dim.alpha = 0;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onDimTap:)];
    [dim addGestureRecognizer:tap];
    self.dim = dim;

    CGFloat pw = MIN(self.host.bounds.size.width - 36, 326);
    CGFloat ph = 452;
    UIView *p = [[UIView alloc] initWithFrame:CGRectMake((self.host.bounds.size.width - pw)/2,
                                                         (self.host.bounds.size.height - ph)/2, pw, ph)];
    p.backgroundColor = MBlack();
    p.layer.borderWidth = 2;
    p.layer.borderColor = MWhite().CGColor;
    p.layer.cornerRadius = 14;
    p.layer.shadowColor = UIColor.blackColor.CGColor;
    p.layer.shadowOpacity = 0.9;
    p.layer.shadowRadius = 16;
    p.layer.shadowOffset = CGSizeMake(0, 6);
    self.panel = p;
    [dim addSubview:p];

    CGFloat iw = pw;

    // Header
    UIImageView *av = [[UIImageView alloc] initWithImage:NDAvatarImage(48)];
    av.frame = CGRectMake(14, 14, 48, 48);
    av.layer.cornerRadius = 8; av.clipsToBounds = YES;
    av.layer.borderWidth = 1.5; av.layer.borderColor = MWhite().CGColor;
    [p addSubview:av];

    UILabel *h1 = [[UILabel alloc] initWithFrame:CGRectMake(72, 14, iw - 84, 24)];
    h1.text = @"MONOCHROME TOOL";
    h1.font = [UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightHeavy];
    h1.textColor = MWhite();
    [p addSubview:h1];
    UILabel *h2 = [[UILabel alloc] initWithFrame:CGRectMake(72, 38, iw - 84, 18)];
    h2.text = @"COIN MASTER SPEED • AFK";
    h2.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightMedium];
    h2.textColor = MGrey();
    [p addSubview:h2];

    UIView *line = [[UIView alloc] initWithFrame:CGRectMake(14, 70, iw - 28, 1)];
    line.backgroundColor = [UIColor colorWithWhite:1 alpha:0.25];
    [p addSubview:line];

    // Speed label
    UILabel *sl = [[UILabel alloc] initWithFrame:CGRectMake(14, 78, iw - 28, 28)];
    sl.textAlignment = NSTextAlignmentCenter;
    sl.font = [UIFont monospacedSystemFontOfSize:20 weight:UIFontWeightHeavy];
    sl.textColor = MWhite();
    self.speedLbl = sl;
    [p addSubview:sl];

    // Presets
    static const int pre[] = {1, 3, 10, 100, 1000};
    CGFloat pad = 14, gap = 5;
    CGFloat bw = (iw - pad*2 - gap*4) / 5.0;
    for (int i = 0; i < 5; i++) {
        UIButton *b = [self monoBtn:[NSString stringWithFormat:@"%dx", pre[i]] tag:100 + i];
        b.frame = CGRectMake(pad + i*(bw+gap), 110, bw, 32);
        [p addSubview:b];
    }

    // Slider
    UISlider *s = [[UISlider alloc] initWithFrame:CGRectMake(14, 150, iw - 28, 30)];
    s.minimumValue = 0; s.maximumValue = 3;
    s.value = log10f(MAX(1.0f, gSpeed));
    s.minimumTrackTintColor = MWhite();
    s.maximumTrackTintColor = [UIColor colorWithWhite:0.3 alpha:1];
    s.thumbTintColor = MWhite();
    [s addTarget:self action:@selector(onSlider:) forControlEvents:UIControlEventValueChanged];
    self.slider = s;
    [p addSubview:s];

    UILabel *mn = [[UILabel alloc] initWithFrame:CGRectMake(14, 180, 40, 14)];
    mn.text = @"1x"; mn.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightBold]; mn.textColor = MGrey();
    [p addSubview:mn];
    UILabel *mx = [[UILabel alloc] initWithFrame:CGRectMake(iw - 58, 180, 44, 14)];
    mx.text = @"1000x"; mx.textAlignment = NSTextAlignmentRight;
    mx.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightBold]; mx.textColor = MGrey();
    [p addSubview:mx];

    UIView *line2 = [[UIView alloc] initWithFrame:CGRectMake(14, 202, iw - 28, 1)];
    line2.backgroundColor = [UIColor colorWithWhite:1 alpha:0.25];
    [p addSubview:line2];

    // Toggles
    UILabel *tl1 = [[UILabel alloc] initWithFrame:CGRectMake(14, 212, iw - 110, 30)];
    tl1.text = @"TIME WARP (UNITY)";
    tl1.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightBold];
    tl1.textColor = MWhite();
    [p addSubview:tl1];
    UIButton *tb1 = [self monoBtn:@"ON" tag:201];
    tb1.frame = CGRectMake(iw - 84, 214, 70, 26);
    [p addSubview:tb1];

    UILabel *tl2 = [[UILabel alloc] initWithFrame:CGRectMake(14, 250, iw - 110, 30)];
    tl2.text = @"AUTO PLAY (OCR)";
    tl2.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightBold];
    tl2.textColor = MWhite();
    [p addSubview:tl2];
    UIButton *tb2 = [self monoBtn:@"ON" tag:202];
    tb2.frame = CGRectMake(iw - 84, 252, 70, 26);
    [p addSubview:tb2];

    UILabel *info = [[UILabel alloc] initWithFrame:CGRectMake(14, 290, iw - 28, 72)];
    info.numberOfLines = 4;
    info.text = @"• Speed áp dụng animation/UI.\n• Time Warp >100x dễ timeout mạng.\n• Auto Play dùng Vision OCR + HID tap.\n• Kết quả spin vẫn do server quyết định.";
    info.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightMedium];
    info.textColor = MGrey();
    [p addSubview:info];

    UIButton *close = [self monoBtn:@"ĐÓNG" tag:299];
    close.frame = CGRectMake(14, ph - 50, iw - 28, 36);
    close.backgroundColor = MBlack();
    [p addSubview:close];

    [self.host addSubview:dim];
    [self refreshUI];
    [UIView animateWithDuration:0.2 animations:^{ dim.alpha = 1; }];
}

- (void)closePanel {
    if (!self.dim) { panelOpenFlag = NO; return; }
    UIView *d = self.dim; self.dim = nil; self.panel = nil; self.speedLbl = nil; self.slider = nil;
    panelOpenFlag = NO;
    [UIView animateWithDuration:0.18 animations:^{ d.alpha = 0; } completion:^(BOOL f) { [d removeFromSuperview]; }];
}

- (void)refreshUI {
    if (self.speedLbl) self.speedLbl.text = [NSString stringWithFormat:@"SPEED  %.0fx", gSpeed];
    if (self.dot) self.dot.hidden = !gAutoPlay;
    if (!self.panel) return;
    static const int pre[] = {1, 3, 10, 100, 1000};
    for (int i = 0; i < 5; i++) {
        UIButton *b = [self.panel viewWithTag:100 + i];
        [self styleBtn:b selected:(fabsf(gSpeed - pre[i]) < 0.5f)];
    }
    UIButton *t1 = [self.panel viewWithTag:201];
    [self styleBtn:t1 selected:gTimeWarp];
    [t1 setTitle:(gTimeWarp ? @"ON" : @"OFF") forState:UIControlStateNormal];
    UIButton *t2 = [self.panel viewWithTag:202];
    [self styleBtn:t2 selected:gAutoPlay];
    [t2 setTitle:(gAutoPlay ? @"ON" : @"OFF") forState:UIControlStateNormal];
    if (self.slider) self.slider.value = log10f(MAX(1.0f, gSpeed));
}

- (void)onSlider:(UISlider *)s {
    float v = powf(10, s.value);
    gSpeed = roundf(v);
    if (gSpeed < 1) gSpeed = 1;
    if (gSpeed > 1000) gSpeed = 1000;
    savePrefs();
    [self refreshUI];
}
- (void)onBtn:(UIButton *)b {
    NSInteger tag = b.tag;
    if (tag >= 100 && tag < 105) {
        static const int pre[] = {1, 3, 10, 100, 1000};
        gSpeed = (float)pre[tag - 100];
        savePrefs();
    } else if (tag == 201) {
        gTimeWarp = !gTimeWarp;
        savePrefs();
    } else if (tag == 202) {
        gAutoPlay = !gAutoPlay;
        if (gAutoPlay) [[CMBot shared] start]; else [[CMBot shared] stop];
    } else if (tag == 299) {
        [self closePanel];
        return;
    }
    AudioServicesPlaySystemSound(1104);
    [self refreshUI];
}
- (void)onDimTap:(UITapGestureRecognizer *)g {
    if (self.panel) {
        CGPoint pt = [g locationInView:self.panel];
        if ([self.panel pointInside:pt withEvent:nil]) return;
    }
    [self closePanel];
}
@end

// ============================================================
// [9] BOOTSTRAP
// ============================================================
static void watchUI(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        [[NDUI shared] ensureWindow];
        watchUI();
    });
}

__attribute__((constructor))
static void init_speed_hack(void) {
    loadPrefs();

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

    rebind_all("mach_absolute_time", (void *)h_mat, (void **)&o_mat);
    rebind_all("CACurrentMediaTime", (void *)h_cmt, (void **)&o_cmt);
    if (!o_mat) o_mat = dlsym(RTLD_DEFAULT, "mach_absolute_time");

    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil queue:NSOperationQueue.mainQueue
                                                  usingBlock:^(NSNotification *n) {
        gWarpReset = YES;
        [[NDUI shared] ensureWindow];
    }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillResignActiveNotification
                                                      object:nil queue:NSOperationQueue.mainQueue
                                                  usingBlock:^(NSNotification *n) {
        gWarpReset = YES;
    }];

    watchUI();
}