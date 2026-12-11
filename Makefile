# Builds LiveContainerBackupRestore.dylib for LiveContainer (arm64, iOS 15+). No Theos needed.
#   make                  -> build/LiveContainerBackupRestore.dylib  (uses `xcrun --sdk iphoneos` when available)
#   make SDK=/path/to/iPhoneOS.sdk
#   make test             -> macOS tests of the core (scripts/test-mac.sh)

SDK ?= $(shell xcrun --sdk iphoneos --show-sdk-path 2>/dev/null)
CC ?= clang
VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo dev)
# Commit time decides whether a release is newer (Sources/LCBUpdater.m).
COMMIT_TIME ?= $(shell git log -1 --format=%ct 2>/dev/null || echo 0)
COMMIT ?= $(shell git rev-parse --short=7 HEAD 2>/dev/null)
MIN_IOS ?= 15.0

BUILD := build
OUT := $(BUILD)/LiveContainerBackupRestore.dylib

SOURCES := $(wildcard Sources/*.m) $(wildcard Sources/UI/*.m)
OBJECTS := $(patsubst %.m,$(BUILD)/obj/%.o,$(SOURCES))

CFLAGS := -target arm64-apple-ios$(MIN_IOS) -isysroot $(SDK) -fobjc-arc -fmodules -fvisibility=hidden \
          -O2 -g -Wall -Wextra -Wno-unused-parameter -Werror -DLCB_VERSION='"$(VERSION)"' -DLCB_COMMIT_TIME=$(COMMIT_TIME) -DLCB_COMMIT='"$(COMMIT)"' -ISources
LDFLAGS := -target arm64-apple-ios$(MIN_IOS) -isysroot $(SDK) -dynamiclib \
           -install_name @rpath/LiveContainerBackupRestore.dylib -framework Foundation -framework UIKit -framework Security \
           -framework UniformTypeIdentifiers -lAppleArchive -Wl,-dead_strip

.PHONY: all clean test check-sdk

all: check-sdk $(OUT)

check-sdk:
	@test -d "$(SDK)" || (echo "iPhoneOS SDK not found. Pass SDK=/path/to/iPhoneOS.sdk"; exit 1)

$(BUILD)/obj/%.o: %.m $(wildcard Sources/*.h) $(wildcard Sources/UI/*.h) Makefile
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c $< -o $@

$(OUT): $(OBJECTS)
	$(CC) $(LDFLAGS) $(OBJECTS) -o $@
	@# Ad-hoc signature; LiveContainer re-signs tweaks with its own certificate before loading.
	@if command -v codesign >/dev/null 2>&1; then codesign -f -s - $@ >/dev/null 2>&1 || true; fi
	@echo "Built $@ ($(VERSION))"

test:
	bash scripts/test-mac.sh

clean:
	rm -rf $(BUILD)
