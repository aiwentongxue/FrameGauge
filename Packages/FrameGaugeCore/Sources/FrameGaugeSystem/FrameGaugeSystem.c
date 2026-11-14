#include "FrameGaugeSystem.h"
#include <mach/mach.h>
#include <mach/host_info.h>
#include <mach/processor_info.h>
#include <mach/mach_time.h>
#include <libproc.h>
#include <sys/sysctl.h>
#include <sys/errno.h>
#include <string.h>
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>

int fg_cpu_ticks(FGCPUTicks *buffer, int capacity) {
    natural_t count = 0;
    processor_info_array_t info = NULL;
    mach_msg_type_number_t infoCount = 0;
    kern_return_t result = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount);
    if (result != KERN_SUCCESS) return -1;
    int copied = (int)count < capacity ? (int)count : capacity;
    for (int i = 0; i < copied; i++) {
        buffer[i].user = (uint32_t)info[i * CPU_STATE_MAX + CPU_STATE_USER];
        buffer[i].system = (uint32_t)info[i * CPU_STATE_MAX + CPU_STATE_SYSTEM];
        buffer[i].nice = (uint32_t)info[i * CPU_STATE_MAX + CPU_STATE_NICE];
        buffer[i].idle = (uint32_t)info[i * CPU_STATE_MAX + CPU_STATE_IDLE];
    }
    vm_deallocate(mach_task_self(), (vm_address_t)info, infoCount * sizeof(integer_t));
    return copied;
}

int fg_memory(FGMemory *out) {
    memset(out, 0, sizeof(*out));
    uint64_t physical = 0;
    size_t size = sizeof(physical);
    if (sysctlbyname("hw.memsize", &physical, &size, NULL, 0) != 0) return -1;
    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &count) != KERN_SUCCESS) return -1;
    vm_size_t page = 0;
    host_page_size(mach_host_self(), &page);
    out->page_bytes = page;
    out->physical = physical;
    out->active = (uint64_t)vm.active_count * page;
    out->wired = (uint64_t)vm.wire_count * page;
    out->compressed = (uint64_t)vm.compressor_page_count * page;
    out->free = (uint64_t)vm.free_count * page;
    out->speculative = (uint64_t)vm.speculative_count * page;
    out->swapins = vm.swapins;
    out->swapouts = vm.swapouts;
    size = sizeof(out->pressure);
    out->has_pressure = sysctlbyname("kern.memorystatus_vm_pressure_level", &out->pressure, &size, NULL, 0) == 0;
    struct xsw_usage swap;
    size = sizeof(swap);
    if (sysctlbyname("vm.swapusage", &swap, &size, NULL, 0) == 0) out->swap_used = swap.xsu_used;
    return 0;
}

int fg_process(pid_t pid, FGProcess *out) {
    memset(out, 0, sizeof(*out));
    struct rusage_info_v4 rusage;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&rusage) != 0) return -1;
    struct proc_bsdinfo bsd;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, sizeof(bsd)) != sizeof(bsd)) return -1;
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS || timebase.denom == 0) return -1;
    out->user_ns = (uint64_t)((__uint128_t)rusage.ri_user_time * timebase.numer / timebase.denom);
    out->system_ns = (uint64_t)((__uint128_t)rusage.ri_system_time * timebase.numer / timebase.denom);
    out->footprint = rusage.ri_phys_footprint;
    out->disk_read_bytes = rusage.ri_diskio_bytesread;
    out->disk_write_bytes = rusage.ri_diskio_byteswritten;
    out->start_us = (uint64_t)bsd.pbi_start_tvsec * 1000000ULL + bsd.pbi_start_tvusec;
    return 0;
}

int fg_process_path(pid_t pid, char *buffer, int capacity) {
    return proc_pidpath(pid, buffer, (uint32_t)capacity);
}

int fg_process_arguments(pid_t pid, char *buffer, int capacity) {
    int mib[3] = { CTL_KERN, KERN_PROCARGS2, (int)pid };
    size_t size = (size_t)capacity;
    /* Read-only: argv/environment are copied out for identity resolution. */
    if (sysctl(mib, 3, buffer, &size, NULL, 0) != 0) return -1;
    return (int)size;
}

int fg_list_pids(pid_t *buffer, int capacity) {
    int bytes = proc_listpids(PROC_ALL_PIDS, 0, buffer, capacity * (int)sizeof(pid_t));
    return bytes < 0 ? -1 : bytes / (int)sizeof(pid_t);
}

static int intProperty(io_service_t service, CFStringRef key, int *value) {
    CFTypeRef property = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    if (!property) return 0;
    int ok = CFGetTypeID(property) == CFNumberGetTypeID() && CFNumberGetValue((CFNumberRef)property, kCFNumberIntType, value);
    CFRelease(property);
    return ok;
}

int fg_battery(FGBattery *out) {
    memset(out, 0, sizeof(*out));
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
    if (!service) return -1;
    out->has_percent = intProperty(service, CFSTR("CurrentCapacity"), &out->percent);
    out->has_voltage = intProperty(service, CFSTR("Voltage"), &out->voltage_mv);
    out->has_amperage = intProperty(service, CFSTR("InstantAmperage"), &out->amperage_ma);
    CFTypeRef connected = IORegistryEntryCreateCFProperty(service, CFSTR("ExternalConnected"), kCFAllocatorDefault, 0);
    if (connected && CFGetTypeID(connected) == CFBooleanGetTypeID()) { out->connected = CFBooleanGetValue((CFBooleanRef)connected); out->has_connected = 1; }
    if (connected) CFRelease(connected);
    CFTypeRef charging = IORegistryEntryCreateCFProperty(service, CFSTR("IsCharging"), kCFAllocatorDefault, 0);
    if (charging && CFGetTypeID(charging) == CFBooleanGetTypeID()) { out->charging = CFBooleanGetValue((CFBooleanRef)charging); out->has_charging = 1; }
    if (charging) CFRelease(charging);
    IOObjectRelease(service);
    return 0;
}
