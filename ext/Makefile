TARGET = iphone:clang:latest:16.0
ARCHS = arm64e
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = PetDFYExt
PetDFYExt_FILES = PetDFYExt.xm
PetDFYExt_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-error
PetDFYExt_FRAMEWORKS = Foundation UIKit CoreFoundation
PetDFYExt_LDFLAGS = -Wl,-undefined,dynamic_lookup -Wl,-install_name,@loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/PetDFYExt.dylib
PetDFYExt_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries

include $(THEOS_MAKE_PATH)/tweak.mk
