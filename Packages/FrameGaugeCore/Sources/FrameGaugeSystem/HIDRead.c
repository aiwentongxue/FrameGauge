#include "FrameGaugeSystem.h"
#include <CoreFoundation/CoreFoundation.h>
#include <pthread.h>
#include <string.h>
#include <math.h>

typedef struct __IOHIDEventSystemClient *FGHIDClient;
typedef struct __IOHIDServiceClient *FGHIDService;
typedef struct __IOHIDEvent *FGHIDEvent;
extern FGHIDClient IOHIDEventSystemClientCreate(CFAllocatorRef) __attribute__((weak_import));
extern int IOHIDEventSystemClientSetMatching(FGHIDClient, CFDictionaryRef) __attribute__((weak_import));
extern CFArrayRef IOHIDEventSystemClientCopyServices(FGHIDClient) __attribute__((weak_import));
extern CFTypeRef IOHIDServiceClientCopyProperty(FGHIDService, CFStringRef) __attribute__((weak_import));
extern FGHIDEvent IOHIDServiceClientCopyEvent(FGHIDService, int64_t, int32_t, int64_t) __attribute__((weak_import));
extern double IOHIDEventGetFloatValue(FGHIDEvent, int32_t) __attribute__((weak_import));

static pthread_mutex_t hid_lock = PTHREAD_MUTEX_INITIALIZER;

int fg_hid_temperatures(FGTemperature *buffer, int capacity) {
    if (!buffer || capacity < 1 || !IOHIDEventSystemClientCreate || !IOHIDEventSystemClientSetMatching ||
        !IOHIDEventSystemClientCopyServices || !IOHIDServiceClientCopyProperty ||
        !IOHIDServiceClientCopyEvent || !IOHIDEventGetFloatValue) return -1;
    pthread_mutex_lock(&hid_lock);
    FGHIDClient client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!client) { pthread_mutex_unlock(&hid_lock); return -1; }
    int32_t page = 0xff00, usage = 5;
    CFNumberRef page_number = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &page);
    CFNumberRef usage_number = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &usage);
    const void *keys[] = {CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage")};
    const void *values[] = {page_number, usage_number};
    CFDictionaryRef match = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    IOHIDEventSystemClientSetMatching(client, match);
    CFRelease(match); CFRelease(page_number); CFRelease(usage_number);
    CFArrayRef services = IOHIDEventSystemClientCopyServices(client);
    int count = 0;
    if (services) {
        for (CFIndex index = 0; index < CFArrayGetCount(services) && count < capacity; ++index) {
            FGHIDService service = (FGHIDService)CFArrayGetValueAtIndex(services, index);
            CFTypeRef product = IOHIDServiceClientCopyProperty(service, CFSTR("Product"));
            FGHIDEvent event = IOHIDServiceClientCopyEvent(service, 15, 0, 0);
            if (product && CFGetTypeID(product) == CFStringGetTypeID() && event) {
                FGTemperature *result = &buffer[count];
                memset(result, 0, sizeof(*result));
                if (CFStringGetCString((CFStringRef)product, result->name, sizeof(result->name), kCFStringEncodingUTF8)) {
                    double value = IOHIDEventGetFloatValue(event, 15 << 16);
                    if (isfinite(value) && value >= 0 && value <= 120) {
                        result->celsius = value;
                        ++count;
                    }
                }
            }
            if (event) CFRelease(event);
            if (product) CFRelease(product);
        }
        CFRelease(services);
    }
    CFRelease(client);
    pthread_mutex_unlock(&hid_lock);
    return count;
}
