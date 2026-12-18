#include "smc.h"
#include <IOKit/IOKitLib.h>
#include <string.h>

// Layout of the struct AppleSMC expects (80 bytes), as in the classic smcFanControl sources.
typedef struct { char major, minor, build, reserved[1]; UInt16 release; } smc_vers_t;
typedef struct { UInt16 version, length; UInt32 cpuPLimit, gpuPLimit, memPLimit; } smc_plimit_t;
typedef struct { UInt32 dataSize, dataType; char dataAttributes; } smc_keyinfo_t;
typedef struct {
    UInt32 key;
    smc_vers_t vers;
    smc_plimit_t pLimitData;
    smc_keyinfo_t keyInfo;
    char result, status, data8;
    UInt32 data32;
    unsigned char bytes[32];
} smc_data_t;

enum { kSMCHandleYPCEvent = 2, kSMCReadKey = 5, kSMCGetKeyInfo = 9 };

static io_connect_t conn = 0;

// Key info rarely changes, so remember it instead of asking SMC twice per read.
typedef struct { UInt32 key; UInt32 size; UInt32 type; bool missing; } cache_entry_t;
static cache_entry_t cache[32];
static int cache_len = 0;

static UInt32 fourcc(const char *s) {
    return ((UInt32)s[0] << 24) | ((UInt32)s[1] << 16) | ((UInt32)s[2] << 8) | (UInt32)s[3];
}

static bool call(smc_data_t *in, smc_data_t *out) {
    size_t out_size = sizeof(smc_data_t);
    kern_return_t kr = IOConnectCallStructMethod(conn, kSMCHandleYPCEvent, in, sizeof(smc_data_t), out, &out_size);
    return kr == KERN_SUCCESS && out->result == 0;
}

bool smc_open(void) {
    if (conn) return true;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return false;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &conn);
    IOObjectRelease(service);
    return kr == KERN_SUCCESS;
}

void smc_close(void) {
    if (conn) IOServiceClose(conn);
    conn = 0;
}

static cache_entry_t *key_info(UInt32 key) {
    for (int i = 0; i < cache_len; i++)
        if (cache[i].key == key) return &cache[i];
    if (cache_len == (int)(sizeof cache / sizeof cache[0])) return NULL;

    smc_data_t in = {0}, out = {0};
    in.key = key;
    in.data8 = kSMCGetKeyInfo;
    cache_entry_t *e = &cache[cache_len++];
    e->key = key;
    e->missing = !call(&in, &out);
    e->size = out.keyInfo.dataSize;
    e->type = out.keyInfo.dataType;
    return e;
}

bool smc_read_number(const char *key_str, double *out_value) {
    if (!conn || strlen(key_str) != 4) return false;
    UInt32 key = fourcc(key_str);
    cache_entry_t *info = key_info(key);
    if (!info || info->missing || info->size == 0 || info->size > 32) return false;

    smc_data_t in = {0}, out = {0};
    in.key = key;
    in.keyInfo.dataSize = info->size;
    in.data8 = kSMCReadKey;
    if (!call(&in, &out)) return false;

    const unsigned char *b = out.bytes;
    switch (info->type) {
    case 'flt ': { float f; memcpy(&f, b, 4); *out_value = f; return true; }
    case 'sp78': *out_value = (SInt16)((b[0] << 8) | b[1]) / 256.0; return true;
    case 'fpe2': *out_value = ((b[0] << 8) | b[1]) / 4.0; return true;
    case 'ui8 ': *out_value = b[0]; return true;
    case 'si8 ': *out_value = (SInt8)b[0]; return true;
    case 'ui16': *out_value = (UInt16)((b[0] << 8) | b[1]); return true;
    case 'si16': *out_value = (SInt16)((b[0] << 8) | b[1]); return true;
    case 'ui32': *out_value = (UInt32)((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]); return true;
    default: return false;
    }
}
