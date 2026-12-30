// CoinZypain - Speed
// Build: clang -dynamiclib -fobjc-arc -arch arm64 -isysroot $(xcrun --sdk iphoneos --show-sdk-path)
//        -miphoneos-version-min=14.0 -framework Foundation -framework UIKit
//        -framework QuartzCore -framework CoreGraphics CoinZypain.m -o CoinZypain.dylib

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <math.h>

static NSString *const kSpeed = @"cmspeed.speed";
static NSString *const kFabX  = @"cmspeed.fabx";
static NSString *const kFabY  = @"cmspeed.faby";

static float gSpeed = 3.0f;
static void (*gOrigAdd)(id, SEL, CAAnimation *, NSString *);

static float clampSpeed(float v) { return isfinite(v) ? fminf(fmaxf(v, 1), 1000) : 1; }

// Chi hook 1 diem: animation UIView cung di qua day, nen khong bi nhan toc do 2 lan
static void hookAdd(CALayer *self, SEL _cmd, CAAnimation *anim, NSString *key) {
    BOOL endless = anim.repeatCount > 1000 || anim.repeatDuration > 1000;
    if (anim && gSpeed > 1 && !endless) {
        CAAnimation *copy = [anim copy];   // khong sua object goc (tranh cong don)
        copy.speed *= gSpeed;
        anim = copy;
    }
    gOrigAdd(self, _cmd, anim, key);
}

static void installHook(void) {
    Method m = class_getInstanceMethod(CALayer.class, @selector(addAnimation:forKey:));
    if (m) gOrigAdd = (void *)method_setImplementation(m, (IMP)hookAdd);
}

static UIWindow *keyWindow(void) {
    UIWindow *fallback = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            if (w.hidden) continue;
            if (w.isKeyWindow) return w;
            if (!fallback) fallback = w;
        }
    }
    return fallback;
}

static NSString *const kArt =
    @"/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAYEBQYFBAYGBQYHBwYIChAKCgkJChQODwwQFxQYGBcUFhYaHSUfGhsjHBYWICwgIyYn"
    "KSopGR8tMC0oMCUoKSj/2wBDAQcHBwoIChMKChMoGhYaKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgo"
    "KCgoKCgoKCj/wAARCAIZAjMDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUF"
    "BAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVW"
    "V1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi"
    "4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAEC"
    "AxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVm"
    "Z2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq"
    "8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD2nwSw/sy3UcnbXM/ET4pQaUsmm+HZI5tRU7ZbkgMkB9uzN+g756V5rr/xBu/7KOk6JI9v"
    "Bt2zXaEh5P8AZQ/wr1BPU9sCvPg5KAL09PSvVqUeebcjODsrF6e+lvLiSaaR5ZZHLPI5yWJOSTVm2hMhwBmqlhavI4AU16D4c8OP"
    "MgZ4wQfWvcwGIVFamVSHMcQ1qyyFGHvVhItoFd94z8N/ZbWC8hQKq4jlx+hriZcDNfQ0MWq8bxOGpS5HqQ4AFQTSYGKWWTHSqrtm"
    "uuEbkEbnJqM049aSt1oA3rS4zTgKkVaHKwyKOFS4Z1DYOcGtSPZIp2gA+gqpigFlOVOKxnHn3IYXMS8H0qsQB0q4zCVenzj9aqSV"
    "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";

static UIImage *art(void) {
    static UIImage *img;
    if (!img) img = [UIImage imageWithData:[[NSData alloc] initWithBase64EncodedString:kArt options:0]];
    return img;
}

@interface CMMenu : NSObject
@property (nonatomic, strong) UIButton *fab;
@property (nonatomic, strong) UIControl *dim;
@property (nonatomic, strong) UILabel *value;
@property (nonatomic, strong) UISlider *slider;
@property (nonatomic, strong) UISegmentedControl *presets;
@end

@implementation CMMenu

+ (instancetype)shared {
    static CMMenu *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [CMMenu new]; });
    return s;
}

- (void)attach {
    UIWindow *w = keyWindow();
    if (!w) return;
    if (!self.fab) [self buildFab:w];
    if (self.fab.superview != w) [w addSubview:self.fab];
    [w bringSubviewToFront:self.fab];
    [self clampFab];
}

- (void)buildFab:(UIWindow *)w {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.bounds = CGRectMake(0, 0, 56, 56);
    [b setImage:art() forState:UIControlStateNormal];
    b.imageView.contentMode = UIViewContentModeScaleAspectFill;
    b.layer.cornerRadius = 28;
    b.layer.borderWidth = 2;
    b.layer.borderColor = UIColor.whiteColor.CGColor;
    b.clipsToBounds = YES;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    b.center = [d objectForKey:kFabX]
        ? CGPointMake([d floatForKey:kFabX], [d floatForKey:kFabY])
        : CGPointMake(w.bounds.size.width - 40, w.bounds.size.height * 0.55);
    [b addTarget:self action:@selector(open) forControlEvents:UIControlEventTouchUpInside];
    [b addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
    self.fab = b;
}

- (void)clampFab {
    UIView *v = self.fab.superview;
    if (!v) return;
    CGRect r = UIEdgeInsetsInsetRect(v.bounds, v.safeAreaInsets);
    r = CGRectInset(r, 30, 30);
    CGPoint c = self.fab.center;
    c.x = MIN(MAX(c.x, CGRectGetMinX(r)), CGRectGetMaxX(r));
    c.y = MIN(MAX(c.y, CGRectGetMinY(r)), CGRectGetMaxY(r));
    self.fab.center = c;
}

- (void)drag:(UIPanGestureRecognizer *)g {
    CGPoint t = [g translationInView:self.fab.superview];
    self.fab.center = CGPointMake(self.fab.center.x + t.x, self.fab.center.y + t.y);
    [g setTranslation:CGPointZero inView:self.fab.superview];
    [self clampFab];
    if (g.state == UIGestureRecognizerStateEnded) {
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        [d setFloat:self.fab.center.x forKey:kFabX];
        [d setFloat:self.fab.center.y forKey:kFabY];
    }
}

- (void)open {
    UIWindow *w = keyWindow();
    if (!w || self.dim) return;

    UIControl *dim = [[UIControl alloc] initWithFrame:w.bounds];
    dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.5];
    [dim addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];

    CGFloat pw = MIN(w.bounds.size.width - 40, 320);
    CGFloat ph = 380;
    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, pw, ph)];
    panel.center = CGPointMake(CGRectGetMidX(w.bounds), CGRectGetMidY(w.bounds));
    panel.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin |
                             UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    panel.layer.cornerRadius = 20;
    panel.layer.borderWidth = 1.5;
    panel.layer.borderColor = [UIColor colorWithRed:0.55 green:0.35 blue:1 alpha:1].CGColor;
    panel.clipsToBounds = YES;

    UIImageView *bg = [[UIImageView alloc] initWithFrame:panel.bounds];
    bg.image = art();
    bg.contentMode = UIViewContentModeScaleAspectFill;
    [panel addSubview:bg];

    CAGradientLayer *shade = [CAGradientLayer layer];
    shade.frame = panel.bounds;
    shade.colors = @[(id)UIColor.clearColor.CGColor, (id)[UIColor colorWithWhite:0 alpha:0.92].CGColor];
    shade.locations = @[@0.35, @0.68];
    [panel.layer addSublayer:shade];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(16, 12, pw - 32, 22)];
    title.text = @"CoinZypain";
    title.textColor = UIColor.whiteColor;
    title.font = [UIFont systemFontOfSize:18 weight:UIFontWeightHeavy];

    UILabel *name = [[UILabel alloc] initWithFrame:CGRectMake(16, 190, 80, 40)];
    name.text = @"Speed";
    name.textColor = UIColor.whiteColor;
    name.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];

    UILabel *value = [[UILabel alloc] initWithFrame:CGRectMake(pw - 156, 190, 140, 40)];
    value.textAlignment = NSTextAlignmentRight;
    value.textColor = UIColor.whiteColor;
    value.font = [UIFont monospacedDigitSystemFontOfSize:36 weight:UIFontWeightHeavy];

    UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:@[@"x1", @"x3", @"x10", @"x100"]];
    seg.frame = CGRectMake(16, 238, pw - 32, 32);
    seg.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [seg addTarget:self action:@selector(preset:) forControlEvents:UIControlEventValueChanged];

    UISlider *s = [[UISlider alloc] initWithFrame:CGRectMake(16, 282, pw - 32, 30)];
    s.maximumValue = 3;   // thang log: 10^0 .. 10^3
    s.minimumTrackTintColor = UIColor.whiteColor;
    [s addTarget:self action:@selector(slide:) forControlEvents:UIControlEventValueChanged];
    [s addTarget:self action:@selector(save) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];

    UIButton *done = [UIButton buttonWithType:UIButtonTypeSystem];
    done.frame = CGRectMake(16, 326, pw - 32, 36);
    [done setTitle:@"Đóng" forState:UIControlStateNormal];
    done.tintColor = UIColor.whiteColor;
    [done addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];

    for (UIView *v in @[title, name, value, seg, s, done]) [panel addSubview:v];
    self.dim = dim; self.value = value; self.presets = seg; self.slider = s;
    s.value = log10f(gSpeed);
    [self refresh];

    [dim addSubview:panel];
    [w addSubview:dim];
    dim.alpha = 0;
    [UIView animateWithDuration:0.2 animations:^{ dim.alpha = 1; }];
    [self notice:w];
}

// Hop thong bao truot tu tren xuong, tu an sau 2 giay
- (void)notice:(UIWindow *)w {
    CGFloat bw = MIN(w.bounds.size.width - 32, 320);
    CGFloat top = w.safeAreaInsets.top + 8;
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake((w.bounds.size.width - bw) / 2, -80, bw, 64)];
    box.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.96];
    box.layer.cornerRadius = 16;
    box.userInteractionEnabled = NO;

    UIImageView *icon = [[UIImageView alloc] initWithFrame:CGRectMake(10, 10, 44, 44)];
    icon.image = art();
    icon.contentMode = UIViewContentModeScaleAspectFill;
    icon.layer.cornerRadius = 10;
    icon.clipsToBounds = YES;

    UILabel *text = [[UILabel alloc] initWithFrame:CGRectMake(66, 10, bw - 76, 44)];
    text.numberOfLines = 2;
    text.textColor = UIColor.whiteColor;
    text.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    text.text = [NSString stringWithFormat:@"CoinZypain\nSpeed x%.0f", gSpeed];

    [box addSubview:icon];
    [box addSubview:text];
    [w addSubview:box];
    [UIView animateWithDuration:0.25 animations:^{
        box.frame = CGRectOffset(box.frame, 0, top + 80);
    } completion:^(BOOL done) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [box removeFromSuperview];
        });
    }];
}

- (void)close {
    [self.dim removeFromSuperview];
    self.dim = nil;
}

- (void)preset:(UISegmentedControl *)seg {
    static const float p[] = {1, 3, 10, 100};
    if (seg.selectedSegmentIndex < 0) return;
    gSpeed = p[seg.selectedSegmentIndex];
    self.slider.value = log10f(gSpeed);
    [self refresh];
    [self save];
}

- (void)slide:(UISlider *)s {
    gSpeed = clampSpeed(roundf(powf(10, s.value)));
    [self refresh];
}

- (void)refresh {
    self.value.text = [NSString stringWithFormat:@"x%.0f", gSpeed];
    NSInteger i = gSpeed == 1 ? 0 : gSpeed == 3 ? 1 : gSpeed == 10 ? 2 : gSpeed == 100 ? 3 : UISegmentedControlNoSegment;
    self.presets.selectedSegmentIndex = i;
}

- (void)save { [NSUserDefaults.standardUserDefaults setFloat:gSpeed forKey:kSpeed]; }

@end

__attribute__((constructor))
static void cmInit(void) {
    @autoreleasepool {
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        if ([d objectForKey:kSpeed]) gSpeed = clampSpeed([d floatForKey:kSpeed]);
        installHook();
        // Theo su kien thay vi polling moi 300ms
        for (NSString *n in @[UIApplicationDidBecomeActiveNotification, UIWindowDidBecomeKeyNotification]) {
            [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                        [CMMenu.shared attach];
                    });
                }];
        }
    }
}