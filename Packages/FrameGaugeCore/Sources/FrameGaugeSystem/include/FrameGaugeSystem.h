#ifndef FRAME_GAUGE_SYSTEM_H
#define FRAME_GAUGE_SYSTEM_H
#include <stdint.h>
#include <sys/types.h>

typedef struct {
    uint64_t user;
    uint64_t system;
    uint64_t nice;
    uint64_t idle;
} FGCPUTicks;

typedef struct {
    uint64_t physical;
    uint64_t active;
    uint64_t wired;
    uint64_t compressed;
    uint64_t free;
    uint64_t speculative;
    uint64_t page_bytes;
    uint64_t swap_used;
    uint64_t swapins;
    uint64_t swapouts;
    int pressure;
    int has_pressure;
} FGMemory;

typedef struct {
    uint64_t user_ns;
    uint64_t system_ns;
    uint64_t footprint;
    uint64_t start_us;
    uint64_t disk_read_bytes;
    uint64_t disk_write_bytes;
} FGProcess;

typedef struct {
    int connected;
    int charging;
    int percent;
    int voltage_mv;
    int amperage_ma;
    int has_percent;
    int has_voltage;
    int has_amperage;
    int has_connected;
    int has_charging;
} FGBattery;

typedef struct {
    char name[128];
    int utilization;
    int renderer;
    int tiler;
    uint64_t driver_memory;
    int clock_mhz;
    int has_utilization;
    int has_renderer;
    int has_tiler;
    int has_driver_memory;
    int has_clock;
} FGGPU;

typedef struct {
    char name[32];
    uint64_t received;
    uint64_t sent;
} FGNetworkInterface;

typedef struct {
    uint64_t registry_id;
    char name[64];
    uint64_t read_bytes;
    uint64_t write_bytes;
    int has_read;
    int has_write;
} FGDisk;

typedef struct {
    char name[128];
    double celsius;
} FGTemperature;

int fg_cpu_ticks(FGCPUTicks *buffer, int capacity);
int fg_memory(FGMemory *out);
int fg_process(pid_t pid, FGProcess *out);
int fg_process_path(pid_t pid, char *buffer, int capacity);
int fg_list_pids(pid_t *buffer, int capacity);
int fg_process_arguments(pid_t pid, char *buffer, int capacity);
int fg_battery(FGBattery *out);
int fg_gpu(FGGPU *buffer, int capacity);
int fg_network_interfaces(FGNetworkInterface *buffer, int capacity);
int fg_disks(FGDisk *buffer, int capacity);
int fg_smc_read(const char *key, double *value);
int fg_hid_temperatures(FGTemperature *buffer, int capacity);
int fg_cpu_frequencies(double *efficiency_mhz, double *performance_mhz, double *window_seconds);
#endif
