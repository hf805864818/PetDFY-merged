
//
//  PetDFYExt — C3 扩展层（原版二进制不动）
//  1) 15 套服装白名单绕过（只覆盖 getter，不调用不存在的 setOutfit:）
//  2) 撞边 / 落地轻震
//  3) 松手落点即新地面
//
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

#define C2_DOMAIN "com.susudear.petdfyprefs"

@interface PDFrameOverlay : UIView
@property (nonatomic, copy) NSDictionary *clips;
@property (nonatomic, copy) NSString *root;
@property (nonatomic, copy) NSString *action;
@property (nonatomic, assign) NSInteger index;
@property (nonatomic, assign) NSTimeInterval acc;
@property (nonatomic, assign) NSTimeInterval frameMs;
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, strong) CALayer *layerA;
@property (nonatomic, strong) CALayer *layerB;
@property (nonatomic, assign) NSInteger front;
@property (nonatomic, assign) double lastPx;
@property (nonatomic, assign) NSTimeInterval lastMoveAt;
@property (nonatomic, assign) BOOL moving;
- (void)updatePosition;
- (void)applyFrame;
- (CALayer *)frontLayer;
- (CALayer *)backLayer;
- (void)start;
- (void)stop;
- (void)setAction:(NSString *)action;
@end

static PDFrameOverlay *gOverlay = nil;
static id gMotion = nil;
static CGSize gStageSize = {640.0, 1388.0};
static NSString *gBundleRoot = nil;
static void PDApplyCharacter(UIView *petView, BOOL force);
static UIView *PDFindPetView(void);
static id PDCurrentMotion(void);

@protocol C2MotionBounds <NSObject>
- (double)minX;
- (double)maxX;
- (double)minY;
@end

static void C2Log(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *out = [NSString stringWithFormat:@"[%@] %@\n", [NSDate date], line];
    NSData *data = [out dataUsingEncoding:NSUTF8StringEncoding];
    NSArray *paths = @[@"/var/mobile/Media/petdfy-ext.log",
                       @"/var/mobile/Library/Preferences/petdfy-ext.log",
                       @"/tmp/petdfy-ext.log"];
    for (NSString *path in paths) {
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:path]) [fm createFileAtPath:path contents:nil attributes:nil];
        NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!h) continue;
        @try {
            [h seekToEndOfFile];
            [h writeData:data];
            [h synchronizeFile];
            [h closeFile];
        } @catch (NSException *e) { }
    }
}

static void C2Haptic(UIImpactFeedbackStyle style) {
    static NSTimeInterval last = 0;
    NSTimeInterval now = CACurrentMediaTime();
    if (now - last < 0.12) return;
    last = now;
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            static UIImpactFeedbackGenerator *gen = nil;
            if (!gen) gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:style];
            [gen impactOccurred];
            [gen prepare];
        } @catch (NSException *e) { }
    });
}

static NSString *C2RawOutfit(void) {
    CFPreferencesAppSynchronize(CFSTR(C2_DOMAIN));
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("Outfit"), CFSTR(C2_DOMAIN));
    NSString *s = nil;
    if (v && CFGetTypeID(v) == CFStringGetTypeID()) {
        s = [(__bridge NSString *)v copy];
    }
    if (v) CFRelease(v);
    return s;
}

static void C2KeepOutfit(NSString *tag) {
    NSString *raw = C2RawOutfit();
    if (!raw.length) return;
    CFPreferencesSetAppValue(CFSTR("Outfit"), (__bridge CFStringRef)raw, CFSTR(C2_DOMAIN));
    CFPreferencesAppSynchronize(CFSTR(C2_DOMAIN));
    C2Log(@"%@ -> keep outfit=%@", tag, raw);
}

#pragma mark - WNMotion ivar

static Ivar C3Ivar(id obj, const char *name) {
    return class_getInstanceVariable(object_getClass(obj), name);
}

static double C3ReadD(id obj, const char *name) {
    Ivar iv = C3Ivar(obj, name);
    if (!iv) return NAN;
    return *(double *)((char *)(__bridge void *)obj + ivar_getOffset(iv));
}

static void C3WriteD(id obj, const char *name, double v) {
    Ivar iv = C3Ivar(obj, name);
    if (!iv) return;
    *(double *)((char *)(__bridge void *)obj + ivar_getOffset(iv)) = v;
}

static BOOL C3ReadB(id obj, const char *name) {
    Ivar iv = C3Ivar(obj, name);
    if (!iv) return NO;
    return *(BOOL *)((char *)(__bridge void *)obj + ivar_getOffset(iv));
}

static double gC3MaxGround = 0;
static BOOL gC3GroundInit = NO;

static double C3ClampGround(id motion, double y) {
    double height = C3ReadD(motion, "height");
    double minY = 0;
    if ([motion respondsToSelector:@selector(minY)]) {
        minY = [(id<C2MotionBounds>)motion minY];
    }
    if (!isfinite(y)) return NAN;
    if (!gC3GroundInit && height > 0) {
        double f = C3ReadD(motion, "floorY");
        if (f > 0 && f >= height * 0.5) { gC3MaxGround = f; gC3GroundInit = YES; }
    }
    double maxY = gC3MaxGround > 0 ? gC3MaxGround : (height > 0 ? height - 8 : 0);
    if (isfinite(minY) && y < minY) y = minY;
    if (maxY > 0 && y > maxY) y = maxY;
    return y;
}

static void C3SetFloorOnly(id motion, double y) {
    y = C3ClampGround(motion, y);
    if (!isfinite(y)) return;
    C3WriteD(motion, "floorY", y);
}

static BOOL C3SetGround(id motion, double y) {
    Ivar pIvar = C3Ivar(motion, "p");
    Ivar floorIvar = C3Ivar(motion, "floorY");
    if (!pIvar || !floorIvar) return NO;

    double floorY = C3ReadD(motion, "floorY");
    double height = C3ReadD(motion, "height");
    double minY = 0;
    if ([motion respondsToSelector:@selector(minY)]) {
        minY = [(id<C2MotionBounds>)motion minY];
    }
    if (!isfinite(y)) return NO;

    // 第一次拖拽时记住原始地面（1332），之后作为上界，避免只能一级级往上。
    if (!gC3GroundInit && floorY > 0 && height > 0 && floorY >= height * 0.5) {
        gC3GroundInit = YES;
        gC3MaxGround = floorY;
    }
    double maxY = gC3MaxGround > 0 ? gC3MaxGround : (height > 0 ? height - 8 : floorY);

    if (isfinite(minY) && y < minY) y = minY;
    if (maxY > 0 && y > maxY) y = maxY;

    double *p = (double *)((char *)(__bridge void *)motion + ivar_getOffset(pIvar));
    p[1] = y;   // fy
    p[2] = y;   // gy
    p[3] = 0.0; // gvy
    p[4] = 0.0; // vx
    p[5] = 0.0; // vy
    C3WriteD(motion, "floorY", y);
    return YES;
}

%hook PDPreferences

- (id)outfit {
    NSString *raw = C2RawOutfit();
    if (raw.length) {
        C2Log(@"outfit getter -> %@ (raw override)", raw);
        return raw;
    }
    return %orig;
}

- (void)reload {
    NSString *raw = C2RawOutfit();
    %orig;
    if (raw.length) C2KeepOutfit(@"reload");
}

- (void)reloadPreferences {
    NSString *raw = C2RawOutfit();
    %orig;
    if (raw.length) C2KeepOutfit(@"reloadPreferences");
}

%end

%hook WNMotion

- (BOOL)pointerDown:(CGPoint)pt milliseconds:(double)ms hitConfirmed:(BOOL)confirmed {
    BOOL r = %orig;
    if (r) {
        gMotion = self;
        if (!gC3GroundInit) {
            double f = C3ReadD(self, "floorY");
            double h = C3ReadD(self, "height");
            if (f > 0 && h > 0 && f >= h * 0.5) { gC3MaxGround = f; gC3GroundInit = YES; }
        }
        double ground = gC3MaxGround > 0 ? gC3MaxGround : C3ReadD(self, "floorY");
        if (ground > 0) C3WriteD(self, "floorY", ground);
        C2Log(@"grab pt=(%.1f,%.1f) floorY->%.1f", pt.x, pt.y, ground);
    }
    return r;
}

- (void)pointerMove:(CGPoint)pt milliseconds:(double)ms {
    static double lastX = NAN;
    %orig;
    double minX = [(id<C2MotionBounds>)self minX];
    double maxX = [(id<C2MotionBounds>)self maxX];
    BOOL hit = NO;
    if (!isnan(lastX)) {
        if (pt.x <= minX && lastX > minX) hit = YES;
        if (pt.x >= maxX && lastX < maxX) hit = YES;
    }
    lastX = pt.x;
    if (hit) {
        C2Haptic(UIImpactFeedbackStyleLight);
        C2Log(@"haptic edge x=%.1f range=[%.1f,%.1f]", pt.x, minX, maxX);
    }
}

- (void)land {
    gMotion = self;
    %orig;
    C2Haptic(UIImpactFeedbackStyleLight);
    C2Log(@"haptic land");
}

- (void)pointerUp:(CGPoint)pt milliseconds:(double)ms {
    gMotion = self;
    %orig;
    BOOL freeGround = C3ReadB(self, "freeGround");
    double floorBefore = C3ReadD(self, "floorY");
    Ivar pIvar = C3Ivar(self, "p");
    double vx = 0, vy = 0;
    if (pIvar) {
        double *p = (double *)((char *)(__bridge void *)self + ivar_getOffset(pIvar));
        vx = p[4]; vy = p[5];
    }
    double speed = hypot(vx, vy);
    if (!freeGround) {
        if (speed < 400.0) {
            // 轻放：贴住落点，清零速度
            BOOL ok = C3SetGround(self, pt.y);
            C2Log(@"drop(settle) pt=(%.1f,%.1f) v=%.0f floorY %.1f->%.1f max=%.1f ok=%d",
                  pt.x, pt.y, speed, floorBefore, C3ReadD(self, "floorY"), gC3MaxGround, ok);
        } else {
            // 甩出：只把地面挪到落点，保留原版抛掷/碰撞/落地
            C3SetFloorOnly(self, pt.y);
            C2Log(@"drop(throw) pt=(%.1f,%.1f) v=%.0f floorY %.1f->%.1f max=%.1f",
                  pt.x, pt.y, speed, floorBefore, C3ReadD(self, "floorY"), gC3MaxGround);
        }
    } else {
        C2Log(@"drop pt=(%.1f,%.1f) freeGround=1 floorY=%.1f",
              pt.x, pt.y, C3ReadD(self, "floorY"));
    }
}

%end

%hook WNLiveRig

- (instancetype)initWithResourceURL:(NSURL *)url
                             scheme:(id)scheme
                               seed:(unsigned int)seed
                         freeGround:(BOOL)freeGround {
    C2Log(@"WNLiveRig init scheme=%@ seed=%u free=%d", scheme, seed, freeGround);
    return %orig;
}

%end

%hook WNClip

- (id)loadClip:(id)clip {
    C2Log(@"PROBE loadClip arg=%@", clip);
    id r = %orig;
    C2Log(@"PROBE loadClip done -> %@", r);
    return r;
}

- (void)selectClip:(id)clip {
    C2Log(@"PROBE selectClip %@", clip);
    %orig;
}

%end

%hook WNRenderer

- (void)setStageSize:(CGSize)size {
    %orig;
    if (size.width > 0 && size.height > 0) gStageSize = size;
    C2Log(@"stage size=%.1fx%.1f", size.width, size.height);
}

// ---- 阶段2 探针 ----
- (instancetype)initWithResourceURL:(NSURL *)url liveOnly:(BOOL)liveOnly {
    C2Log(@"PROBE renderer init url=%@ liveOnly=%d", url.path, liveOnly);
    if (url.path.length) gBundleRoot = [url.path copy];
    return %orig;
}

- (instancetype)initWithResourceURL:(NSURL *)url {
    C2Log(@"PROBE renderer init url=%@", url.path);
    if (url.path.length) gBundleRoot = [url.path copy];
    return %orig;
}

%end

%hook PDPetView

- (instancetype)initWithFrame:(CGRect)frame {
    C2Log(@"PROBE petview init %@", NSStringFromCGRect(frame));
    return %orig;
}

- (void)layoutSubviews {
    %orig;
    static NSUInteger n = 0;
    if (n < 4) {
        n++;
        CGRect f = [[(id)self valueForKey:@"frame"] CGRectValue];
        C2Log(@"pet view frame=(%.1f,%.1f %.1fx%.1f)", f.origin.x, f.origin.y, f.size.width, f.size.height);
    }
    static NSUInteger m = 0;
    if (m < 2) {
        m++;
        UIView *v = (UIView *)self;
        C2Log(@"PROBE petview subviews=%lu layers=%lu",
              (unsigned long)v.subviews.count, (unsigned long)v.layer.sublayers.count);
        for (UIView *sv in v.subviews) {
            C2Log(@"  sub %@ frame=%@ hidden=%d alpha=%.2f",
                  NSStringFromClass([sv class]), NSStringFromCGRect(sv.frame),
                  sv.hidden, sv.alpha);
        }
        for (CALayer *l in v.layer.sublayers) {
            C2Log(@"  layer %@ frame=%@ hidden=%d",
                  NSStringFromClass([l class]), NSStringFromCGRect(l.frame), l.hidden);
        }
        C2Log(@"PROBE superview=%@ window=%@",
              v.superview ? NSStringFromClass([v.superview class]) : @"nil",
              v.window ? NSStringFromClass([v.window class]) : @"nil");
    }
    if (gOverlay && !gOverlay.hidden) [(id)gOverlay updatePosition];

    static BOOL once = NO;
    if (!once) {
        once = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIView *pv = PDFindPetView();
            if (pv) PDApplyCharacter(pv, NO);
        });
    }
}

%end


// ===================== 阶段3：角色帧层 =====================



@implementation PDFrameOverlay

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor clearColor];
        self.layer.magnificationFilter = kCAFilterLinear;
        self.layer.minificationFilter = kCAFilterLinear;

        // 双缓冲：A/B 两个 layer 交替，切换动作时先画背面再交换
        _layerA = [CALayer layer];
        _layerB = [CALayer layer];
        for (CALayer *l in @[_layerA, _layerB]) {
            l.frame = self.bounds;
            l.contentsGravity = kCAGravityResizeAspect;
            l.magnificationFilter = kCAFilterLinear;
            l.minificationFilter = kCAFilterLinear;
            l.opacity = 0.0;
            [self.layer addSublayer:l];
        }
        _layerA.opacity = 1.0;
        _front = 0;
        self.hidden = YES;
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layerA.frame = self.bounds;
    self.layerB.frame = self.bounds;
    [CATransaction commit];
}

- (CALayer *)frontLayer { return self.front == 0 ? self.layerA : self.layerB; }
- (CALayer *)backLayer  { return self.front == 0 ? self.layerB : self.layerA; }

- (void)setAction:(NSString *)action {
    if ([_action isEqualToString:action]) return;
    _action = [action copy];
    _index = 0;
    _acc = 0;
    NSDictionary *c = self.clips[action];
    double ms = [c[@"frameMs"] doubleValue];
    _frameMs = (ms > 0 ? ms : 42.0) / 1000.0;

    // 先把新动作首帧画到背面层，再原子交换，避免切换瞬间闪空
    NSArray *fr = c[@"frames"];
    if (fr.count) {
        NSString *rel = fr[0];
        if ([rel isKindOfClass:[NSString class]]) {
            NSString *path = [self.root stringByAppendingPathComponent:
                              [@"frames" stringByAppendingPathComponent:rel]];
            UIImage *img = [UIImage imageWithContentsOfFile:path];
            if (img) {
                CALayer *back = [self backLayer];
                CALayer *front = [self frontLayer];
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                back.contents = (__bridge id)img.CGImage;
                back.opacity = 1.0;
                front.opacity = 0.0;
                [CATransaction commit];
                self.front = 1 - self.front;
                return;
            }
        }
    }
    [self applyFrame];
}

- (void)applyFrame {
    NSDictionary *c = self.clips[self.action];
    NSArray *fr = c[@"frames"];
    if (!fr.count) return;
    if (self.index >= (NSInteger)fr.count) self.index = 0;
    NSString *rel = fr[self.index];
    if (![rel isKindOfClass:[NSString class]]) return;
    NSString *path = [self.root stringByAppendingPathComponent:
                      [@"frames" stringByAppendingPathComponent:rel]];
    UIImage *img = [UIImage imageWithContentsOfFile:path];
    if (!img) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self frontLayer].contents = (__bridge id)img.CGImage;
    [CATransaction commit];
}

- (void)start {
    if (self.link) return;
    self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    self.link.preferredFramesPerSecond = 60;
    [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)stop {
    [self.link invalidate];
    self.link = nil;
}

- (void)tick:(CADisplayLink *)l {
    if (self.hidden || !self.superview) { [self stop]; return; }
    NSDictionary *c = self.clips[self.action];
    NSArray *fr = c[@"frames"];
    if (!fr.count) return;

    if (l) {
        _acc += (l.targetTimestamp - l.timestamp);
        if (_acc < _frameMs) return;
        _acc = 0;
        _index = (_index + 1) % fr.count;
    }
    [self applyFrame];
    [self updatePosition];
}

- (void)updatePosition {
    UIView *host = self.superview;
    if (!host) return;
    CGRect hb = host.bounds;
    if (hb.size.width <= 0 || hb.size.height <= 0) return;

    if (!gMotion) gMotion = PDCurrentMotion();

    double px = 320.0;
    double stageH = (gStageSize.height > 0 ? gStageSize.height : 1388.0);
    double py = stageH;
    BOOL valid = NO;
    if (gMotion) {
        Ivar pIvar = C3Ivar(gMotion, "p");
        if (pIvar) {
            double *p = (double *)((char *)(__bridge void *)gMotion + ivar_getOffset(pIvar));
            if (isfinite(p[0]) && isfinite(p[1])) {
                px = p[0];
                py = p[1];
                valid = YES;
            }
        }
    }

    // 舞台坐标偶尔会越界（旧 gMotion、睡眠姿态、舞台高度切到 296）。
    // 先夹进舞台，再按宿主高度换算，最后按安全区夹一次。
    if (py < 0) py = 0;
    if (py > stageH) py = stageH;

    CGFloat h = 128.0;
    CFPropertyListRef sz = CFPreferencesCopyAppValue(CFSTR("Size"), CFSTR(C2_DOMAIN));
    if (sz) {
        if (CFGetTypeID(sz) == CFNumberGetTypeID()) {
            double v = 0; CFNumberGetValue((CFNumberRef)sz, kCFNumberDoubleType, &v);
            if (v > 24 && v < 400) h = v;
        }
        CFRelease(sz);
    }
    CGFloat w = h * 432.0 / 360.0;

    double sx = hb.size.width / 640.0;
    double sy = hb.size.height / stageH;
    if (!isfinite(sx) || sx <= 0) sx = 1.0;
    if (!isfinite(sy) || sy <= 0) sy = sx;
    // 舞台变矮（296）时不要按宿主全高放大位置；取两者较小值。
    if (sy > sx) sy = sx;

    CGFloat x = px * sx - w / 2.0;
    CGFloat y = py * sy - h;

    CGFloat safeBottom = 0;
    if (@available(iOS 11.0, *)) {
        safeBottom = host.safeAreaInsets.bottom;
        if (safeBottom <= 0 && host.window) safeBottom = host.window.safeAreaInsets.bottom;
        if (safeBottom <= 0) safeBottom = 20.0;
    }
    CGFloat maxY = hb.size.height - safeBottom - h - 6.0;
    if (maxY < 0) maxY = 0;
    if (y > maxY) y = maxY;
    if (y < 0) y = 0;

    CGFloat minX = -w * 0.45;
    CGFloat maxX = hb.size.width - w * 0.55;
    if (maxX < minX) maxX = minX;
    if (x < minX) x = minX;
    if (x > maxX) x = maxX;

    self.frame = CGRectMake(x, y, w, h);

    static NSUInteger dbg = 0;
    if ((dbg++ % 120) == 0) {
        C2Log(@"pos p=(%.1f,%.1f) valid=%d stage=%.0fx%.0f host=%.0fx%.0f safeB=%.0f h=%.0f frame=(%.1f,%.1f %.0fx%.0f)",
              px, py, valid, gStageSize.width, gStageSize.height,
              hb.size.width, hb.size.height, safeBottom, h, x, y, w, h);
    }

    // 移动检测：走动时切 windy，向左镜像，停下回 idle
    if (isfinite(px)) {
        double dx = px - _lastPx;
        if (fabs(dx) > 0.6) {
            _lastMoveAt = CACurrentMediaTime();
            if (dx < -0.6) self.layer.transform = CATransform3DMakeScale(-1, 1, 1);
            else if (dx > 0.6) self.layer.transform = CATransform3DIdentity;
            if (!_moving) { _moving = YES; [self setAction:@"windy"]; }
        } else if (_moving && CACurrentMediaTime() - _lastMoveAt > 0.45) {
            _moving = NO;
            self.layer.transform = CATransform3DIdentity;
            [self setAction:@"idle"];
        }
        _lastPx = px;
    }
}
@end

static id PDCurrentMotion(void) {
    @try {
        UIView *pv = PDFindPetView();
        if (!pv) return nil;
        id renderer = [pv valueForKey:@"renderer"];
        id rig = [renderer valueForKey:@"liveRig"];
        id motion = [rig valueForKey:@"motion"];
        return motion;
    } @catch (NSException *e) {
        C2Log(@"currentMotion exception: %@", e.reason);
        return nil;
    }
}

static NSString *PDCharacterID(void) {
    CFPreferencesAppSynchronize(CFSTR(C2_DOMAIN));
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("Character"), CFSTR(C2_DOMAIN));
    NSString *s = v ? [(__bridge NSString *)v copy] : @"default";
    if (v) CFRelease(v);
    return s;
}

static void PDApplyCharacter(UIView *petView, BOOL force) {
    static BOOL busy = NO;
    if (busy) return;
    busy = YES;
    @try {
    NSString *cid = PDCharacterID();
    BOOL frames = ![cid isEqualToString:@"default"];

    if (frames) {
        NSString *base = gBundleRoot.length ? gBundleRoot
                                            : @"/Library/Application Support/PetDFY.bundle";
        NSString *root = [base stringByAppendingPathComponent:
                          [@"characters" stringByAppendingPathComponent:cid]];
        NSDictionary *clips = [NSDictionary dictionaryWithContentsOfFile:
            [root stringByAppendingPathComponent:@"clips.plist"]];
        if (!clips) {
            C2Log(@"char apply: no clips for %@ -> fallback", cid);
            frames = NO;
        } else {
            if (!gOverlay) {
                gOverlay = [[NSClassFromString(@"PDFrameOverlay") alloc] initWithFrame:petView.bounds];
                [petView.superview addSubview:gOverlay];
            }
            gMotion = PDCurrentMotion();
            gOverlay.root = root;
            gOverlay.clips = clips;
            [gOverlay setAction:@"idle"];
            [gOverlay start];
            gOverlay.hidden = NO;
            petView.layer.opacity = 0.0;
            [gOverlay updatePosition];
            C2Log(@"character -> %@ (frames overlay)", cid);
        }
    }

    if (!frames) {
        [gOverlay stop];
        gOverlay.hidden = YES;
        petView.layer.opacity = 1.0;
        if (force) C2Log(@"character -> default (live)");
    }
    } @catch (NSException *e) {
        C2Log(@"applyCharacter exception: %@", e.reason);
        petView.layer.opacity = 1.0;
    }
    busy = NO;
}

static UIView *PDFindPetView(void) {
    @try {
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            if (![w isKindOfClass:NSClassFromString(@"PDWindow")]) continue;
            for (UIView *v in w.subviews) {
                if (![v isKindOfClass:NSClassFromString(@"PDHostRootView")]) continue;
                for (UIView *s in v.subviews) {
                    if ([s isKindOfClass:NSClassFromString(@"PDPetView")]) return s;
                }
            }
        }
    } @catch (NSException *e) {
        C2Log(@"findPetView exception: %@", e.reason);
    }
    return nil;
}

static void PDCharacterChanged(CFNotificationCenterRef c, void *o,
                               CFStringRef name, const void *obj,
                               CFDictionaryRef info) {
    // 不在通知线程碰 UI，全部丢到主线程；block 不捕获任何对象
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            UIView *petView = PDFindPetView();
            if (petView) PDApplyCharacter(petView, YES);
        } @catch (NSException *e) {
            C2Log(@"characterChanged exception: %@", e.reason);
        }
    });
}

%ctor {
    C2Log(@"PetDFYExt loaded (C5-frameoverlay)");
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), NULL, PDCharacterChanged,
        CFSTR("com.susudear.petdfyprefs/saved"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
