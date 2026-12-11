#import <AppKit/AppKit.h>

// --- DFRFoundation (private C functions). DFRFoundation and CoreBrightness are linked weakly
// (Package.swift) and these are weak_import, so a macOS that drops either still launches
// Tinker: the Touch Bar toy stays off (`SystemModal.isAvailable`) and every other toy works.
extern void DFRElementSetControlStripPresenceForIdentifier(NSTouchBarItemIdentifier identifier, BOOL present) __attribute__((weak_import));
extern void DFRSystemModalShowsCloseBoxWhenFrontMost(BOOL shows) __attribute__((weak_import));

/// YES when both DFRFoundation functions resolved at load time.
BOOL MyDFRFunctionsAvailable(void);

// --- Private AppKit categories (these selectors live inside AppKit itself) ---
@interface NSTouchBarItem (PrivateMethods)
+ (void)addSystemTrayItem:(NSTouchBarItem *)item;
+ (void)removeSystemTrayItem:(NSTouchBarItem *)item;
@end

@interface NSTouchBar (PrivateMethods)
+ (void)presentSystemModalTouchBar:(NSTouchBar *)touchBar
                         placement:(long long)placement
          systemTrayItemIdentifier:(NSTouchBarItemIdentifier)identifier;
+ (void)minimizeSystemModalTouchBar:(NSTouchBar *)touchBar;
@end

/// Posts NX_SYSDEFINED aux-key events (media/volume) through IOHIDSystem, so macOS treats
/// them as real hardware key presses and shows the system HUD.
///
/// NOTE: sound keys work, but on Apple Silicon the BRIGHTNESS aux keys are ignored —
/// measured on macOS 26.5, a posted NX_KEYTYPE_BRIGHTNESS_DOWN changes nothing. Display
/// brightness goes through DisplayServices instead (below).
@interface MediaKeyPoster : NSObject
/// YES if the IOHIDSystem connection could be opened.
+ (BOOL)canPost;
/// keyCode is an NX_KEYTYPE_* constant from <IOKit/hidsystem/ev_keymap.h>.
+ (void)postAuxKey:(uint8_t)keyCode;
@end

// --- DisplayServices (private): the only thing that actually moves display brightness on
// Apple Silicon. weak_import so a future macOS that drops them fails a --selfcheck rather
// than refusing to launch.
extern int DisplayServicesSetBrightness(CGDirectDisplayID display, float brightness) __attribute__((weak_import));
extern int DisplayServicesGetBrightness(CGDirectDisplayID display, float *brightness) __attribute__((weak_import));

/// YES when both DisplayServices brightness symbols resolved at load time.
BOOL MyTouchBarHasBrightnessAPI(void);

/// Keyboard backlight, via the private CoreBrightness `KeyboardBrightnessClient`. The aux
/// key (NX_KEYTYPE_ILLUMINATION_*) is not reliable on Apple Silicon, so we drive the client
/// directly. Verified on macOS 26.5: get/set round-trips.
@interface MyKeyboardBrightness : NSObject
/// YES if the private KeyboardBrightnessClient class is available.
+ (BOOL)isAvailable;
/// Current level 0...1, or -1 if unavailable.
+ (float)level;
/// Sets the level 0...1. Returns NO if unavailable.
+ (BOOL)setLevel:(float)level;
@end
