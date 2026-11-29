//
//  PetDFYExt — C2 扩展层（原版二进制不动）
//  作用：绕过原版 PDPreferences 的 4 套服装白名单，让 live/model.json 里的 15 套都能生效。
//  只 hook 偏好读取/重载，不碰渲染、物理、坐标系。
//
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

#define C2_DOMAIN "com.susudear.petdfyprefs"

@protocol C2OutfitSetter <NSObject>
- (void)setOutfit:(id)outfit;
@end

@protocol C2MotionBounds <NSObject>
- (double)minX;
- (double)maxX;
@end

static void C2Log(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *path = @"/var/mobile/Media/petdfy-ext.log";
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) [fm createFileAtPath:path contents:nil attributes:nil];
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
    if ([attrs fileSize] > 256 * 1024) {
        [[NSData data] writeToFile:path atomically:YES];
    }
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
    [h seekToEndOfFile];
    NSString *out = [NSString stringWithFormat:@"[%@] %@\n", [NSDate date], line];
    [h writeData:[out dataUsingEncoding:NSUTF8StringEncoding]];
    [h synchronizeFile];
    [h closeFile];
}

static void C2Haptic(UIImpactFeedbackStyle style) {
    static NSTimeInterval last = 0;
    NSTimeInterval now = CACurrentMediaTime();
    if (now - last < 0.12) return;
    last = now;
    dispatch_async(dispatch_get_main_queue(), ^{
        static UIImpactFeedbackGenerator *gen = nil;
        if (!gen) gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:style];
        [gen impactOccurred];
        [gen prepare];
    });
}

static double C2LastPointerX = NAN;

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

%hook PDPreferences

// 原版 getter 会返回白名单回退后的值；这里直接给 CFPreferences 里的原始字符串。
- (id)outfit {
    NSString *raw = C2RawOutfit();
    if (raw.length) {
        C2Log(@"outfit getter -> %@ (raw override)", raw);
        return raw;
    }
    return %orig;
}

// 原版 reload 会把白名单外的值写回 maid；reload 完再覆盖一次。
- (void)reload {
    %orig;
    NSString *raw = C2RawOutfit();
    if (raw.length) {
        [(id<C2OutfitSetter>)self setOutfit:raw];
        C2Log(@"reload -> forced outfit=%@", raw);
    }
}

- (void)reloadPreferences {
    %orig;
    NSString *raw = C2RawOutfit();
    if (raw.length) {
        [(id<C2OutfitSetter>)self setOutfit:raw];
        C2Log(@"reloadPreferences -> forced outfit=%@", raw);
    }
}

%end

%hook WNMotion

// 拖拽撞到舞台左右边界：只在“刚撞上”的一帧触发，避免连续震动。
- (void)pointerMove:(CGPoint)pt milliseconds:(double)ms {
    %orig;
    double minX = [(id<C2MotionBounds>)self minX];
    double maxX = [(id<C2MotionBounds>)self maxX];
    BOOL hit = NO;
    if (!isnan(C2LastPointerX)) {
        if (pt.x <= minX && C2LastPointerX > minX) hit = YES;
        if (pt.x >= maxX && C2LastPointerX < maxX) hit = YES;
    }
    C2LastPointerX = pt.x;
    if (hit) {
        C2Haptic(UIImpactFeedbackStyleLight);
        C2Log(@"haptic edge x=%.1f range=[%.1f,%.1f]", pt.x, minX, maxX);
    }
}

// 落地碰撞：轻震一下。
- (void)land {
    %orig;
    C2Haptic(UIImpactFeedbackStyleLight);
    C2Log(@"haptic land");
}

%end

%hook WNLiveRig

- (void)setOutfit:(id)outfit {
    C2Log(@"WNLiveRig setOutfit: %@", outfit);
    %orig;
}

- (instancetype)initWithResourceURL:(NSURL *)url
                             scheme:(id)scheme
                               seed:(unsigned int)seed
                         freeGround:(BOOL)freeGround {
    C2Log(@"WNLiveRig init scheme=%@ seed=%u free=%d", scheme, seed, freeGround);
    return %orig;
}

%end

%hook PDOverlayController

- (void)applyAppearance {
    C2Log(@"applyAppearance begin");
    %orig;
    C2Log(@"applyAppearance end");
}

%end

%ctor {
    C2Log(@"PetDFYExt loaded (C2)");
}
