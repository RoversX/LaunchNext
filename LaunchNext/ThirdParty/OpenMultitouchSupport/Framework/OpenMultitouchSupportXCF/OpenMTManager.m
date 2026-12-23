//
//  OpenMTManager.m
//  OpenMultitouchSupport
//
//  Created by Takuto Nakamura on 2019/07/11.
//  Copyright © 2019 Takuto Nakamura. All rights reserved.
//

#import <Cocoa/Cocoa.h>
#import <IOKit/IOKitLib.h>

#import "OpenMTManagerInternal.h"
#import "OpenMTListenerInternal.h"
#import "OpenMTTouchInternal.h"
#import "OpenMTEventInternal.h"
#import "OpenMTInternal.h"

@implementation OpenMTDeviceInfo

- (instancetype)initWithDeviceRef:(MTDeviceRef)deviceRef {
    if (self = [super init]) {
        // Get device ID
        uint64_t deviceID;
        OSStatus err = MTDeviceGetDeviceID(deviceRef, &deviceID);
        if (!err) {
            _deviceID = [NSString stringWithFormat:@"%llu", deviceID];
        } else {
            _deviceID = @"Unknown";
        }
        // Determine if built-in
        _isBuiltIn = MTDeviceIsBuiltIn ? MTDeviceIsBuiltIn(deviceRef) : YES;
        // Get family ID for precise device identification
        int familyID = 0;
        MTDeviceGetFamilyID(deviceRef, &familyID);
        _familyID = familyID;

        int width = 0, height = 0;
        MTDeviceGetSensorSurfaceDimensions(deviceRef, &width, &height);
        _sensorSurfaceWidth = width;
        _sensorSurfaceHeight = height;

        // Some sensors report larger units (e.g. 23212 x 810). Preserve
        // the existing small-height check and account for the aspect ratio.
        BOOL looksLikeTouchBar = width > 1000 && (height < 100 || width > 10.0 * height);
        BOOL looksLikeTrackpad = width > height && width > 50 && height > 20 && !looksLikeTouchBar;

        // Determine device name based on family ID mapping.
        if (familyID == 98 || familyID == 99 || familyID == 100) {
            // Built-in trackpad (older models)
            _deviceName = @"MacBook Trackpad";
            _isTrackpad = YES;
        } else if (familyID == 101) {
            // Retina MacBook Pro trackpad
            _deviceName = @"MacBook Trackpad";
            _isTrackpad = YES;
        } else if (familyID == 102) {
            // Retina MacBook with Force Touch trackpad (2015)
            _deviceName = @"MacBook Trackpad";
            _isTrackpad = YES;
        } else if (familyID == 103) {
            // Retina MacBook Pro 13" with Force Touch trackpad (2015)
            _deviceName = @"MacBook Trackpad";
            _isTrackpad = YES;
        } else if (familyID == 104) {
            // MacBook trackpad variant
            _deviceName = @"MacBook Trackpad";
            _isTrackpad = YES;
        } else if (familyID == 105) {
            // Some MacBook trackpads report family 105; only treat it as
            // Touch Bar when the sensor shape clearly matches one.
            if (looksLikeTouchBar) {
                _deviceName = @"Touch Bar";
                _isTrackpad = NO;
            } else {
                _deviceName = @"MacBook Trackpad";
                _isTrackpad = YES;
            }
        } else if (familyID == 108 || familyID == 109 ||
                   (familyID == 113 && MTDeviceIsBuiltIn && _isBuiltIn && looksLikeTrackpad)) {
            // Family 113 is shared with Magic Mouse. Require a confirmed
            // built-in sensor and trackpad geometry before overriding it.
            _deviceName = @"MacBook Trackpad";
            _isTrackpad = YES;
        } else if (familyID == 112 || familyID == 113) {
            // Magic Mouse & Magic Mouse 2/3
            _deviceName = @"Magic Mouse";
            _isTrackpad = NO;
        } else if (familyID == 128 || familyID == 129 || familyID == 130) {
            // Magic Trackpad, Magic Trackpad 2, Magic Trackpad 3
            _deviceName = @"Magic Trackpad";
            _isTrackpad = YES;
        } else {
            // Unknown device - use dimensions to make an educated guess
            // Heuristic: trackpads are typically wider than tall and have reasonable dimensions
            // Touch Bar is very wide and narrow.
            // Regular trackpads are usually wider than tall but not extremely so
            if (looksLikeTouchBar) {
                _deviceName = [NSString stringWithFormat:@"Unknown Touch Bar (FamilyID: %d)", familyID];
                _isTrackpad = NO;
            } else if (looksLikeTrackpad) {
                // Likely a trackpad: wider than tall, reasonable dimensions
                _deviceName = [NSString stringWithFormat:@"Unknown Trackpad (FamilyID: %d)", familyID];
                _isTrackpad = YES;
            } else {
                // Probably not a trackpad
                _deviceName = [NSString stringWithFormat:@"Unknown Device (FamilyID: %d)", familyID];
                _isTrackpad = NO;
            }
        }
    }
    return self;
}

@end

@interface OpenMTManager()

@property (strong, readwrite) NSMutableArray *listeners;
@property (assign, readwrite) MTDeviceRef device;
@property (strong, readwrite) NSMutableDictionary<NSString *, NSValue *> *activeDevicesByID;
@property (strong, readwrite) NSArray<OpenMTDeviceInfo *> *availableDeviceInfos;
@property (strong, readwrite) NSArray<OpenMTDeviceInfo *> *selectedDeviceInfos;
@property (strong, readwrite) OpenMTDeviceInfo *currentDeviceInfo;

@end

@implementation OpenMTManager

+ (BOOL)systemSupportsMultitouch {
    return MTDeviceIsAvailable();
}

+ (OpenMTManager *)sharedManager {
    static OpenMTManager *sharedManager = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedManager = self.new;
    });
    return sharedManager;
}

- (instancetype)init {
    if (self = [super init]) {
        self.listeners = NSMutableArray.new;
        self.activeDevicesByID = NSMutableDictionary.new;
        [self enumerateDevices];
        
        [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(willSleep:) name:NSWorkspaceWillSleepNotification object:nil];
        [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(didWakeUp:) name:NSWorkspaceDidWakeNotification object:nil];
    }
    return self;
}


- (void)enumerateDevices {
    NSArray<NSString *> *previousSelectedIDs = nil;
    if (self.selectedDeviceInfos != nil) {
        previousSelectedIDs = [self.selectedDeviceInfos valueForKey:@"deviceID"];
    }

    NSMutableArray<OpenMTDeviceInfo *> *devices = [NSMutableArray array];
    
    if (MTDeviceCreateList) {
        CFArrayRef deviceList = MTDeviceCreateList();
        if (deviceList) {
            CFIndex count = CFArrayGetCount(deviceList);
            for (CFIndex i = 0; i < count; i++) {
                MTDeviceRef deviceRef = (MTDeviceRef)CFArrayGetValueAtIndex(deviceList, i);
                // No need to retain deviceRef for device info objects
                OpenMTDeviceInfo *deviceInfo = [[OpenMTDeviceInfo alloc] initWithDeviceRef:deviceRef];
                [devices addObject:deviceInfo];
            }
            CFRelease(deviceList);
        }
    }
    
    // Fallback to default device if no devices found
    if (devices.count == 0 && MTDeviceIsAvailable()) {
        MTDeviceRef defaultDevice = MTDeviceCreateDefault();
        if (defaultDevice) {
            OpenMTDeviceInfo *deviceInfo = [[OpenMTDeviceInfo alloc] initWithDeviceRef:defaultDevice];
            [devices addObject:deviceInfo];
            // Don't release defaultDevice here since we store the reference
        }
    }
    
    self.availableDeviceInfos = [devices copy];
    if (previousSelectedIDs == nil) {
        if (devices.count > 0) {
            self.selectedDeviceInfos = @[devices[0]];
            self.currentDeviceInfo = devices[0];
        } else {
            self.selectedDeviceInfos = @[];
            self.currentDeviceInfo = nil;
        }
        return;
    }

    NSMutableArray<OpenMTDeviceInfo *> *resolvedSelection = [NSMutableArray array];
    for (NSString *deviceID in previousSelectedIDs) {
        OpenMTDeviceInfo *match = [self deviceInfoForDeviceID:deviceID];
        if (match) {
            [resolvedSelection addObject:match];
        }
    }
    self.selectedDeviceInfos = [resolvedSelection copy];
    self.currentDeviceInfo = self.selectedDeviceInfos.firstObject;
}

- (OpenMTDeviceInfo *)deviceInfoForDeviceID:(NSString *)deviceID {
    for (OpenMTDeviceInfo *deviceInfo in self.availableDeviceInfos) {
        if ([deviceInfo.deviceID isEqualToString:deviceID]) {
            return deviceInfo;
        }
    }
    return nil;
}

- (MTDeviceRef)createDeviceRefForDeviceID:(NSString *)deviceID {
    if (deviceID.length == 0) {
        return NULL;
    }

    MTDeviceRef foundDevice = NULL;
    if (MTDeviceCreateList) {
        CFArrayRef deviceList = MTDeviceCreateList();
        if (deviceList) {
            CFIndex count = CFArrayGetCount(deviceList);
            for (CFIndex i = 0; i < count; i++) {
                MTDeviceRef deviceRef = (MTDeviceRef)CFArrayGetValueAtIndex(deviceList, i);
                uint64_t rawDeviceID = 0;
                OSStatus err = MTDeviceGetDeviceID(deviceRef, &rawDeviceID);
                if (!err) {
                    NSString *resolvedID = [NSString stringWithFormat:@"%llu", rawDeviceID];
                    if ([resolvedID isEqualToString:deviceID]) {
                        foundDevice = deviceRef;
                        CFRetain(foundDevice);
                        break;
                    }
                }
            }
            CFRelease(deviceList);
        }
    }

    if (!foundDevice && MTDeviceIsAvailable()) {
        MTDeviceRef defaultDevice = MTDeviceCreateDefault();
        if (defaultDevice) {
            uint64_t rawDeviceID = 0;
            OSStatus err = MTDeviceGetDeviceID(defaultDevice, &rawDeviceID);
            if (!err) {
                NSString *resolvedID = [NSString stringWithFormat:@"%llu", rawDeviceID];
                if ([resolvedID isEqualToString:deviceID]) {
                    foundDevice = defaultDevice;
                } else {
                    MTDeviceRelease(defaultDevice);
                    defaultDevice = NULL;
                }
            } else {
                MTDeviceRelease(defaultDevice);
                defaultDevice = NULL;
            }
        }
    }

    return foundDevice;
}

- (void)makeDevice {
    MTDeviceRef foundDevice = [self createDeviceRefForDeviceID:self.currentDeviceInfo.deviceID];

    if (self.device && self.activeDevicesByID.count == 0) {
        MTDeviceRelease(self.device);
        self.device = NULL;
    }

    self.device = foundDevice;
    if (self.device) {
        /*
        uuid_t guid;
        OSStatus err = MTDeviceGetGUID(self.device, &guid);
        if (!err) {
            uuid_string_t val;
            uuid_unparse(guid, val);
            NSLog(@"GUID: %s", val);
        }
        int type;
        err = MTDeviceGetDriverType(self.device, &type);
        if (!err) NSLog(@"Driver Type: %d", type);
        uint64_t deviceID;
        err = MTDeviceGetDeviceID(self.device, &deviceID);
        if (!err) NSLog(@"DeviceID: %llu", deviceID);
        int familyID;
        err = MTDeviceGetFamilyID(self.device, &familyID);
        if (!err) NSLog(@"FamilyID: %d", familyID);
        int width, height;
        err = MTDeviceGetSensorSurfaceDimensions(self.device, &width, &height);
        if (!err) NSLog(@"Surface Dimensions: %d x %d ", width, height);
        int rows, cols;
        err = MTDeviceGetSensorDimensions(self.device, &rows, &cols);
        if (!err) NSLog(@"Dimensions: %d x %d ", rows, cols);
        bool isOpaque = MTDeviceIsOpaqueSurface(self.device);
        NSLog(isOpaque ? @"Opaque: true" : @"Opaque: false");
         */
        // MTPrintImageRegionDescriptors(self.device); work
    }
}

//- (void)handlePathEvent:(OpenMTTouch *)touch {
//    NSLog(@"%@", touch.description);
//}

- (void)handleMultitouchEvent:(OpenMTEvent *)event {
    for (int i = 0; i < (int)self.listeners.count; i++) {
        OpenMTListener *listener = self.listeners[i];
        if (listener.dead) {
            [self removeListener:listener];
            continue;
        }
        if (!listener.listening) {
            continue;
        }
        dispatchResponse(^{
            [listener listenToEvent:event];
        });
    }
}

- (void)startHandlingMultitouchEvents {
    if (self.activeDevicesByID.count > 0) {
        [self stopHandlingMultitouchEvents];
    }

    NSMutableDictionary<NSString *, NSValue *> *activeDevices = [NSMutableDictionary dictionary];
    MTDeviceRef primaryDevice = NULL;

    for (OpenMTDeviceInfo *deviceInfo in self.selectedDeviceInfos) {
        MTDeviceRef deviceRef = [self createDeviceRefForDeviceID:deviceInfo.deviceID];
        if (!deviceRef) {
            continue;
        }
        @try {
            MTRegisterContactFrameCallback(deviceRef, contactEventHandler);
            MTDeviceStart(deviceRef, 0);
            activeDevices[deviceInfo.deviceID] = [NSValue valueWithPointer:deviceRef];
            if (!primaryDevice) {
                primaryDevice = deviceRef;
            }
        } @catch (NSException *exception) {
            MTDeviceRelease(deviceRef);
        }
    }

    self.activeDevicesByID = activeDevices;
    self.device = primaryDevice;

    if (self.device == NULL && self.currentDeviceInfo) {
        [self makeDevice];
    }
}

- (void)stopHandlingMultitouchEvents {
    for (NSValue *boxedDevice in self.activeDevicesByID.allValues) {
        MTDeviceRef deviceRef = (MTDeviceRef)boxedDevice.pointerValue;
        if (!deviceRef) {
            continue;
        }
        @try {
            if (MTDeviceIsRunning(deviceRef)) {
                MTUnregisterContactFrameCallback(deviceRef, contactEventHandler);
                MTDeviceStop(deviceRef);
            }
            MTDeviceRelease(deviceRef);
        } @catch (NSException *exception) {
            NSLog(@"Failed Stop Handling Multitouch Events");
        }
    }
    self.activeDevicesByID = NSMutableDictionary.new;
    self.device = NULL;
}

- (void)willSleep:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self stopHandlingMultitouchEvents];
    });
}

- (void)didWakeUp:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self startHandlingMultitouchEvents];
    });
}

// Public Functions
- (NSArray<OpenMTDeviceInfo *> *)availableDevices {
    return self.availableDeviceInfos;
}

- (void)refreshDevices {
    dispatchSync(dispatch_get_main_queue(), ^{
        BOOL wasRunning = self.activeDevicesByID.count > 0;
        if (wasRunning) {
            [self stopHandlingMultitouchEvents];
        }
        [self enumerateDevices];
        if (wasRunning && self.listeners.count > 0 && self.selectedDeviceInfos.count > 0) {
            [self startHandlingMultitouchEvents];
        }
    });
}

- (BOOL)selectDevice:(OpenMTDeviceInfo *)deviceInfo {
    return [self selectDevices:deviceInfo ? @[deviceInfo] : @[]];
}

- (BOOL)selectDevices:(NSArray<OpenMTDeviceInfo *> *)deviceInfos {
    __block BOOL didApply = NO;
    dispatchSync(dispatch_get_main_queue(), ^{
        NSMutableArray<OpenMTDeviceInfo *> *resolvedDevices = [NSMutableArray array];
        for (OpenMTDeviceInfo *deviceInfo in deviceInfos) {
            OpenMTDeviceInfo *resolved = [self deviceInfoForDeviceID:deviceInfo.deviceID];
            if (resolved) {
                [resolvedDevices addObject:resolved];
            }
        }

        BOOL wasRunning = self.activeDevicesByID.count > 0;
        if (wasRunning) {
            [self stopHandlingMultitouchEvents];
        }

        self.selectedDeviceInfos = [resolvedDevices copy];
        self.currentDeviceInfo = self.selectedDeviceInfos.firstObject;

        if (wasRunning && self.listeners.count > 0 && self.selectedDeviceInfos.count > 0) {
            [self startHandlingMultitouchEvents];
        }

        didApply = YES;
    });
    return didApply;
}

- (NSArray<OpenMTDeviceInfo *> *)selectedDevices {
    return self.selectedDeviceInfos ?: @[];
}

- (OpenMTDeviceInfo *)currentDevice {
    return self.currentDeviceInfo;
}

- (OpenMTListener *)addListenerWithTarget:(id)target selector:(SEL)selector {
    __block OpenMTListener *listener = nil;
    dispatchSync(dispatch_get_main_queue(), ^{
        if (!self.class.systemSupportsMultitouch) { return; }
        listener = [[OpenMTListener alloc] initWithTarget:target selector:selector];
        if (self.listeners.count == 0) {
            [self startHandlingMultitouchEvents];
        }
        [self.listeners addObject:listener];
    });
    return listener;
}

- (void)removeListener:(OpenMTListener *)listener {
    dispatchSync(dispatch_get_main_queue(), ^{
        [self.listeners removeObject:listener];
        if (self.listeners.count == 0) {
            [self stopHandlingMultitouchEvents];
        }
    });
}

- (BOOL)isHapticEnabled {
    if (!self.device) {
        [self makeDevice];
    }
    if (!self.device) {
        return NO;
    }
    
    MTActuatorRef actuator = MTDeviceGetMTActuator(self.device);
    if (!actuator) {
        return NO;
    }
    
    return MTActuatorGetSystemActuationsEnabled(actuator);
}

- (BOOL)setHapticEnabled:(BOOL)enabled {
    if (!self.device) {
        [self makeDevice];
    }
    if (!self.device) {
        return NO;
    }
    
    MTActuatorRef actuator = MTDeviceGetMTActuator(self.device);
    if (!actuator) {
        return NO;
    }
    
    OSStatus result = MTActuatorSetSystemActuationsEnabled(actuator, enabled);
    return result == noErr;
}

- (UInt64)findBuiltInTrackpadDeviceID {
    // Use IOKit to find the built-in trackpad (HapticKey approach)
    io_iterator_t iterator = IO_OBJECT_NULL;
    const CFMutableDictionaryRef matchingRef = IOServiceMatching("AppleMultitouchDevice");
    const kern_return_t result = IOServiceGetMatchingServices(kIOMainPortDefault, matchingRef, &iterator);
    
    if (result != KERN_SUCCESS) {
        NSLog(@"❌ Failed to get matching services: 0x%x", result);
        return 0;
    }
    
    UInt64 foundDeviceID = 0;
    io_service_t service = IO_OBJECT_NULL;
    
    while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        CFMutableDictionaryRef propertiesRef = NULL;
        const kern_return_t propResult = IORegistryEntryCreateCFProperties(service, &propertiesRef, CFAllocatorGetDefault(), 0);
        
        if (propResult != KERN_SUCCESS) {
            IOObjectRelease(service);
            continue;
        }
        
        NSDictionary *properties = (__bridge_transfer NSDictionary *)propertiesRef;
        NSLog(@"🔍 Found multitouch device: %@", properties[@"Product"]);
        
        // Look for actuation-supported, built-in device (trackpad)
        NSNumber *actuationSupported = properties[@"ActuationSupported"];
        NSNumber *mtBuiltIn = properties[@"MT Built-In"];
        
        if (actuationSupported.boolValue && mtBuiltIn.boolValue) {
            NSNumber *multitouchID = properties[@"Multitouch ID"];
            foundDeviceID = multitouchID.unsignedLongLongValue;
            NSLog(@"✅ Found built-in trackpad: %@ (ID: 0x%llx)", properties[@"Product"], foundDeviceID);
            IOObjectRelease(service);
            break;
        } else {
            NSLog(@"⏭️ Skipping device %@ (ActuationSupported: %@, Built-In: %@)", 
                  properties[@"Product"], actuationSupported, mtBuiltIn);
        }
        
        IOObjectRelease(service);
    }
    
    IOObjectRelease(iterator);
    return foundDeviceID;
}
// actuation IDs range from 1-6 going weakest to strongest
// unknown 2 controls the sharpness. Test: activation id 1 with unknown2=10
// unknown 3 is used as onset/offset in other cases. onset=0 offset=2. Can be negative
- (BOOL)triggerRawHaptic:(SInt32)actuationID unknown1:(UInt32)unknown1 unknown2:(Float32)unknown2 unknown3:(Float32)unknown3 {
    NSLog(@"🔧 Raw haptic trigger - ID: %d, unknown1: %u, unknown2: %f, unknown3: %f", actuationID, unknown1, unknown2, unknown3);
    
    // Find the built-in trackpad device using IOKit (HapticKey approach)
    UInt64 multitouchDeviceID = [self findBuiltInTrackpadDeviceID];
    if (multitouchDeviceID == 0) {
        NSLog(@"❌ Failed to find built-in trackpad device");
        return NO;
    }
    
    // Create actuator from device ID (HapticKey approach)
    CFTypeRef actuatorRef = MTActuatorCreateFromDeviceID(multitouchDeviceID);
    if (!actuatorRef) {
        NSLog(@"❌ Failed to create MTActuator from device ID");
        return NO;
    }
    
    // Open the actuator (HapticKey approach)
    IOReturn openResult = MTActuatorOpen(actuatorRef);
    if (openResult != kIOReturnSuccess) {
        NSLog(@"❌ Failed to open MTActuator: 0x%x", openResult);
        CFRelease(actuatorRef);
        return NO;
    }
    
    // Single actuate call with raw parameters
    NSLog(@"🎯 Actuating with raw parameters");
    IOReturn result = MTActuatorActuate(actuatorRef, actuationID, unknown1, unknown2, unknown3);
    NSLog(@"🎯 Actuate result: 0x%x (0 = success)", result);
    
    // Close and release
    MTActuatorClose(actuatorRef);
    CFRelease(actuatorRef);
    
    BOOL success = (result == kIOReturnSuccess);
    NSLog(@"🎯 Raw haptic result: %s", success ? "SUCCESS" : "FAILED");
    return success;
}
// Utility Tools C Language
static void dispatchSync(dispatch_queue_t queue, dispatch_block_t block) {
    if (!strcmp(dispatch_queue_get_label(queue), dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL))) {
        block();
        return;
    }
    dispatch_sync(queue, block);
}

static void dispatchResponse(dispatch_block_t block) {
    static dispatch_queue_t responseQueue = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        responseQueue = dispatch_queue_create("com.kyome.openmt", DISPATCH_QUEUE_SERIAL);
    });
    dispatch_sync(responseQueue, block);
}

static void contactEventHandler(MTDeviceRef eventDevice, MTTouch eventTouches[], int numTouches, double timestamp, int frame) {
    NSMutableArray *touches = [NSMutableArray array];
    
    for (int i = 0; i < numTouches; i++) {
        OpenMTTouch *touch = [[OpenMTTouch alloc] initWithMTTouch:&eventTouches[i]];
        [touches addObject:touch];
    }
    
    OpenMTEvent *event = OpenMTEvent.new;
    event.touches = touches;
    uint64_t rawDeviceID = 0;
    OSStatus deviceIDStatus = MTDeviceGetDeviceID(eventDevice, &rawDeviceID);
    if (!deviceIDStatus) {
        event.deviceIdentifier = [NSString stringWithFormat:@"%llu", rawDeviceID];
        event.deviceID = (int)rawDeviceID;
    } else {
        event.deviceIdentifier = [NSString stringWithFormat:@"%p", eventDevice];
        event.deviceID = 0;
    }
    event.frameID = frame;
    event.timestamp = timestamp;
    
    [OpenMTManager.sharedManager handleMultitouchEvent:event];
}

@end
