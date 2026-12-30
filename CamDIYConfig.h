//
//  CamDIYConfig.h —— 配置单例（复刻 AxsSSTConfig 机制）
//  偏好域 com.camdiy，plist: /var/mobile/Library/Preferences/com.camdiy.plist
//  Darwin 通知 com.camdiy.preferences-changed 触发热重载，无需 respring
//

#import <Foundation/Foundation.h>

@interface CamDIYConfig : NSObject

+ (instancetype)shared;

/// 从偏好域重读全部键值到内存快照（通知回调调用）
- (void)reload;

/// 读某个开关，缺省返回 def（一般 NO）
- (BOOL)valueForKey:(NSString *)key defaultValue:(BOOL)def;

/// 总开关 enabled
- (BOOL)isEnabled;

@end
