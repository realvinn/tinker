#import "include/CPrivateTouchBar.h"
#import <IOKit/IOKitLib.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#import <IOKit/hidsystem/ev_keymap.h>

static io_connect_t get_event_driver(void) {
    static io_connect_t sEventDrvrRef = 0;
    if (!sEventDrvrRef) {
        io_iterator_t iter = 0;
        if (IOServiceGetMatchingServices(MACH_PORT_NULL,
                                         IOServiceMatching(kIOHIDSystemClass),
                                         &iter) != KERN_SUCCESS) {
            return 0;
        }
        io_service_t service = IOIteratorNext(iter);
        if (service) {
            IOServiceOpen(service, mach_task_self(), kIOHIDParamConnectType, &sEventDrvrRef);
            IOObjectRelease(service);
        }
        IOObjectRelease(iter);
    }
    return sEventDrvrRef;
}

BOOL MyDFRFunctionsAvailable(void) {
    return DFRElementSetControlStripPresenceForIdentifier != NULL
        && DFRSystemModalShowsCloseBoxWhenFrontMost != NULL;
}

BOOL MyTouchBarHasBrightnessAPI(void) {
    return DisplayServicesSetBrightness != NULL && DisplayServicesGetBrightness != NULL;
}

// Private CoreBrightness interface, declared by hand (no header ships).
@interface KeyboardBrightnessClient : NSObject
- (float)brightnessForKeyboard:(unsigned long long)keyboard;
- (BOOL)setBrightness:(float)brightness forKeyboard:(unsigned long long)keyboard;
@end

@implementation MyKeyboardBrightness

// One shared client; creating it repeatedly is wasteful and the class is stateless enough.
static id _kbClient(void) {
    static id client = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = NSClassFromString(@"KeyboardBrightnessClient");
        if (cls) client = [[cls alloc] init];
    });
    return client;
}

+ (BOOL)isAvailable {
    return _kbClient() != nil;
}

+ (float)level {
    id client = _kbClient();
    if (!client) return -1.0f;
    return [client brightnessForKeyboard:1];
}

+ (BOOL)setLevel:(float)level {
    id client = _kbClient();
    if (!client) return NO;
    if (level < 0) level = 0;
    if (level > 1) level = 1;
    return [client setBrightness:level forKeyboard:1];
}

@end

@implementation MediaKeyPoster

+ (BOOL)canPost {
    return get_event_driver() != 0;
}

+ (void)postAuxKey:(uint8_t)keyCode {
    io_connect_t driver = get_event_driver();
    if (!driver) return;

    NXEventData event;
    IOGPoint location = {0, 0};

    // Down, then up. Each is an NX_SYSDEFINED compound event tagged as an aux control button.
    for (int isUp = 0; isUp < 2; isUp++) {
        uint32_t eventInfo = keyCode << 16 | (isUp ? NX_KEYUP : NX_KEYDOWN) << 8;
        bzero(&event, sizeof(NXEventData));
        event.compound.subType = NX_SUBTYPE_AUX_CONTROL_BUTTONS;
        event.compound.misc.L[0] = eventInfo;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        IOHIDPostEvent(driver, NX_SYSDEFINED, location, &event, kNXEventDataVersion, 0, FALSE);
#pragma clang diagnostic pop
    }
}

@end
