// Sets the iPhone Duo simulator's hinge angle or orientation, so CI can screenshot the inner screen.
//
// simctl has no fold command. The simulator applies its hinge and orientation from a vendor-defined
// HID event (usage page 0xFF61, usage 0x5B) whose payload names the control and its value, the same
// event Device Hub's hinge slider sends. This helper runs inside the simulator:
//
//   xcrun -sdk iphonesimulator clang -arch arm64 -fobjc-arc -framework Foundation -framework IOKit \
//       duo_posture.m -o duo_posture && codesign -f -s - duo_posture
//   xcrun simctl spawn <udid> /path/to/duo_posture hinge 180        # open flat: inner screen
//   xcrun simctl spawn <udid> /path/to/duo_posture hinge 0 180 1.0  # open gradually over a second
//   xcrun simctl spawn <udid> /path/to/duo_posture orient portrait  # portrait | landscape-left | landscape-right
//
// Private interfaces: expect this to need changes with a new Xcode.
#import <Foundation/Foundation.h>
#include <mach/mach_time.h>
#include <unistd.h>

typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;

extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreateWithType(CFAllocatorRef allocator, int type, CFDictionaryRef properties);
extern IOHIDEventRef IOHIDEventCreateVendorDefinedEvent(CFAllocatorRef allocator, uint64_t timeStamp, uint32_t usagePage,
                                                        uint32_t usage, uint32_t version, const uint8_t *data, CFIndex length,
                                                        uint32_t options);
extern void IOHIDEventSystemClientDispatchEvent(IOHIDEventSystemClientRef client, IOHIDEventRef event);
extern CFDataRef IOCFSerialize(CFTypeRef object, CFOptionFlags options);

static const uint32_t kUsagePage = 0xFF61;
static const uint32_t kUsage = 0x5B;
static const int kClientTypeSimple = 4;
static const CFOptionFlags kSerializeBinary = 1;

static void dispatch(IOHIDEventSystemClientRef client, NSString *source, NSString *type, id value) {
    // Runtimes have used either provider name; sending both is harmless.
    for (NSString *provider in @[ @"com.apple.Virtualization.VirtualMachines", @"com.apple.Virtualization" ]) {
        NSDictionary *payload = @{ @"provider": provider, @"source": source, @"type": type, @"value": value };
        CFDataRef data = IOCFSerialize((__bridge CFTypeRef)payload, kSerializeBinary);
        if (!data) continue;
        IOHIDEventRef event = IOHIDEventCreateVendorDefinedEvent(NULL, mach_absolute_time(), kUsagePage, kUsage, 0,
                                                                 CFDataGetBytePtr(data), CFDataGetLength(data), 0);
        if (event) {
            IOHIDEventSystemClientDispatchEvent(client, event);
            CFRelease(event);
        }
        CFRelease(data);
    }
}

static double clampAngle(double degrees) { return MAX(0, MIN(180, degrees)); }

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 3) {
            fprintf(stderr, "usage: duo_posture hinge <degrees> | hinge <from> <to> <seconds> | orient <name>\n");
            return 64;
        }
        IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreateWithType(NULL, kClientTypeSimple, NULL);
        if (!client) {
            fprintf(stderr, "duo_posture: no HID event client\n");
            return 1;
        }
        NSString *command = @(argv[1]);
        if ([command isEqualToString:@"hinge"] && argc >= 5) {
            double from = clampAngle(atof(argv[2])), to = clampAngle(atof(argv[3])), seconds = MAX(0.1, atof(argv[4]));
            int steps = MAX(1, (int)(seconds * 60));
            for (int i = 1; i <= steps; i++) {
                double t = (double)i / steps;
                double eased = t * t * (3 - 2 * t);
                dispatch(client, @"hinge-slider-control", @"range", @(from + (to - from) * eased));
                usleep((useconds_t)(1e6 / 60));
            }
        } else if ([command isEqualToString:@"hinge"]) {
            dispatch(client, @"hinge-slider-control", @"range", @(clampAngle(atof(argv[2]))));
        } else if ([command isEqualToString:@"orient"]) {
            dispatch(client, @"orientation-picker-control", @"enum", @(argv[2]));
        } else {
            fprintf(stderr, "duo_posture: unknown command %s\n", argv[1]);
            return 64;
        }
        usleep(200000);
        printf("duo_posture: %s %s done\n", argv[1], argv[2]);
    }
    return 0;
}
