//
//  PetDFYExt — C2 扩展层（原版二进制不动）
//  作用：绕过原版 PDPreferences 的 4 套服装白名单，让 live/model.json 里的 15 套都能生效。
//  只 hook 偏好读取/重载，不碰渲染、物理、坐标系。
//
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>

#define C2_DOMAIN "com.susudear.petdfyprefs"

@protocol C2OutfitSetter <NSObject>
- (void)setOutfit:(id)outfit;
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
