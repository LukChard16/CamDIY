//
//  Tweak.xm — CamDIY 相机增强
//  复刻 AxsSST 5.2.0-22 的相机部分（Ghidra 伪代码 1:1 重写）：
//    1) videoPauseResume 录像暂停/继续（计时冻结、pause/resumeRecording）
//    3) videoFlash       录像中开关闪光灯（闪光灯交互期欺骗系统 isCapturingVideo=NO）
//    4) msTimer          录像计时显示毫秒（1ms NSTimer + NSDateFormatter HH:mm:ss.SS）
//  注：功能2 tapVideoConfig（点帧率切格式）已按需求移除，帧率栏恢复系统原生。
//
//  仅注入 com.apple.camera。偏好域 com.camdiy，Darwin 通知热重载。
//  默认全关：总开关 enabled 或子开关关时，原样转发系统原实现（保存的 IMP 指针）。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <substrate.h>
#import "CamDIYConfig.h"

static BOOL enabled(void) { return [[CamDIYConfig shared] isEnabled]; }
static NSString *const kVideoPauseResume = @"videoPauseResume";
static NSString *const kVideoFlash       = @"videoFlash";
static NSString *const kMsTimer          = @"msTimer";
static BOOL sw(NSString *key) { return [[CamDIYConfig shared] valueForKey:key defaultValue:NO]; }

#define MSG(obj, sel) ((id(*)(id, SEL))objc_msgSend)((id)(obj), @selector(sel))
#define MSG1(obj, sel, a) ((id(*)(id, SEL, id))objc_msgSend)((id)(obj), @selector(sel), (id)(a))
#define MSGBOOL(obj, sel) ((BOOL(*)(id, SEL))objc_msgSend)((id)(obj), @selector(sel))
#define MSGINT(obj, sel) ((NSInteger(*)(id, SEL))objc_msgSend)((id)(obj), @selector(sel))
#define SET(obj, sel, val) ((void(*)(id, SEL, id))objc_msgSend)((id)(obj), @selector(sel), (id)(val))
// 固定签名调用宏：避免变参宏里 BOOL/局部变量在类型转换位被误当类型名
#define CALL0(target, sel) ((void(*)(id, SEL))objc_msgSend)((id)(target), @selector(sel))
#define CALL_BOOL(target, sel, b) ((void(*)(id, SEL, BOOL))objc_msgSend)((id)(target), @selector(sel), (BOOL)(b))
#define CALL_INT(target, sel, i) ((void(*)(id, SEL, NSInteger))objc_msgSend)((id)(target), @selector(sel), (NSInteger)(i))
#define CALL_2BOOL(target, sel, b1, b2) ((void(*)(id, SEL, BOOL, BOOL))objc_msgSend)((id)(target), @selector(sel), (BOOL)(b1), (BOOL)(b2))

static id getIvar(id obj, NSString *key) { return [obj valueForKey:key]; }

// ============================================================
// 关联对象 key
// ============================================================
static char kAssocPauseBtn, kAssocPauseBtnBottom;
static char kAssocPauseBtnVF, kAssocOverrideColor, kAssocTimerPauseDate, kAssocTimerPrevFire;
static char kAssocPauseIcon;   // 方案A：自定义 pause/play 图标 UIImageView

// 闪光灯交互期全局标志（复刻 DAT_00018be0）
static BOOL gFlashInteraction = NO;

// ============================================================
// 原实现 IMP 指针（MSHookMessageEx 第 4 参数接收，用于关时原样转发）
// ============================================================
static void (*orig_updateText)(id, SEL);
static void (*orig_startTimer)(id, SEL);
static void (*orig_endTimer)(id, SEL);
static id (*orig_innerShapeColor)(id, SEL);
static void (*orig_shutter_layout)(id, SEL);
static void (*orig_bottom_layout)(id, SEL);
static void (*orig_createVideoControls)(id, SEL);
static void (*orig_updateControlVis)(id, SEL, BOOL);
static void (*orig_showControls)(id, SEL, id, BOOL);
static void (*orig_hideControls)(id, SEL, id, BOOL);
static void (*orig_startCaptureVideo)(id, SEL, id);
static BOOL (*orig_shouldShowIndicator)(id, SEL, NSInteger, id);
static BOOL (*orig_shouldHideFlashBtn)(id, SEL, id);
static void (*orig_updateTopBar)(id, SEL, id, BOOL, BOOL);
static void (*orig_flashIndicator)(id, SEL);
static void (*orig_changedFlashMode)(id, SEL, NSInteger);
static void (*orig_updateTorch)(id, SEL, NSInteger);
static BOOL (*orig_isCapturingVideo)(id, SEL);

// ============================================================
// 功能 4：毫秒计时 msTimer — CAMElapsedTimeView
// ============================================================
static NSDateFormatter *msFormatter(void) {
    static NSDateFormatter *f = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [[NSDateFormatter alloc] init];
        // 原插件 block 0x81ec：timeZoneForSecondsFromGMT:0 → setTimeZone:
        // 不设时区时 dt=0 在 GMT+8 会被格式化成 08:00:00.SS
        [f setTimeZone:[NSTimeZone timeZoneForSecondsFromGMT:0]];
        [f setDateFormat:@"HH:mm:ss.SS"];
    });
    return f;
}

static void hook_updateText(id self, SEL sel) {
    if (enabled() && sw(kMsTimer)) {
        NSDate *start = getIvar(self, @"__startTime");
        NSTimeInterval dt = [[NSDate date] timeIntervalSinceDate:start];
        NSDate *t = [NSDate dateWithTimeIntervalSince1970:dt];
        NSString *s = [msFormatter() stringFromDate:t];
        SET(MSG(self, _timeLabel), setText:, s);
        return;
    }
    if (orig_updateText) orig_updateText(self, sel);
}

static void hook_startTimer(id self, SEL sel) {
    if (enabled() && sw(kMsTimer)) {
        id old = getIvar(self, @"__updateTimer");
        if (old) CALL0(old, invalidate);
        NSDate *now = [NSDate date];
        [self setValue:now forKey:@"__startTime"];
        NSTimer *tmr = [[NSTimer alloc] initWithFireDate:now interval:0.001
                                                  target:self selector:@selector(_updateForTimer:)
                                                userInfo:nil repeats:YES];
        [self setValue:tmr forKey:@"__updateTimer"];
        NSRunLoop *rl = [NSRunLoop currentRunLoop];
        [rl addTimer:tmr forMode:NSDefaultRunLoopMode];
        [rl addTimer:tmr forMode:UITrackingRunLoopMode];
        return;
    }
    if (orig_startTimer) orig_startTimer(self, sel);
}

static void cam_pauseTimer(id self, SEL sel) {
    NSTimer *tmr = getIvar(self, @"__updateTimer");
    if (tmr) {
        objc_setAssociatedObject(tmr, &kAssocTimerPauseDate, [NSDate date], OBJC_ASSOCIATION_RETAIN);
        objc_setAssociatedObject(tmr, &kAssocTimerPrevFire, [tmr fireDate], OBJC_ASSOCIATION_RETAIN);
        [tmr setFireDate:[NSDate distantFuture]];
    }
}

static void cam_resumeTimer(id self, SEL sel) {
    NSTimer *tmr = getIvar(self, @"__updateTimer");
    NSDate *pauseDate = objc_getAssociatedObject(tmr, &kAssocTimerPauseDate);
    NSDate *prevFire = objc_getAssociatedObject(tmr, &kAssocTimerPrevFire);
    if (!pauseDate || !prevFire) return;
    NSTimeInterval pauseDur = -[pauseDate timeIntervalSinceNow];
    [tmr setFireDate:[NSDate dateWithTimeInterval:pauseDur sinceDate:prevFire]];
    NSDate *start = getIvar(self, @"__startTime");
    [self setValue:[NSDate dateWithTimeInterval:pauseDur sinceDate:start] forKey:@"__startTime"];
}

static void cam_updateUI_recording(id self, SEL sel, BOOL paused, BOOL recording) {
    // 用户要求不变色：暂停/继续保持系统原生配色，不做任何染色
    (void)paused; (void)recording;
}

static void hook_endTimer(id self, SEL sel) {
    NSTimer *tmr = getIvar(self, @"__updateTimer");
    if (tmr) {
        objc_setAssociatedObject(tmr, &kAssocTimerPauseDate, nil, OBJC_ASSOCIATION_RETAIN);
        objc_setAssociatedObject(tmr, &kAssocTimerPrevFire, nil, OBJC_ASSOCIATION_RETAIN);
    }
    CALL_2BOOL(self, updateUI:recording:, NO, NO);
    if (orig_endTimer) orig_endTimer(self, sel);
}

// ============================================================
// 功能 1：录像暂停/继续 videoPauseResume
// ============================================================
static id cam_pauseBtn(id self, SEL sel) { return objc_getAssociatedObject(self, &kAssocPauseBtn); }
static void cam_setPauseBtn(id self, SEL sel, id v) { objc_setAssociatedObject(self, &kAssocPauseBtn, v, OBJC_ASSOCIATION_RETAIN); }
static BOOL cam_overrideColor(id self, SEL sel) { BOOL b = NO; NSValue *v = objc_getAssociatedObject(self, &kAssocOverrideColor); [v getValue:&b]; return b; }
static void cam_setOverrideColor(id self, SEL sel, BOOL b) { NSValue *v = [NSValue valueWithBytes:&b objCType:@encode(BOOL)]; objc_setAssociatedObject(self, &kAssocOverrideColor, v, OBJC_ASSOCIATION_RETAIN); }
static id cam_pauseBtnBottom(id self, SEL sel) { return objc_getAssociatedObject(self, &kAssocPauseBtnBottom); }
static void cam_setPauseBtnBottom(id self, SEL sel, id v) { objc_setAssociatedObject(self, &kAssocPauseBtnBottom, v, OBJC_ASSOCIATION_RETAIN); }
static id cam_pauseBtnVF(id self, SEL sel) { return objc_getAssociatedObject(self, &kAssocPauseBtnVF); }
static void cam_setPauseBtnVF(id self, SEL sel, id v) { objc_setAssociatedObject(self, &kAssocPauseBtnVF, v, OBJC_ASSOCIATION_RETAIN); }

// 用户要求不变色：不再 override 染黄快门内圈，始终返回系统原色。
// 仍返回 UIColor 对象(ID)；避免 CGColorRef 强转 id 被 ARC retain 崩溃。
static id hook_innerShapeColor(id self, SEL sel) {
    return orig_innerShapeColor ? orig_innerShapeColor(self, sel) : nil;
}

// 布局辅助（复刻 0xabc4）：把按钮对齐到快门视图侧边
static void layoutPauseButton(id btn, id referenceView, CGFloat scale) {
    if (!btn || !referenceView) return;
    CGSize intrinsic = [btn intrinsicContentSize];
    CGRect refFrame = [referenceView frame];
    CGRect align = [referenceView alignmentRectForFrame:refFrame];
    CGFloat y = CGRectGetMidY(align) - intrinsic.height * 0.5;
    UIEdgeInsets insets = UIEdgeInsetsMake(15, 15, 15, 15);
    ((void(*)(id, SEL, UIEdgeInsets))objc_msgSend)(btn, @selector(setTappableEdgeInsets:), insets);
    CGRect btnFrame = [btn frame];
    btnFrame.origin.y = y;
    btnFrame.size = intrinsic;
    [btn setFrame:btnFrame];
}

static void cam_layoutPauseForStyle(id self, SEL sel, NSInteger style) {
    id btn = cam_pauseBtn(self, @selector(pauseResumeDuringVideoButton));
    if (!btn) return;
    // 方案A：布局时强制隐藏系统内圈，防止 setMode/layout 把它重新显示成红点
    UIView *inner = MSG(btn, _innerView);
    if (inner) [inner setHidden:YES];
    if (style == 2) {
        CGRect f = [self frame];
        [btn setFrame:CGRectMake(CGRectGetWidth(f) * 0.5 - 23.5, CGRectGetMaxY(f) - 126.0, 47.0, 47.0)];
    } else {
        layoutPauseButton(btn, MSG(self, shutterButton), 1.0);
    }
}

static void hook_bottom_layout(id self, SEL sel) {
    if (orig_bottom_layout) orig_bottom_layout(self, sel);
    if ([self respondsToSelector:@selector(layoutStyle)]) {
        NSInteger ls = MSGINT(self, layoutStyle);
        CALL_INT(self, _layoutPauseResumeDuringVideoButtonForLayoutStyle:, ls);
    }
}

static void hook_shutter_layout(id self, SEL sel) {
    if (orig_shutter_layout) orig_shutter_layout(self, sel);
    if (enabled() && sw(kVideoPauseResume)) {
        layoutPauseButton(cam_pauseBtn(self, @selector(pauseResumeDuringVideoButton)), MSG(self, _centerOuterView), 1.0);
    }
}

static void cam_createPauseButton(id self, SEL sel) {
    if (!enabled() || !sw(kVideoPauseResume)) return;
    if (cam_pauseBtnVF(self, @selector(_pauseResumeDuringVideoButton))) return;

    NSInteger layoutStyle = MSGINT(self, _layoutStyle);
    Class CUShutter = NSClassFromString(@"CUShutterButton");
    id smallBtn = nil;
    if ([CUShutter respondsToSelector:@selector(smallShutterButtonWithLayoutStyle:)])
        smallBtn = ((id(*)(id, SEL, NSInteger))objc_msgSend)(CUShutter, @selector(smallShutterButtonWithLayoutStyle:), layoutStyle);
    else
        smallBtn = MSG(CUShutter, smallShutterButton);
    if (!smallBtn) return;

    id innerView = MSG(smallBtn, _innerView);
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:24];
    UIImage *img = [UIImage systemImageNamed:@"pause.fill" withConfiguration:cfg];
    UIImageView *iv = [[UIImageView alloc] initWithImage:img];
    [iv setTintColor:[UIColor whiteColor]];
    [iv setAutoresizingMask:UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight];
    [iv setContentMode:UIViewContentModeScaleAspectFit];
    [iv setFrame:[innerView bounds]];
    [iv setTag:2024];
    [smallBtn addSubview:iv];
    [innerView setHidden:YES];
    // 方案A：保存图标 view 与配置，状态切换时只换 image，innerView 永不露出
    objc_setAssociatedObject(self, &kAssocPauseIcon, iv, OBJC_ASSOCIATION_RETAIN);

    cam_setPauseBtnVF(self, @selector(set_pauseResumeDuringVideoButton:), smallBtn);
    [smallBtn addTarget:self action:@selector(handlePauseResumeDuringVideoButtonPressed:) forControlEvents:UIControlEventTouchUpInside];
    // 原插件 0xa430: mov w2,#1 —— setMode: 收标量整数,不是 NSNumber 对象
    CALL_INT(smallBtn, setMode:, 1);
    [smallBtn setExclusiveTouch:YES];
    CALL_INT(self, _embedPauseResumeDuringVideoButtonWithLayoutStyle:, layoutStyle);
}

static void cam_embedPauseButton(id self, SEL sel, NSInteger style) {
    id btn = cam_pauseBtnVF(self, @selector(_pauseResumeDuringVideoButton));
    BOOL embedInBar = (style == 2) ? YES : MSGBOOL(self, isEmulatingImagePicker);
    BOOL shouldCreate = MSGBOOL(self, _shouldCreateAndEmbedControls);
    if (!shouldCreate) {
        id ctrl = getIvar(self, @"_dynamicShutterControl");
        if (!embedInBar) {
            if (cam_pauseBtn(ctrl, @selector(pauseResumeDuringVideoButton)) != btn) {
                id old = cam_pauseBtn(ctrl, @selector(pauseResumeDuringVideoButton));
                if (old) [old removeFromSuperview];
                cam_setPauseBtn(ctrl, @selector(setPauseResumeDuringVideoButton:), btn);
                [ctrl addSubview:btn];
            }
        } else {
            cam_setPauseBtn(ctrl, @selector(setPauseResumeDuringVideoButton:), nil);
        }
    } else {
        id bar = MSG(MSG(self, viewfinderView), bottomBar);
        if (!embedInBar) {
            if (cam_pauseBtnBottom(bar, @selector(pauseResumeDuringVideoButton)) != btn) {
                id old = cam_pauseBtnBottom(bar, @selector(pauseResumeDuringVideoButton));
                if (old) [old removeFromSuperview];
                cam_setPauseBtnBottom(bar, @selector(setPauseResumeDuringVideoButton:), btn);
                [bar addSubview:btn];
            }
        } else {
            cam_setPauseBtnBottom(bar, @selector(setPauseResumeDuringVideoButton:), nil);
        }
    }
}

// 方案A：innerView（CUShutterButton 系统内圈，mode=1 时是红色实心圆）永远隐藏，
// 两个状态都用我们自己的白色 SF Symbol 图标切换，彻底不露红底、不做任何变色：
//   录制中（点击后进入暂停，paused=YES）→ pause.fill（⏸）
//   暂停后（点击后继续录制，paused=NO）  → play.fill （▶）
// 参数 paused 语义 = 点击后的新暂停状态（= !点击前 isRecordingPaused，与原插件 0xa770 一致）。
static void cam_updatePauseVisibility(id self, SEL sel, BOOL paused) {
    id btn = cam_pauseBtnVF(self, @selector(_pauseResumeDuringVideoButton));
    if (!btn) return;
    UIView *inner = MSG(btn, _innerView);
    [inner setHidden:YES];   // 系统内圈永不显示

    UIImageView *icon = objc_getAssociatedObject(self, &kAssocPauseIcon);
    if (!icon) icon = [btn viewWithTag:2024];
    if (!icon) return;
    [icon setHidden:NO];
    NSString *name = paused ? @"play.fill" : @"pause.fill";
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:24];
    [icon setImage:[UIImage systemImageNamed:name withConfiguration:cfg]];
}

static BOOL shouldHidePauseButton(id self) {
    if (!enabled() || !sw(kVideoPauseResume)) return YES;
    id cfg = MSG(self, _currentGraphConfiguration);
    if (!cfg) return NO;
    if ([self respondsToSelector:@selector(_isSpatialVideoInVideoModeActiveForMode:devicePosition:)]) {
        NSInteger mode = MSGINT(cfg, mode);
        NSInteger dev = MSGINT(cfg, devicePosition);
        BOOL spatial = ((BOOL(*)(id, SEL, NSInteger, NSInteger))objc_msgSend)(self, @selector(_isSpatialVideoInVideoModeActiveForMode:devicePosition:), mode, dev);
        if (spatial) return YES;
    }
    NSInteger behavior = MSGINT(cfg, videoEncodingBehavior);
    if (behavior < 2) {
        id cc = MSG(self, _captureController);
        if (MSGBOOL(cc, isCapturingCTMVideo)) return YES;
        return ((BOOL(*)(id, SEL, id))objc_msgSend)(self, @selector(_shouldHideStillDuringVideoButtonForGraphConfiguration:), cfg);
    }
    return YES;
}

static void hook_updateControlVis(id self, SEL sel, BOOL animated) {
    if (orig_updateControlVis) orig_updateControlVis(self, sel, animated);
    BOOL hide = shouldHidePauseButton(self);
    [cam_pauseBtnVF(self, @selector(_pauseResumeDuringVideoButton)) setAlpha:hide ? 0.0 : 1.0];
}
static void hook_showControls(id self, SEL sel, id cfg, BOOL animated) {
    if (orig_showControls) orig_showControls(self, sel, cfg, animated);
    BOOL hide = shouldHidePauseButton(self);
    [cam_pauseBtnVF(self, @selector(_pauseResumeDuringVideoButton)) setAlpha:hide ? 0.0 : 1.0];
}
static void hook_hideControls(id self, SEL sel, id cfg, BOOL animated) {
    BOOL hide = shouldHidePauseButton(self);
    [cam_pauseBtnVF(self, @selector(_pauseResumeDuringVideoButton)) setAlpha:hide ? 0.0 : 1.0];
    if (orig_hideControls) orig_hideControls(self, sel, cfg, animated);
}

static void hook_createVideoControls(id self, SEL sel) {
    if (orig_createVideoControls) orig_createVideoControls(self, sel);
    cam_createPauseButton(self, @selector(_createPauseResumeDuringVideoButtonIfNecessary));
}

// 按钮按下 — 核心暂停/继续（复刻 0xa6a8）
static void cam_handlePauseResume(id self, SEL sel, id sender) {
    id cc = MSG(self, _captureController);
    if (MSGBOOL(cc, isCapturingCTMVideo) || !MSGBOOL(cc, isCapturingVideo)) return;
    id output = MSG(MSG(cc, _captureEngine), movieFileOutput);
    if (!output) return;
    BOOL paused = MSGBOOL(output, isRecordingPaused);

    id elapsed = MSG(self, _elapsedTimeView);
    if (!elapsed) elapsed = getIvar(MSG(self, view), @"_elapsedTimeView");
    BOOL newPaused = !paused;
    CALL_2BOOL(elapsed, updateUI:recording:, newPaused, YES);

    // 用户要求不变色：不再给快门内圈 / 动态快门渲染染色，保持系统原生配色
    CALL_BOOL(self, _updatePauseResumeDuringVideoButton:, newPaused);
    if (!paused) { CALL0(elapsed, pauseTimer); CALL0(output, pauseRecording); }
    else { CALL0(elapsed, resumeTimer); CALL0(output, resumeRecording); }
}

// ============================================================
// 功能 3：录像中闪光灯 videoFlash
// ============================================================
static BOOL isVideoModeForFlash(id cfg) {
    NSInteger device = MSGINT(cfg, device);
    NSInteger mode = MSGINT(cfg, mode);
    return (device != 1 && device < 8 && mode < 6 && ((1ULL << mode) & 0x26ULL) != 0);
}

static void hook_startCaptureVideo(id self, SEL sel, id req) {
    if (orig_startCaptureVideo) orig_startCaptureVideo(self, sel, req);
    if (enabled() && sw(kVideoFlash)) {
        NSInteger mode = MSGINT(self, _currentMode);
        NSInteger device = MSGINT(self, _currentDevice);
        if (device != 1 && device < 8 && mode < 6 && ((1ULL << mode) & 0x26ULL) != 0)
            SET(MSG(self, _flashButton), setAllowsAutomaticFlash_:, @(NO));
    }
}
static BOOL hook_shouldShowIndicator(id self, SEL sel, NSInteger type, id cfg) {
    if (enabled() && sw(kVideoFlash) && type == 0) {
        id cc = MSG(self, _captureController);
        if (isVideoModeForFlash(cfg) && (MSGBOOL(cc, isCapturingVideo) || MSGBOOL(cc, isCapturingTimelapse))) return YES;
    }
    return orig_shouldShowIndicator ? orig_shouldShowIndicator(self, sel, type, cfg) : NO;
}
static BOOL hook_shouldHideFlashBtn(id self, SEL sel, id cfg) {
    if (enabled() && sw(kVideoFlash) && isVideoModeForFlash(cfg)) {
        id cc = MSG(self, _captureController);
        if (MSGBOOL(cc, isCapturingVideo)) return NO;
    }
    return orig_shouldHideFlashBtn ? orig_shouldHideFlashBtn(self, sel, cfg) : NO;
}
static void hook_updateTopBar(id self, SEL sel, id cfg, BOOL capturing, BOOL animated) {
    if (enabled() && sw(kVideoFlash)) {
        NSInteger dev = MSGINT(cfg, device);
        if (dev == 1 || dev > 7) capturing = NO;
    }
    if (orig_updateTopBar) orig_updateTopBar(self, sel, cfg, capturing, animated);
}
static void hook_flashIndicator(id self, SEL sel) {
    if (enabled() && sw(kVideoFlash)) {
        gFlashInteraction = YES;
        if (orig_flashIndicator) orig_flashIndicator(self, sel);
        gFlashInteraction = NO;
        return;
    }
    if (orig_flashIndicator) orig_flashIndicator(self, sel);
}
// 注意: mode 是整型枚举(CAPTorchMode),不是对象。声明为 id 会被 ARC 插入 objc_retain → 崩溃。
static void hook_updateTorch(id self, SEL sel, NSInteger mode) {
    if (enabled() && sw(kVideoFlash)) {
        gFlashInteraction = YES;
        if (orig_updateTorch) orig_updateTorch(self, sel, mode);
        gFlashInteraction = NO;
        return;
    }
    if (orig_updateTorch) orig_updateTorch(self, sel, mode);
}
static void hook_changedFlashMode(id self, SEL sel, NSInteger mode) {
    if (enabled() && sw(kVideoFlash) && mode == 2 && gFlashInteraction) mode = 1;
    if (orig_changedFlashMode) orig_changedFlashMode(self, sel, mode);
}
static BOOL hook_isCapturingVideo(id self, SEL sel) {
    if (enabled() && sw(kVideoFlash) && gFlashInteraction) return NO;
    return orig_isCapturingVideo ? orig_isCapturingVideo(self, sel) : NO;
}

// ============================================================
// 热重载通知回调
// ============================================================
static void reloadConfig(CFNotificationCenterRef center, void *observer,
                         CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    [[CamDIYConfig shared] reload];
}

// ============================================================
// 注册 hook（原插件的 constructor）
// ============================================================
static void installCameraHooks(void) {
    dlopen("/System/Library/PrivateFrameworks/CameraUI.framework/CameraUI", RTLD_LAZY);

    Class elapsed = NSClassFromString(@"CAMElapsedTimeView");
    if (elapsed && [elapsed instancesRespondToSelector:@selector(_updateText)]) {
        MSHookMessageEx(elapsed, @selector(_updateText), (IMP)hook_updateText, (IMP *)&orig_updateText);
        MSHookMessageEx(elapsed, @selector(startTimer), (IMP)hook_startTimer, (IMP *)&orig_startTimer);
        MSHookMessageEx(elapsed, @selector(endTimer), (IMP)hook_endTimer, (IMP *)&orig_endTimer);
        class_addMethod(elapsed, @selector(pauseTimer), (IMP)cam_pauseTimer, "v@:");
        class_addMethod(elapsed, @selector(resumeTimer), (IMP)cam_resumeTimer, "v@:");
        class_addMethod(elapsed, @selector(updateUI:recording:), (IMP)cam_updateUI_recording, "v@:BB");
    }

    Class shutterCtl = NSClassFromString(@"CAMDynamicShutterControl");
    if (shutterCtl) {
        class_addMethod(shutterCtl, @selector(pauseResumeDuringVideoButton), (IMP)cam_pauseBtn, "@@:");
        class_addMethod(shutterCtl, @selector(setPauseResumeDuringVideoButton:), (IMP)cam_setPauseBtn, "v@:@");
        class_addMethod(shutterCtl, @selector(overrideShutterButtonColor), (IMP)cam_overrideColor, "B@:");
        class_addMethod(shutterCtl, @selector(setOverrideShutterButtonColor:), (IMP)cam_setOverrideColor, "v@:B");
        MSHookMessageEx(shutterCtl, @selector(_innerShapeColor), (IMP)hook_innerShapeColor, (IMP *)&orig_innerShapeColor);
        MSHookMessageEx(shutterCtl, @selector(layoutSubviews), (IMP)hook_shutter_layout, (IMP *)&orig_shutter_layout);
    }

    Class bottomBar = NSClassFromString(@"CAMBottomBar");
    if (bottomBar) {
        class_addMethod(bottomBar, @selector(pauseResumeDuringVideoButton), (IMP)cam_pauseBtnBottom, "@@:");
        class_addMethod(bottomBar, @selector(setPauseResumeDuringVideoButton:), (IMP)cam_setPauseBtnBottom, "v@:@");
        class_addMethod(bottomBar, @selector(_layoutPauseResumeDuringVideoButtonForLayoutStyle:), (IMP)cam_layoutPauseForStyle, "v@:l");
        MSHookMessageEx(bottomBar, @selector(layoutSubviews), (IMP)hook_bottom_layout, (IMP *)&orig_bottom_layout);
    }

    Class vf = NSClassFromString(@"CAMViewfinderViewController");
    if (vf) {
        // 功能1 暂停按钮
        class_addMethod(vf, @selector(_pauseResumeDuringVideoButton), (IMP)cam_pauseBtnVF, "@@:");
        class_addMethod(vf, @selector(set_pauseResumeDuringVideoButton:), (IMP)cam_setPauseBtnVF, "v@:@");
        class_addMethod(vf, @selector(_createPauseResumeDuringVideoButtonIfNecessary), (IMP)cam_createPauseButton, "v@:");
        class_addMethod(vf, @selector(_embedPauseResumeDuringVideoButtonWithLayoutStyle:), (IMP)cam_embedPauseButton, "v@:l");
        class_addMethod(vf, @selector(_updatePauseResumeDuringVideoButton:), (IMP)cam_updatePauseVisibility, "v@:B");
        class_addMethod(vf, @selector(handlePauseResumeDuringVideoButtonPressed:), (IMP)cam_handlePauseResume, "v@:@");
        MSHookMessageEx(vf, @selector(_createVideoControlsIfNecessary), (IMP)hook_createVideoControls, (IMP *)&orig_createVideoControls);
        MSHookMessageEx(vf, @selector(updateControlVisibilityAnimated:), (IMP)hook_updateControlVis, (IMP *)&orig_updateControlVis);
        MSHookMessageEx(vf, @selector(_showControlsForGraphConfiguration:animated:), (IMP)hook_showControls, (IMP *)&orig_showControls);
        MSHookMessageEx(vf, @selector(_hideControlsForGraphConfiguration:animated:), (IMP)hook_hideControls, (IMP *)&orig_hideControls);

        // 功能3 闪光灯
        MSHookMessageEx(vf, @selector(_startCapturingVideoWithRequest:), (IMP)hook_startCaptureVideo, (IMP *)&orig_startCaptureVideo);
        MSHookMessageEx(vf, @selector(_shouldShowIndicatorOfType:forGraphConfiguration:), (IMP)hook_shouldShowIndicator, (IMP *)&orig_shouldShowIndicator);
        MSHookMessageEx(vf, @selector(_shouldHideFlashButtonForGraphConfiguration:), (IMP)hook_shouldHideFlashBtn, (IMP *)&orig_shouldHideFlashBtn);
        MSHookMessageEx(vf, @selector(_updateTopBarStyleForGraphConfiguration:capturing:animated:), (IMP)hook_updateTopBar, (IMP *)&orig_updateTopBar);
        MSHookMessageEx(vf, @selector(_handleFlashIndicator), (IMP)hook_flashIndicator, (IMP *)&orig_flashIndicator);
        MSHookMessageEx(vf, @selector(_handleUserChangedToFlashMode:), (IMP)hook_changedFlashMode, (IMP *)&orig_changedFlashMode);
        MSHookMessageEx(vf, @selector(_updateTorchModeOnControllerForMode:), (IMP)hook_updateTorch, (IMP *)&orig_updateTorch);
    }

    Class cuCapture = NSClassFromString(@"CUCaptureController");
    if (cuCapture) MSHookMessageEx(cuCapture, @selector(isCapturingVideo), (IMP)hook_isCapturingVideo, (IMP *)&orig_isCapturingVideo);
}

__attribute__((constructor)) static void camdiy_init(void) {
    @autoreleasepool {
        if (![[[NSBundle mainBundle] bundleIdentifier] isEqualToString:@"com.apple.camera"]) return;
        (void)[CamDIYConfig shared];
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            (CFNotificationCallback)reloadConfig,
            CFSTR("com.camdiy.preferences-changed"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        installCameraHooks();
    }
}
