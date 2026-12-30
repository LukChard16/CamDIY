# CamDIY —— 相机增强 tweak（复刻 AxsSST 相机部分：录像暂停/切格式/闪光灯/毫秒计时）
# bundle id: com.camdiy
THEOS := /opt/linux-ios-arm64e-toolchain/theos
export THEOS

TARGET := iphone:clang:16.5:15.0
THEOS_PACKAGE_SCHEME := roothide
FINALPACKAGE = 1
ARCHS = arm64 arm64e

include $(THEOS)/makefiles/common.mk

# ---------- tweak dylib ----------
TWEAK_NAME = CamDIY
CamDIY_FILES = Tweak.xm CamDIYConfig.m
CamDIY_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-objc-method-access -Wno-nullability-completeness -Wno-unused-variable -Wno-unused-function
CamDIY_FRAMEWORKS = Foundation CoreFoundation UIKit QuartzCore
CamDIY_PRIVATE_FRAMEWORKS = CameraUI
CamDIY_LDFLAGS = -Wl,-undefined,dynamic_lookup -Wl,-fixup_chains

include $(THEOS_MAKE_PATH)/tweak.mk

# ---------- preference bundle ----------
BUNDLE_NAME = CamDIYPrefs
CamDIYPrefs_FILES = CamDIYPrefsRootListController.m
CamDIYPrefs_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-objc-method-access -Wno-nullability-completeness
CamDIYPrefs_FRAMEWORKS = UIKit Foundation
CamDIYPrefs_PRIVATE_FRAMEWORKS = Preferences
CamDIYPrefs_RESOURCE_DIRS = Resources
CamDIYPrefs_INSTALL_PATH = /Library/PreferenceBundles
CamDIYPrefs_LDFLAGS = -Wl,-fixup_chains

include $(THEOS_MAKE_PATH)/bundle.mk

# ldid 伪签名（roothide 产物按惯例签名）
after-stage::
	@echo "==> ldid 伪签名 CamDIY dylib"
	@$(THEOS_PROJECT_DIR)/sign.sh "$(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/CamDIY.dylib"
	@echo "==> ldid 伪签名 CamDIYPrefs bundle"
	@$(THEOS_PROJECT_DIR)/sign.sh "$(THEOS_STAGING_DIR)/Library/PreferenceBundles/CamDIYPrefs.bundle/CamDIYPrefs"
