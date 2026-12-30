//
//  CamDIYConfig.m —— 复刻 AxsSSTConfig 四个方法
//  axs_sst_shared(dispatch_once 单例) / axs_sst_reload(读 plist 进 snapshot)
//  axs_sst_valueForKey:defaultValue:(snapshot 取值) / axs_sst_isEnabled(enabled 键)
//

#import "CamDIYConfig.h"
#import <CoreFoundation/CoreFoundation.h>

static NSString *const kDomain = @"com.camdiy";

@implementation CamDIYConfig {
    NSDictionary *_snapshot;
}

+ (instancetype)shared {
    static CamDIYConfig *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inst = [[self alloc] init];
        [inst reload];
    });
    return inst;
}

- (void)reload {
    // 优先读偏好域持久化字典（等价于原版读 plist；NSUserDefaults 走同一套 CFPreferences）
    NSDictionary *domain = [[NSUserDefaults standardUserDefaults] persistentDomainForName:kDomain];
    self->_snapshot = domain ? [domain copy] : @{};
}

- (BOOL)valueForKey:(NSString *)key defaultValue:(BOOL)def {
    id v = self->_snapshot[key];
    if (v == nil) return def;
    if ([v respondsToSelector:@selector(boolValue)]) return [v boolValue];
    return def;
}

- (BOOL)isEnabled {
    return [self valueForKey:@"enabled" defaultValue:NO];
}

@end
