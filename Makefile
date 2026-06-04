export ARCHS = arm64 arm64e
export TARGET = iphone:clang:15.0:15.0

INSTALL_TARGET_PROCESSES = TIDAL

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = YouLyPlusTIDAL
YouLyPlusTIDAL_FILES = Tweak.xm \
                       YLPLyricsService.mm \
                       YLPLyricsModel.mm \
                       YLPAPIManager.mm \
                       YLPSettingsManager.mm
YouLyPlusTIDAL_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
YouLyPlusTIDAL_FRAMEWORKS = Foundation UIKit CoreMedia
YouLyPlusTIDAL_LIBRARIES = icucore

include $(THEOS_MAKE_PATH)/tweak.mk
