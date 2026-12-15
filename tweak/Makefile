TARGET := iphone:clang:latest:16.0
ARCHS := arm64
FINALPACKAGE := 1

SG_VERSION := $(or $(shell cat ../version.txt 2>/dev/null),0.0.0)
PACKAGE_VERSION := $(SG_VERSION)

include $(THEOS)/makefiles/common.mk

TWEAK_NAME := spotifyglass

spotifyglass_FILES := $(shell find Sources -name '*.m' -o -name '*.mm' -o -name '*.x' -o -name '*.swift' | sort)
spotifyglass_SWIFT_BRIDGING_HEADER := Sources/Shared/Player/SongMenuURI.h
spotifyglass_CFLAGS := -fobjc-arc -ISources -DSG_VERSION=\"$(SG_VERSION)\"
$(foreach f,$(filter %.mm,$(spotifyglass_FILES)),$(eval $(f)_CFLAGS := -std=c++17))
spotifyglass_FRAMEWORKS := UIKit QuartzCore UniformTypeIdentifiers PhotosUI Vision MediaPlayer CoreImage AudioToolbox AVFoundation AVKit CoreMedia CoreVideo ImageIO CoreHaptics Accelerate Network CoreML CoreMotion CoreText NaturalLanguage Metal

spotifyglass_LOGOS_DEFAULT_GENERATOR := internal

SG_AUDIO := ../vendor/audio
spotifyglass_OBJ_FILES := $(SG_AUDIO)/build/ios/libsgaudio.a
Sources/Shared/AudioEffects/SGDSPCrossfeed.m_CFLAGS := -isystem $(SG_AUDIO)/libbs2b
Sources/Shared/AudioEffects/SGDSPLiveprog.m_CFLAGS := -isystem $(SG_AUDIO)/wdl/eel2
Sources/Shared/AutoMix/SGAutoMixDualDeck.mm_CFLAGS += -isystem $(SG_AUDIO)/signalsmith-stretch

include $(THEOS_MAKE_PATH)/tweak.mk

spotifyglass.all.tweak.variables: sg-audio
.PHONY: sg-audio
sg-audio:
	@$(MAKE) --no-print-directory -C $(SG_AUDIO) PLATFORM=ios

before-all::
	@bash ../scripts/check-layers.sh Sources
