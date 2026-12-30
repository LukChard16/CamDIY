//
//  CamDIYPrefsRootListController.m —— 设置页控制器
//  复刻原插件：改开关后写 com.camdiy.plist + 发 Darwin 通知热重载，无需 respring
//

#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <CoreFoundation/CoreFoundation.h>

static NSString *const kNotifyName = @"com.camdiy.preferences-changed";

@interface CamDIYPrefsRootListController : PSListController
@end

@implementation CamDIYPrefsRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

// PreferenceLoader 开关改动走这里：super 写盘后发 Darwin 通知，tweak 侧收到即 reload
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [super setPreferenceValue:value specifier:specifier];

    CFNotificationCenterRef center = CFNotificationCenterGetDarwinNotifyCenter();
    CFNotificationCenterPostNotification(center,
                                         (__bridge CFStringRef)kNotifyName,
                                         NULL, NULL, true);
}

@end
