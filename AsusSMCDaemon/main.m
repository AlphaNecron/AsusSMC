//
//  main.m
//  AsusSMCDaemon
//
//  Copyright © 2018-2020 Le Bao Hiep. All rights reserved.
//

#define AsusSMCEventCode 0x8102

#import <Cocoa/Cocoa.h>
#import <CoreWLAN/CoreWLAN.h>
#import <CoreServices/CoreServices.h>
#import <sys/ioctl.h>
#import <sys/socket.h>
#import <sys/kern_event.h>
#import <dlfcn.h>
#import <IOKit/hid/IOHIDManager.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#import "BezelServices.h"
#import "OSD.h"

/*
 *    kAERestart        will cause system to restart
 *    kAEShutDown       will cause system to shutdown
 *    kAEReallyLogout   will cause system to logout
 *    kAESleep          will cause system to sleep
 */
extern OSStatus MDSendAppleEventToSystemProcess(AEEventID eventToSend);

// requires IOBluetooth.framework
void IOBluetoothPreferenceSetControllerPowerState(int);
int IOBluetoothPreferenceGetControllerPowerState(void);

static void *(*_BSDoGraphicWithMeterAndTimeout)(CGDirectDisplayID arg0, BSGraphic arg1, int arg2, float v, int timeout) = NULL;

enum {
    kDaemonKeyboardBacklight = 1,
    kDaemonAirplaneMode = 2,
    kDaemonSleep = 3,
    kDaemonTouchpad = 4,
    kDaemonMicMute = 5,
    kDaemonMissionControl = 6,
};

struct AsusSMCMessage {
    int type;
    int x;
    int y;
};

const int kMaxDisplays = 16;
u_int32_t vendorID = 0;

bool _loadBezelServices() {
    // Load BezelServices framework
    void *handle = dlopen("/System/Library/PrivateFrameworks/BezelServices.framework/Versions/A/BezelServices", RTLD_GLOBAL);
    if (!handle) {
        NSLog(@"Error opening framework");
        return NO;
    } else {
        _BSDoGraphicWithMeterAndTimeout = dlsym(handle, "BSDoGraphicWithMeterAndTimeout");
        return _BSDoGraphicWithMeterAndTimeout != NULL;
    }
}

bool _loadOSDFramework() {
    return [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/OSD.framework"] load];
}

OSStatus MDSendAppleEventToSystemProcess(AEEventID eventToSendID) {
    AEAddressDesc targetDesc;
    static const ProcessSerialNumber kPSNOfSystemProcess = {0, kSystemProcess };
    AppleEvent eventReply = {typeNull, NULL};
    AppleEvent eventToSend = {typeNull, NULL};

    OSStatus status = AECreateDesc(typeProcessSerialNumber,
                                   &kPSNOfSystemProcess, sizeof(kPSNOfSystemProcess), &targetDesc);

    if (status != noErr) return status;

    status = AECreateAppleEvent(kCoreEventClass, eventToSendID,
                                &targetDesc, kAutoGenerateReturnID, kAnyTransactionID, &eventToSend);

    AEDisposeDesc(&targetDesc);

    if (status != noErr) return status;

    status = AESendMessage(&eventToSend, &eventReply,
                           kAENormalPriority, kAEDefaultTimeout);

    AEDisposeDesc(&eventToSend);
    if (status != noErr) return status;
    AEDisposeDesc(&eventReply);
    return status;
}

void showBezelServices(BSGraphic image, float filled) {
    CGDirectDisplayID currentDisplayId = [NSScreen.mainScreen.deviceDescription [@"NSScreenNumber"] unsignedIntValue];
    _BSDoGraphicWithMeterAndTimeout(currentDisplayId, image, 0x0, filled, 1);
}

void showOSD(OSDGraphic image, int filled, int total) {
    CGDirectDisplayID currentDisplayId = [NSScreen.mainScreen.deviceDescription [@"NSScreenNumber"] unsignedIntValue];
    [[NSClassFromString(@"OSDManager") sharedManager] showImage:image onDisplayID:currentDisplayId priority:OSDPriorityDefault msecUntilFade:1000 filledChiclets:filled totalChiclets:total locked:NO];
}

void showKBoardBLightStatus(int level, int max) {
    if (_BSDoGraphicWithMeterAndTimeout != NULL) {
        // El Capitan and probably older systems
        if (level)
            showBezelServices(BSGraphicKeyboardBacklightMeter, (float)level/max);
        else
            showBezelServices(BSGraphicKeyboardBacklightDisabledMeter, 0);
    } else {
        // Sierra+
        if (level)
            showOSD(OSDGraphicKeyboardBacklightMeter, level, max);
        else
            showOSD(OSDGraphicKeyboardBacklightDisabledMeter, level, max);
    }
}

void goToSleep() {
    if (_BSDoGraphicWithMeterAndTimeout != NULL) // El Capitan and probably older systems
        MDSendAppleEventToSystemProcess(kAESleep);
    else {
        // Sierra+
        CGDirectDisplayID currentDisplayId = [NSScreen.mainScreen.deviceDescription [@"NSScreenNumber"] unsignedIntValue];
        [[NSClassFromString(@"OSDManager") sharedManager] showImage:OSDGraphicSleep onDisplayID:currentDisplayId priority:OSDPriorityDefault msecUntilFade:1000];
    }
}

BOOL airplaneModeEnabled = NO, lastWifiState;
int lastBluetoothState;
void toggleAirplaneMode() {
    airplaneModeEnabled = !airplaneModeEnabled;

    CWInterface *currentInterface = [CWWiFiClient.sharedWiFiClient interface];
    NSError *err = nil;

    if (airplaneModeEnabled) {
        lastWifiState = currentInterface.powerOn;
        lastBluetoothState = IOBluetoothPreferenceGetControllerPowerState();
        [currentInterface setPower:NO error:&err];
        IOBluetoothPreferenceSetControllerPowerState(0);
    } else {
        [currentInterface setPower:lastWifiState error:&err];
        IOBluetoothPreferenceSetControllerPowerState(lastBluetoothState);
    }
}

int savedInputVolume = 75;
void toggleMicMute() {
    NSDictionary *err = nil;
    int vol = [[[NSAppleScript alloc] initWithSource:@"input volume of (get volume settings)"] executeAndReturnError:&err].int32Value;
    if (vol > 0) savedInputVolume = vol;
    NSString *src = [NSString stringWithFormat:@"set volume input volume %d", vol > 0 ? 0 : savedInputVolume];
    [[[NSAppleScript alloc] initWithSource:src] executeAndReturnError:&err];
}

void handleKextMessage(struct AsusSMCMessage message) {
    switch (message.type) {
        case kDaemonKeyboardBacklight:
            showKBoardBLightStatus(message.x, message.y);
            break;
        case kDaemonAirplaneMode:
            toggleAirplaneMode();
            break;
        case kDaemonSleep:
            goToSleep();
            break;
        case kDaemonMicMute:
            toggleMicMute();
            break;
        case kDaemonMissionControl:
            [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:@"/System/Applications/Mission Control.app"]];
            break;
    }
}

void forwardKey(uint8_t code) {
    static io_service_t asusSMC = 0;
    if (!asusSMC) asusSMC = IOServiceGetMatchingService(MACH_PORT_NULL, IOServiceMatching("AsusSMC"));
    if (!asusSMC) return;
    uint8_t wmi = code == 0x10 ? 0x20 : code == 0x20 ? 0x10 : code;
    IORegistryEntrySetCFProperty(asusSMC, CFSTR("AsusKey"), (__bridge CFNumberRef)@(wmi));
}

void onKeyReport(void *context, IOReturn result, void *sender, IOHIDReportType type, uint32_t reportID, uint8_t *report, CFIndex length) {
    if (type == kIOHIDReportTypeInput && reportID == 0x5A && length >= 2 && report[1] != 0) {
        forwardKey(report[1]);
    }
}

IOHIDManagerRef keysManager = NULL;
BOOL keysOpened = NO;
void startKeys() {
    if (keysManager) {
        IOHIDManagerUnscheduleFromRunLoop(keysManager, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
        IOHIDManagerClose(keysManager, kIOHIDOptionsTypeNone);
        CFRelease(keysManager);
    }
    keysManager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    IOHIDManagerSetDeviceMatching(keysManager, (__bridge CFDictionaryRef)@{@kIOHIDVendorIDKey: @0x0B05, @kIOHIDProductIDKey: @0x19B6});
    IOHIDManagerRegisterInputReportCallback(keysManager, onKeyReport, NULL);
    IOHIDManagerScheduleWithRunLoop(keysManager, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
    if (@available(macOS 10.15, *)) {
        if (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted) {
            IOHIDRequestAccess(kIOHIDRequestTypeListenEvent);
            keysOpened = NO;
            return;
        }
    }
    IOReturn ret = IOHIDManagerOpen(keysManager, kIOHIDOptionsTypeNone);
    NSSet *devices = CFBridgingRelease(IOHIDManagerCopyDevices(keysManager));
    keysOpened = ret == kIOReturnSuccess && devices.count > 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        printf("daemon started...\n");

        if (!_loadBezelServices()) {
            _loadOSDFramework();
        }

        // system socket
        int systemSocket = -1;

        // create system socket to receive kernel event data
        systemSocket = socket(PF_SYSTEM, SOCK_RAW, SYSPROTO_EVENT);
        if (systemSocket < 0) {
            perror("socket");
            return 1;
        }

        // struct for vendor code
        struct kev_vendor_code vendorCode = {0};

        // set vendor name string
        strncpy(vendorCode.vendor_string, "com.hieplpvip", KEV_VENDOR_CODE_MAX_STR_LEN);

        // get vendor code
        ioctl(systemSocket, SIOCGKEVVENDOR, &vendorCode);

        // struct for kernel request filtering options
        struct kev_request kevRequest = {0};

        // any class
        kevRequest.kev_class = KEV_ANY_CLASS;

        // any subclass
        kevRequest.kev_subclass = KEV_ANY_SUBCLASS;

        // tell kernel what we want to filter on
        ioctl(systemSocket, SIOCSKEVFILT, &kevRequest);

        // message from kext
        // size is cumulation of header, struct, and max length of a proc path
        static char kextMsg[KEV_MSG_HEADER_SIZE + sizeof(struct AsusSMCMessage)] = {0};

        [NSThread detachNewThreadWithBlock:^{
            while (YES) {
                ssize_t bytesReceived = recv(systemSocket, kextMsg, sizeof(kextMsg), 0);

                if (bytesReceived != sizeof(kextMsg)) continue;

                // struct for broadcast data from the kext
                struct kern_event_msg *kernEventMsg = (struct kern_event_msg *)kextMsg;

                // only care about events sent by AsusSMC
                if (AsusSMCEventCode != kernEventMsg->event_code) {
                    continue;
                }

                // typecast custom data
                // begins right after header
                struct AsusSMCMessage message = *(struct AsusSMCMessage *)&kernEventMsg->event_data[0];
                dispatch_async(dispatch_get_main_queue(), ^{
                    handleKextMessage(message);
                });
            }
        }];

        startKeys();
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ startKeys(); });
        }];
        [NSTimer scheduledTimerWithTimeInterval:10 repeats:YES block:^(NSTimer *timer) {
            if (!keysOpened) startKeys();
        }];
        [[NSRunLoop mainRunLoop] run];
    }

    return 0;
}
