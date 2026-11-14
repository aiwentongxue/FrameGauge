#include "FrameGaugeSystem.h"
#include <IOKit/IOKitLib.h>
#include <pthread.h>
#include <string.h>
#include <math.h>

typedef struct { uint8_t major, minor, build, reserved; uint16_t release; } FGSMCVersion;
typedef struct { uint16_t version, length; uint32_t cpu, gpu, memory; } FGSMCLimits;
typedef struct { uint32_t size, type; uint8_t attributes; } FGSMCKeyInfo;
typedef struct {
    uint32_t key;
    FGSMCVersion version;
    FGSMCLimits limits;
    FGSMCKeyInfo key_info;
    uint8_t result, status, command;
    uint32_t data32;
    uint8_t bytes[32];
} FGSMCKeyData;

static pthread_mutex_t smc_lock = PTHREAD_MUTEX_INITIALIZER;
static io_connect_t smc_connection = 0;

static uint32_t fourcc(const char *text) {
    return ((uint32_t)(uint8_t)text[0] << 24) | ((uint32_t)(uint8_t)text[1] << 16) |
           ((uint32_t)(uint8_t)text[2] << 8) | (uint8_t)text[3];
}

static int open_smc(void) {
    if (smc_connection) return 1;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return 0;
    kern_return_t code = IOServiceOpen(service, mach_task_self(), 0, &smc_connection);
    IOObjectRelease(service);
    return code == KERN_SUCCESS;
}

static int call_smc(FGSMCKeyData *input, FGSMCKeyData *output) {
    size_t size = sizeof(*output);
    kern_return_t code = IOConnectCallStructMethod(smc_connection, 2, input, sizeof(*input), output, &size);
    return code == KERN_SUCCESS && output->result == 0;
}

int fg_smc_read(const char *key, double *value) {
    if (!key || strlen(key) != 4 || !value) return -1;
    pthread_mutex_lock(&smc_lock);
    if (!open_smc()) { pthread_mutex_unlock(&smc_lock); return -1; }
    FGSMCKeyData input = {0}, output = {0};
    input.key = fourcc(key); input.command = 9;
    if (!call_smc(&input, &output) || output.key_info.size == 0 || output.key_info.size > 32) {
        pthread_mutex_unlock(&smc_lock); return -1;
    }
    uint32_t type = output.key_info.type;
    uint32_t size = output.key_info.size;
    memset(&input, 0, sizeof(input)); memset(&output, 0, sizeof(output));
    input.key = fourcc(key); input.command = 5; input.key_info.size = size;
    if (!call_smc(&input, &output)) { pthread_mutex_unlock(&smc_lock); return -1; }
    double parsed;
    if (type == fourcc("flt ") && size >= 4) {
        float raw;
        memcpy(&raw, output.bytes, sizeof(raw));
        parsed = raw;
    } else if (type == fourcc("fpe2") && size >= 2) {
        parsed = (double)(((uint16_t)output.bytes[0] << 8) | output.bytes[1]) / 4.0;
    } else if (type == fourcc("ui8 ") && size >= 1) {
        parsed = output.bytes[0];
    } else if (type == fourcc("ui16") && size >= 2) {
        parsed = ((uint16_t)output.bytes[0] << 8) | output.bytes[1];
    } else if (type == fourcc("ui32") && size >= 4) {
        parsed = ((uint32_t)output.bytes[0] << 24) | ((uint32_t)output.bytes[1] << 16) |
                 ((uint32_t)output.bytes[2] << 8) | output.bytes[3];
    } else if (type == fourcc("sp78") && size >= 2) {
        parsed = (int16_t)(((uint16_t)output.bytes[0] << 8) | output.bytes[1]) / 256.0;
    } else {
        pthread_mutex_unlock(&smc_lock); return -1;
    }
    pthread_mutex_unlock(&smc_lock);
    if (!isfinite(parsed)) return -1;
    *value = parsed;
    return 0;
}
