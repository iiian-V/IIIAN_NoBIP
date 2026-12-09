TARGET := iphone:clang:16.5:15.0
ARCHS = arm64e
INSTALL_TARGET_PROCESSES = Camera replayd

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = NoBIP

NoBIP_FILES = Tweak.x
NoBIP_FRAMEWORKS = Foundation AudioToolbox
NoBIP_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/tweak.mk
