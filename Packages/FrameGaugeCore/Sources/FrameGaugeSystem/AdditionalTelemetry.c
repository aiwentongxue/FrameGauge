#include "FrameGaugeSystem.h"
#include <IOKit/IOKitLib.h>
#include <IOKit/graphics/IOGraphicsLib.h>
#include <IOKit/storage/IOBlockStorageDriver.h>
#include <CoreFoundation/CoreFoundation.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <string.h>
#include <stdio.h>

static int number(CFDictionaryRef dictionary, CFStringRef key, int64_t *result) {
    if (!dictionary) return 0;
    CFTypeRef value = CFDictionaryGetValue(dictionary, key);
    return value && CFGetTypeID(value) == CFNumberGetTypeID() &&
        CFNumberGetValue((CFNumberRef)value, kCFNumberSInt64Type, result);
}

int fg_gpu(FGGPU *buffer, int capacity) {
    if (!buffer || capacity < 1) return -1;
    io_iterator_t iterator = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) != KERN_SUCCESS) return -1;
    int count = 0;
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != 0) {
        CFTypeRef property = IORegistryEntryCreateCFProperty(service, CFSTR("PerformanceStatistics"), kCFAllocatorDefault, 0);
        if (property && CFGetTypeID(property) == CFDictionaryGetTypeID() && count < capacity) {
            FGGPU *gpu = &buffer[count];
            memset(gpu, 0, sizeof(*gpu));
            uint64_t registry_id = 0;
            IORegistryEntryGetRegistryEntryID(service, &registry_id);
            snprintf(gpu->name, sizeof(gpu->name), "IOAccelerator #%llu", (unsigned long long)registry_id);
            int64_t value;
            CFDictionaryRef stats = (CFDictionaryRef)property;
            if (number(stats, CFSTR("Device Utilization %"), &value) || number(stats, CFSTR("GPU Activity(%)"), &value)) {
                gpu->has_utilization = 1; gpu->utilization = (int)value;
            }
            if (number(stats, CFSTR("Renderer Utilization %"), &value)) { gpu->has_renderer = 1; gpu->renderer = (int)value; }
            if (number(stats, CFSTR("Tiler Utilization %"), &value)) { gpu->has_tiler = 1; gpu->tiler = (int)value; }
            if (number(stats, CFSTR("In use system memory"), &value) && value >= 0) {
                gpu->has_driver_memory = 1; gpu->driver_memory = (uint64_t)value;
            }
            if (number(stats, CFSTR("Core Clock(MHz)"), &value) && value > 0 && value < 10000) {
                gpu->has_clock = 1; gpu->clock_mhz = (int)value;
            }
            ++count;
        }
        if (property) CFRelease(property);
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
    return count;
}

int fg_network_interfaces(FGNetworkInterface *buffer, int capacity) {
    if (!buffer || capacity < 1) return -1;
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) return -1;
    int count = 0;
    for (struct ifaddrs *item = list; item; item = item->ifa_next) {
        if (!item->ifa_addr || item->ifa_addr->sa_family != AF_LINK || !item->ifa_data ||
            !(item->ifa_flags & IFF_UP) || (item->ifa_flags & IFF_LOOPBACK)) continue;
        if (count >= capacity) break;
        FGNetworkInterface *result = &buffer[count++];
        memset(result, 0, sizeof(*result));
        strlcpy(result->name, item->ifa_name, sizeof(result->name));
        struct if_data *data = (struct if_data *)item->ifa_data;
        result->received = data->ifi_ibytes;
        result->sent = data->ifi_obytes;
    }
    freeifaddrs(list);
    return count;
}

int fg_disks(FGDisk *buffer, int capacity) {
    if (!buffer || capacity < 1) return -1;
    io_iterator_t iterator = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) != KERN_SUCCESS) return -1;
    int count = 0;
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != 0) {
        CFTypeRef property = IORegistryEntryCreateCFProperty(service, CFSTR(kIOBlockStorageDriverStatisticsKey), kCFAllocatorDefault, 0);
        if (property && CFGetTypeID(property) == CFDictionaryGetTypeID() && count < capacity) {
            FGDisk *result = &buffer[count];
            memset(result, 0, sizeof(*result));
            IORegistryEntryGetRegistryEntryID(service, &result->registry_id);
            IORegistryEntryGetName(service, result->name);
            int64_t value;
            if (number((CFDictionaryRef)property, CFSTR(kIOBlockStorageDriverStatisticsBytesReadKey), &value) && value >= 0) {
                result->has_read = 1; result->read_bytes = (uint64_t)value;
            }
            if (number((CFDictionaryRef)property, CFSTR(kIOBlockStorageDriverStatisticsBytesWrittenKey), &value) && value >= 0) {
                result->has_write = 1; result->write_bytes = (uint64_t)value;
            }
            ++count;
        }
        if (property) CFRelease(property);
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
    return count;
}
