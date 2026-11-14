#include "FrameGaugeSystem.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <string.h>
#include <math.h>
#include <dlfcn.h>

typedef struct IOReportSubscriptionRef *FGIOReportSubscription;
static CFDictionaryRef (*IOReportCopyChannelsInGroup)(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
static FGIOReportSubscription (*IOReportCreateSubscription)(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
static CFDictionaryRef (*IOReportCreateSamples)(FGIOReportSubscription, CFMutableDictionaryRef, CFTypeRef);
static CFDictionaryRef (*IOReportCreateSamplesDelta)(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
static CFStringRef (*IOReportChannelGetChannelName)(CFDictionaryRef);
static int32_t (*IOReportStateGetCount)(CFDictionaryRef);
static CFStringRef (*IOReportStateGetNameForIndex)(CFDictionaryRef, int32_t);
static int64_t (*IOReportStateGetResidency)(CFDictionaryRef, int32_t);
static void *ioreport_handle;

static void load_ioreport(void) {
    if (ioreport_handle) return;
    ioreport_handle = dlopen("/System/Library/PrivateFrameworks/IOReport.framework/IOReport", RTLD_LAZY | RTLD_LOCAL);
    if (!ioreport_handle) return;
#define RESOLVE(name) name = dlsym(ioreport_handle, #name)
    RESOLVE(IOReportCopyChannelsInGroup); RESOLVE(IOReportCreateSubscription);
    RESOLVE(IOReportCreateSamples); RESOLVE(IOReportCreateSamplesDelta);
    RESOLVE(IOReportChannelGetChannelName); RESOLVE(IOReportStateGetCount);
    RESOLVE(IOReportStateGetNameForIndex); RESOLVE(IOReportStateGetResidency);
#undef RESOLVE
}

static pthread_mutex_t freq_lock = PTHREAD_MUTEX_INITIALIZER;
static CFMutableDictionaryRef freq_channels = NULL;
static FGIOReportSubscription freq_subscription = NULL;
static CFDictionaryRef freq_previous = NULL;
static uint64_t freq_previous_time = 0;
static double e_table[32], p_table[32];
static int e_count = 0, p_count = 0;

static int load_table(io_service_t service, CFStringRef key, double *table) {
    CFTypeRef property = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    if (!property || CFGetTypeID(property) != CFDataGetTypeID()) { if (property) CFRelease(property); return 0; }
    CFDataRef data = (CFDataRef)property;
    CFIndex length = CFDataGetLength(data);
    const UInt8 *bytes = CFDataGetBytePtr(data);
    int count = 0;
    for (CFIndex offset = 0; offset + 8 <= length && count < 32; offset += 8) {
        uint32_t raw = (uint32_t)bytes[offset] | ((uint32_t)bytes[offset + 1] << 8) |
            ((uint32_t)bytes[offset + 2] << 16) | ((uint32_t)bytes[offset + 3] << 24);
        double mhz = raw / 1000000.0;
        if (mhz < 100 || mhz > 8000) mhz = raw / 1000.0;
        if (mhz >= 100 && mhz <= 8000) table[count++] = mhz;
    }
    CFRelease(property);
    return count;
}

static int setup_frequency(void) {
    if (freq_subscription) return 1;
    load_ioreport();
    if (!IOReportCopyChannelsInGroup || !IOReportCreateSubscription || !IOReportCreateSamples ||
        !IOReportCreateSamplesDelta || !IOReportChannelGetChannelName || !IOReportStateGetCount ||
        !IOReportStateGetNameForIndex || !IOReportStateGetResidency) return 0;
    io_service_t pmgr = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("pmgr"));
    if (!pmgr) return 0;
    e_count = load_table(pmgr, CFSTR("voltage-states1-sram"), e_table);
    p_count = load_table(pmgr, CFSTR("voltage-states5-sram"), p_table);
    IOObjectRelease(pmgr);
    if (!e_count && !p_count) return 0;
    CFDictionaryRef channels = IOReportCopyChannelsInGroup(CFSTR("CPU Stats"), CFSTR("CPU Core Performance States"), 0, 0, 0);
    if (!channels) return 0;
    freq_channels = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, channels);
    CFRelease(channels);
    if (!freq_channels) return 0;
    CFMutableDictionaryRef extra = NULL;
    freq_subscription = IOReportCreateSubscription(NULL, freq_channels, &extra, 0, NULL);
    if (extra) CFRelease(extra);
    return freq_subscription != NULL;
}

static void accumulate(CFDictionaryRef item, const double *table, int table_count, double *weighted, double *weight) {
    int count = IOReportStateGetCount(item);
    int offset = 0;
    while (offset < count) {
        CFStringRef name = IOReportStateGetNameForIndex(item, offset);
        if (!name || (!CFEqual(name, CFSTR("IDLE")) && !CFEqual(name, CFSTR("DOWN")) && !CFEqual(name, CFSTR("OFF")))) break;
        ++offset;
    }
    if (count - offset != table_count) return;
    for (int i = 0; i < table_count; ++i) {
        int64_t residency = IOReportStateGetResidency(item, i + offset);
        if (residency > 0) {
            *weighted += table[i] * (double)residency;
            *weight += (double)residency;
        }
    }
}

int fg_cpu_frequencies(double *efficiency_mhz, double *performance_mhz, double *window_seconds) {
    if (!efficiency_mhz || !performance_mhz || !window_seconds) return -1;
    *efficiency_mhz = NAN; *performance_mhz = NAN; *window_seconds = 0;
    pthread_mutex_lock(&freq_lock);
    if (!setup_frequency()) { pthread_mutex_unlock(&freq_lock); return -1; }
    CFDictionaryRef current = IOReportCreateSamples(freq_subscription, freq_channels, NULL);
    uint64_t now = mach_absolute_time();
    if (!current) { pthread_mutex_unlock(&freq_lock); return -1; }
    if (!freq_previous) {
        freq_previous = current; freq_previous_time = now;
        pthread_mutex_unlock(&freq_lock); return 0;
    }
    CFDictionaryRef delta = IOReportCreateSamplesDelta(freq_previous, current, NULL);
    CFRelease(freq_previous);
    freq_previous = current;
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    *window_seconds = (double)(now - freq_previous_time) * base.numer / base.denom / 1e9;
    freq_previous_time = now;
    if (!delta) { pthread_mutex_unlock(&freq_lock); return -1; }
    CFArrayRef items = CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
    double ew = 0, et = 0, pw = 0, pt = 0;
    if (items && CFGetTypeID(items) == CFArrayGetTypeID()) {
        for (CFIndex i = 0; i < CFArrayGetCount(items); ++i) {
            CFDictionaryRef item = CFArrayGetValueAtIndex(items, i);
            if (!item || CFGetTypeID(item) != CFDictionaryGetTypeID()) continue;
            CFStringRef channel = IOReportChannelGetChannelName(item);
            if (!channel) continue;
            if (CFStringHasPrefix(channel, CFSTR("ECPU")) && e_count) accumulate(item, e_table, e_count, &ew, &et);
            else if (CFStringHasPrefix(channel, CFSTR("PCPU")) && p_count) accumulate(item, p_table, p_count, &pw, &pt);
        }
    }
    CFRelease(delta);
    if (et > 0) *efficiency_mhz = ew / et;
    if (pt > 0) *performance_mhz = pw / pt;
    pthread_mutex_unlock(&freq_lock);
    return (et > 0 || pt > 0) ? 1 : 0;
}
