SHELL := /bin/bash
.DELETE_ON_ERROR:
.SUFFIXES:

MACOS := 26.0
SWIFT_PIN := Apple Swift version 6.4 (swiftlang-6.4.0.34.1 clang-2100.3.34.1)
IDENTITY ?= DJDK Local Code Signing
CONFIG ?= release
ANY_SWIFT ?=
PYTHON ?= uv run --frozen --quiet python

export DEVELOPER_DIR ?= /Library/Developer/CommandLineTools
export xcrun_nocache := 1
export CLANG_MODULE_CACHE_PATH := $(CURDIR)/.build/$(CONFIG)/ModuleCache

OUT := .build/$(CONFIG)
INPUTS := .build/inputs
FRAMEWORKS := .build/whisper
VENDOR := .build/fluidaudio/Sources
TARGET := arm64-apple-macos$(MACOS)
JOBS := $(shell sysctl -n hw.ncpu)

ifeq ($(CONFIG),release)
SWIFT_MODE := -O -wmo
C_OPT := -O2
else
SWIFT_MODE := -Onone -DDEBUG -j $(JOBS)
C_OPT := -O0
endif

SWIFTC = swiftc -target $(TARGET) -swift-version 5 $(SWIFT_MODE) -DSWIFT_PACKAGE -module-cache-path $(OUT)/ModuleCache -I $(OUT) -F $(FRAMEWORKS)
WRAPPERS = -I $(VENDOR)/FastClusterWrapper/include -I $(VENDOR)/MachTaskSelfWrapper/include
LINK_FLUID = $(OUT)/FastClusterWrapper.o $(OUT)/MachTaskSelfWrapper.o -L $(OUT) -lEavesdropperCore -lFluidAudio -lc++

sources = $(shell find $(1) -name '*.swift' 2>/dev/null | sort)
CORE := $(call sources,src/swift/EavesdropperCore)
FLUID := $(call sources,$(VENDOR)/FluidAudio)
RECORDER := $(call sources,src/swift/Eavesdropper)
CALENDAR := $(call sources,src/swift/EavesdropperCalendar)
CHECKS := $(call sources,tests/swift/DetectorChecks)

VERSION := $(shell sed -n 's/^version = "\(.*\)"/\1/p' pyproject.toml | head -1)
APP := dist/Eavesdropper.app
HELPER := $(APP)/Contents/Helpers/Eavesdropper Calendar.app

.PHONY: build inputs checks toolchain clean bundle run-checks
.DEFAULT_GOAL := build

print-%:
	@echo '$($*)'

toolchain:
	@swiftc --version 2>&1 | grep -qF '$(SWIFT_PIN)' || [ -n '$(ANY_SWIFT)' ] || { echo "toolchain mismatch: want '$(SWIFT_PIN)' (ANY_SWIFT=1 to override)"; exit 1; }

inputs:
	@$(PYTHON) scripts/inputs.py

build: toolchain inputs
	@$(MAKE) --no-print-directory bundle

checks: toolchain inputs
	@$(MAKE) --no-print-directory CONFIG=debug run-checks

clean:
	rm -rf .build/release .build/debug dist

$(OUT):
	mkdir -p $(OUT)/ModuleCache

$(OUT)/FastClusterWrapper.o: $(wildcard $(VENDOR)/FastClusterWrapper/*.cpp $(VENDOR)/FastClusterWrapper/include/*) | $(OUT)
	clang++ -target $(TARGET) $(C_OPT) -c -fmodules -fmodules-cache-path=$(OUT)/ModuleCache -I $(VENDOR)/FastClusterWrapper/include $(wildcard $(VENDOR)/FastClusterWrapper/*.cpp) -o $@

$(OUT)/MachTaskSelfWrapper.o: $(wildcard $(VENDOR)/MachTaskSelfWrapper/*.c $(VENDOR)/MachTaskSelfWrapper/include/*) | $(OUT)
	clang -target $(TARGET) $(C_OPT) -c -fmodules -fmodules-cache-path=$(OUT)/ModuleCache -I $(VENDOR)/MachTaskSelfWrapper/include $(wildcard $(VENDOR)/MachTaskSelfWrapper/*.c) -o $@

$(OUT)/libEavesdropperCore.a: $(CORE) | $(OUT)
	$(SWIFTC) -module-name EavesdropperCore -parse-as-library -emit-library -static -emit-module -emit-module-path $(OUT)/EavesdropperCore.swiftmodule -o $@ $(CORE)

$(OUT)/libFluidAudio.a: $(FLUID) $(OUT)/FastClusterWrapper.o $(OUT)/MachTaskSelfWrapper.o | $(OUT)
	$(SWIFTC) -module-name FluidAudio -DDiarizer $(WRAPPERS) -parse-as-library -emit-library -static -emit-module -emit-module-path $(OUT)/FluidAudio.swiftmodule -o $@ $(FLUID)

$(OUT)/Eavesdropper: $(RECORDER) $(OUT)/libEavesdropperCore.a $(OUT)/libFluidAudio.a $(FRAMEWORKS)/.stamp
	$(SWIFTC) -module-name Eavesdropper $(WRAPPERS) $(LINK_FLUID) -framework whisper -Xlinker -rpath -Xlinker @executable_path/../Frameworks $(RECORDER) -o $@

$(OUT)/EavesdropperCalendar: $(CALENDAR) $(OUT)/libEavesdropperCore.a
	$(SWIFTC) -module-name EavesdropperCalendar -L $(OUT) -lEavesdropperCore $(CALENDAR) -o $@

$(OUT)/DetectorChecks: $(CHECKS) $(OUT)/libEavesdropperCore.a
	$(SWIFTC) -module-name DetectorChecks -L $(OUT) -lEavesdropperCore $(CHECKS) -o $@

run-checks: $(OUT)/Eavesdropper $(OUT)/EavesdropperCalendar $(OUT)/DetectorChecks
	@$(OUT)/DetectorChecks > $(OUT)/checks.log || { grep '^FAIL' $(OUT)/checks.log; exit 1; }; tail -1 $(OUT)/checks.log

bundle: $(OUT)/Eavesdropper $(OUT)/EavesdropperCalendar
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Frameworks $(APP)/Contents/Resources "$(HELPER)/Contents/MacOS"
	cp $(OUT)/Eavesdropper $(APP)/Contents/MacOS/
	cp $(OUT)/EavesdropperCalendar "$(HELPER)/Contents/MacOS/"
	ditto $(FRAMEWORKS)/whisper.framework $(APP)/Contents/Frameworks/whisper.framework
	cp -cR $(INPUTS)/DiarizerModels $(APP)/Contents/Resources/DiarizerModels
	cp -cR $(INPUTS)/WhisperModel $(APP)/Contents/Resources/WhisperModel
	cp Config/Eavesdropper-Info.plist $(APP)/Contents/Info.plist
	cp Config/Calendar-Info.plist "$(HELPER)/Contents/Info.plist"
	for plist in $(APP)/Contents/Info.plist "$(HELPER)/Contents/Info.plist"; do \
	  plutil -replace CFBundleShortVersionString -string '$(VERSION)' "$$plist"; \
	  plutil -replace CFBundleVersion -string "$$(git rev-list --count HEAD)" "$$plist"; \
	  plutil -replace LSMinimumSystemVersion -string '$(MACOS)' "$$plist"; \
	  plutil -replace EavesdropperCommit -string "$$(git rev-parse --short=12 HEAD)$$(git diff --quiet HEAD -- || echo -dirty)" "$$plist"; \
	done
	codesign --force --sign '$(IDENTITY)' --timestamp=none $(APP)/Contents/Frameworks/whisper.framework
	codesign --force --sign '$(IDENTITY)' --timestamp=none "$(HELPER)"
	codesign --force --sign '$(IDENTITY)' --timestamp=none --entitlements Config/Eavesdropper.entitlements $(APP)
	@echo "built $(APP): Eavesdropper $(VERSION)"
