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
    uint64_t swap_used;
} FGMemory;

typedef struct {
    uint64_t user_ns;
    uint64_t system_ns;
    uint64_t footprint;
    uint64_t start_us;
} FGProcess;

typedef struct {
    int connected;
    int charging;
    int percent;
    int voltage_mv;
    int amperage_ma;
} FGBattery;

int fg_cpu_ticks(FGCPUTicks *buffer, int capacity);
int fg_memory(FGMemory *out);
int fg_process(pid_t pid, FGProcess *out);
int fg_process_path(pid_t pid, char *buffer, int capacity);
int fg_list_pids(pid_t *buffer, int capacity);
int fg_battery(FGBattery *out);
#endif
