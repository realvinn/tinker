# The bundle `make app` writes. Override it to package somewhere else without touching the usual
# build, e.g. `make app APP=/tmp/tinker-pkg/Tinker.app`.
APP = build/Tinker.app
BIN = .build/release/TinkerApp
# Sign with a stable self-signed cert ("Tinker Local" in the login keychain) rather than
# ad-hoc ("-"). Ad-hoc gives every rebuild a new code hash, so macOS treats each build as a
# different app and silently drops Accessibility/Screen-Recording grants. A stable cert keeps
# the designated requirement constant across rebuilds, so permissions are granted once and stick.
# Without that certificate in the keychain the build signs ad-hoc instead, so a first build works
# out of the box (README: "Signing"). Override with `make app CODESIGN_ID=<identity>` either way.
HAVE_TINKER_CERT := $(shell security find-identity -p codesigning 2>/dev/null | grep -q '"Tinker Local"' && echo yes)
CODESIGN_ID ?= $(if $(HAVE_TINKER_CERT),Tinker Local,-)

# Command Line Tools ship swift-testing but not on the default search/rpath.
# These flags let `swift test` find, link, and load Testing.framework + interop
# without a full Xcode install. The Swift Build backend (SwiftPM's default since
# Swift 6.4) also stopped passing the `testing` plugin folder, so `@Test` fails with
# "plugin for module 'TestingMacros' not found" unless it is named explicitly.
CLT_FW  = /Library/Developer/CommandLineTools/Library/Developer/Frameworks
CLT_LIB = /Library/Developer/CommandLineTools/Library/Developer/usr/lib
CLT_TESTING_PLUGINS = /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
TESTFLAGS = -Xswiftc -F -Xswiftc $(CLT_FW) \
            -Xswiftc -plugin-path -Xswiftc $(CLT_TESTING_PLUGINS) \
            -Xlinker -F -Xlinker $(CLT_FW) \
            -Xlinker -rpath -Xlinker $(CLT_FW) \
            -Xlinker -rpath -Xlinker $(CLT_LIB)

.PHONY: test build app run clean diagnose selfcheck lint icon cleanmode

# From the macOS 27 SDK on, SwiftUI's `@State` (and `@Entry`, `@Animatable`, `#Preview`,
# `@Previewable`, Foundation's `#Predicate`/`#Expression`/`#bundle`) are macros whose compiler
# plugins ship only with Xcode, so one use breaks every Command Line Tools build. Write
# `@StateBox` (Support/StateBox.swift) instead of `@State`. Only code is checked: a spelling after
# a `/` or `"` on its line (a comment, a string) or on a ` * ` block-comment line is ignored. A
# real use hidden that way still fails the build, just with the compiler's plugin error instead.
XCODE_MACROS = @(SwiftUI\.|SwiftUICore\.)?(State|Entry|Animatable|AnimatableIgnored|Previewable)\b|\#(Preview|Predicate|Expression|bundle)\b
# grep -n's `file:line:`, then what may precede the macro: no `/` or `"`, and no leading `*`.
LINT_CODE_PREFIX = ^[^:]+:[0-9]+:[[:space:]]*([^*/"[:space:]][^/"]*)?
# No NSLog in Sources either: on macOS 27 an NSLog line reaches the unified log only as `<private>`,
# so every one was unreadable in Console and `log show`. Log through
# `Logger(subsystem: "dev.tinker.app", category: …)` with `privacy: .public` on fields that aren't
# sensitive. Same comment and string rules as the macro check.
NSLOG_CALL = \bNSLog[[:space:]]*\(
# No tinted big glass (Sources/TinkerApp/Support/Glass.swift): the glass pipeline saturates a tint,
# so tinted window- or panel-sized glass washes the whole surface in the hue (f6daaf6).
# Tools/glass-lint.awk reads past comments and strings and flags a tinted Glass value
# (`.regular.tint(`, also split over lines) or an NSGlassEffectView `tintColor`. A knob-sized glass
# may keep its tint with a `// glass-tint-ok: <what it is>` comment on its line, or alone on the
# line above. The lint's own cases (Tools/glass-lint-cases) run first, so a broken lint fails
# loudly instead of passing everything.
GLASS_LINT = awk -f Tools/glass-lint.awk
lint:
	@if grep -rnE --include='*.swift' '$(XCODE_MACROS)' Sources Tests | grep -E '$(LINT_CODE_PREFIX)($(XCODE_MACROS))'; then \
		echo "error: the lines above use a macro whose plugin needs Xcode (use @StateBox for @State)"; \
		exit 1; \
	fi
	@if grep -rnE --include='*.swift' '$(NSLOG_CALL)' Sources | grep -E '$(LINT_CODE_PREFIX)$(NSLOG_CALL)'; then \
		echo "error: the lines above call NSLog, which macOS 27 logs as <private>; use os.Logger (subsystem dev.tinker.app) with privacy: .public"; \
		exit 1; \
	fi
	@want=$$(grep -Hn 'lint-expect: flag$$' Tools/glass-lint-cases/*.swift | cut -d: -f1,2 | sort); \
	got=$$($(GLASS_LINT) Tools/glass-lint-cases/*.swift | sed -n 's/^\([^:]*:[0-9][0-9]*\):.*/\1/p' | sort); \
	if [ "$$want" != "$$got" ]; then \
		printf 'error: Tools/glass-lint.awk misreads Tools/glass-lint-cases\nexpected:\n%s\nflagged:\n%s\n' "$$want" "$$got"; \
		exit 1; \
	fi
	@find Sources -name '*.swift' -exec $(GLASS_LINT) {} +

# Two test binaries, and both must run. TinkerCoreTests is a real testTarget that `swift test`
# picks up; TouchBarCoreTests is an executableTarget with a hand-rolled harness (Command Line
# Tools ships swift-testing but discovering a second test target is fragile without Xcode), so
# `swift test` never sees it. Running only the first silently skipped every assertion covering
# the config parser, writer, editor model, widget registry and gesture classifier.
test: lint
	swift test $(TESTFLAGS)
	swift run TouchBarCoreTests

# The swift driver links through clang with --sysroot, but clang reads the SDK version
# (SDKSettings.json) only from -isysroot or $SDKROOT, and the Swift Build backend runs it with
# neither. ld then stamps LC_BUILD_VERSION's `sdk` with the deployment target instead of 27.0,
# and AppKit/SwiftUI choose their linked-on-or-after behaviour from that field. Handing the
# link step -isysroot restores the real SDK version (check: otool -l $(BIN) | grep -A4 LC_BUILD).
SDK_PATH := $(shell xcrun --show-sdk-path)
LINK_SDK = -Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc $(SDK_PATH)

# Nested code and resources beyond the app binary, so a unit that ships more (U4b's MediaRemote
# adapter and its perl loader) only sets these. DYLIB_PRODUCTS names SwiftPM dynamic-library
# products: `make build` builds them next to TinkerApp, and `make app` copies each
# .build/release/lib<name>.dylib into Contents/Frameworks and signs it before sealing the bundle.
# EXTRA_RESOURCES are files or folders `make app` copies into Contents/Resources as they are (a
# folder keeps its name). The bundle's final `codesign --verify --deep --strict` covers both.
DYLIB_PRODUCTS ?=
EXTRA_RESOURCES ?=
NESTED_DYLIBS = $(DYLIB_PRODUCTS:%=.build/release/lib%.dylib)

build: lint
	swift build -c release --product TinkerApp $(LINK_SDK)
ifneq ($(strip $(DYLIB_PRODUCTS)),)
	for product in $(DYLIB_PRODUCTS); do \
		swift build -c release --product $$product $(LINK_SDK) || exit 1; \
	done
endif

# Clean Mode's input blocker is a separate program, `cleanmode` (CleanModeToy.swift says why),
# built from its own package. When that source is present, `make app` builds it (products stay
# under .build/cleanmode; nothing is written into the source tree) and ships it as
# Contents/Helpers/cleanmode, signed like the app with the hardened runtime. CleanModeToy tries
# that copy first. Without the source the app still builds, with a warning, and Clean Mode falls
# back to an installed copy (~/bin, /usr/local/bin, /opt/homebrew/bin) or explains what's missing.
# Point CLEANMODE_SRC=<package dir> at it (there is no default). The source is not part of this
# repository (nor of `make lint`), so what ships is whatever that folder holds at build time.
# Tinker runs it as `cleanmode <seconds|inf> --spare-pid <Tinker's pid>`: the helper freezes the
# Touch Bar's renderers (ControlStrip, NowPlayingTouchUI, any "Tinker") except that pid, because a
# frozen Tinker keeps every app its per-app audio taps control muted for the whole session. Tinker
# covers its own bar with an inert item until the helper exits. A helper without the flag ignores
# it and freezes Tinker as before; the flag landed in the helper source on 2026-09-25.
CLEANMODE_SRC ?=
CLEANMODE_SCRATCH = .build/cleanmode
HAVE_CLEANMODE = $(if $(strip $(CLEANMODE_SRC)),$(wildcard $(CLEANMODE_SRC)/Package.swift))

cleanmode:
ifneq ($(HAVE_CLEANMODE),)
	swift build -c release --package-path "$(CLEANMODE_SRC)" --scratch-path $(CLEANMODE_SCRATCH) \
		--product cleanmode $(LINK_SDK)
else
	$(warning no Clean Mode helper source (set CLEANMODE_SRC=<package dir>): Tinker.app ships without Contents/Helpers/cleanmode, and Clean Mode works only with an installed copy in ~/bin, /usr/local/bin or /opt/homebrew/bin)
endif

# The app icon. Tools/make-icon.swift draws the artwork with CoreGraphics at every icon size and
# packs Resources/AppIcon.icns itself: iconutil's packing of the 16 and 32 px images loses their
# last pixel on macOS 27 (the tool's header says how). It reads the result back through iconutil
# and fails if any pixel differs from the artwork; the read-back lands in
# $(ICON_BUILD)/AppIcon.iconset. The .icns is committed, so `make app` only copies it; run
# `make icon` after changing the artwork. A flat, full-bleed square .icns is all macOS 26+ needs:
# the system adds the Tahoe squircle, shadow and glass rim itself. (The layered .icon format would
# add dark and tinted variants, but only Xcode's actool can compile it.)
ICON_BUILD = .build/icon
icon:
	mkdir -p $(ICON_BUILD)
	swiftc -O Tools/make-icon.swift -o $(ICON_BUILD)/make-icon
	$(ICON_BUILD)/make-icon Resources/AppIcon.icns $(ICON_BUILD)

# Library validation stays on (no com.apple.security.cs.disable-library-validation): every framework
# Tinker loads is Apple's, private ones included, and platform code passes it (checked on 27.0: a
# hardened-runtime build linking DFRFoundation, CoreBrightness and DisplayServices loads without
# the key). So no non-Apple code can load into a process that holds Accessibility, Screen Recording,
# System Audio Recording and Automation grants. Nested dylibs signed with the self-signed "Tinker
# Local" certificate have no Team ID and would fail it, so only a build with DYLIB_PRODUCTS signs the
# app with a copy of the entitlements that turns it off.
ENTITLEMENTS = Resources/Tinker.entitlements
ifneq ($(strip $(DYLIB_PRODUCTS)),)
ENTITLEMENTS = .build/Tinker-nested-dylibs.entitlements
endif

# Nested code is signed before the bundle that seals it, so the helper and any nested dylibs are
# signed first; the final --verify checks the whole bundle, nested code included.
app: build cleanmode $(EXTRA_RESOURCES)
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp $(BIN) $(APP)/Contents/MacOS/Tinker
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	cp Resources/AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	cp Resources/default-items.json $(APP)/Contents/Resources/default-items.json
	cp -R Resources/icons $(APP)/Contents/Resources/icons
ifneq ($(HAVE_CLEANMODE),)
	mkdir -p $(APP)/Contents/Helpers
	cp $(CLEANMODE_SCRATCH)/release/cleanmode $(APP)/Contents/Helpers/cleanmode
	codesign --force --options runtime --identifier dev.tinker.app.cleanmode \
		--sign "$(CODESIGN_ID)" $(APP)/Contents/Helpers/cleanmode
endif
ifneq ($(strip $(NESTED_DYLIBS)),)
	mkdir -p $(APP)/Contents/Frameworks
	plutil -insert 'com\.apple\.security\.cs\.disable-library-validation' -bool YES \
		-o $(ENTITLEMENTS) Resources/Tinker.entitlements
	cp $(NESTED_DYLIBS) $(APP)/Contents/Frameworks/
	codesign --force --options runtime --sign "$(CODESIGN_ID)" \
		$(addprefix $(APP)/Contents/Frameworks/,$(notdir $(NESTED_DYLIBS)))
endif
ifneq ($(strip $(EXTRA_RESOURCES)),)
	cp -R $(EXTRA_RESOURCES) $(APP)/Contents/Resources/
endif
	codesign --force --options runtime \
		--entitlements $(ENTITLEMENTS) \
		--sign "$(CODESIGN_ID)" $(APP)
	codesign --verify --deep --strict $(APP)
	@echo "Built $(APP)$(if $(HAVE_CLEANMODE),, without the Clean Mode helper (see the warning above))"

run: app
	open $(APP)

# Both run the binary from inside the bundle: the bare build product has no bundle identity, so
# TCC judges it as a different client and every permission answer would be meaningless.
diagnose: app
	$(APP)/Contents/MacOS/Tinker --diagnose

selfcheck: app
	$(APP)/Contents/MacOS/Tinker --selfcheck

clean:
	rm -rf .build build
