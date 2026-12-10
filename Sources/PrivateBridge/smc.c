#include "include/smc.h"
#include <mach/mach.h>
#include <string.h>
#include <libkern/OSByteOrder.h>

#define kSMCHandleYPCEvent 2
#define kSMCReadKey 5
#define kSMCWriteKey 6
#define kSMCGetKeyFromIndex 8
#define kSMCGetKeyInfo 9

typedef struct {
    char major, minor, build, reserved;
    uint16_t release;
} SMCVers;

typedef struct {
    uint16_t version, length;
    uint32_t cpuPLimit, gpuPLimit, memPLimit;
} SMCPLimit;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    char dataAttributes;
} SMCKeyInfo;

typedef struct {
    uint32_t key;
    SMCVers vers;
    SMCPLimit pLimitData;
    SMCKeyInfo keyInfo;
    char result, status, data8;
    uint32_t data32;
    char bytes[32];
} SMCKeyData;

uint32_t PB_SMCKey(const char name[4]) {
    return ((uint32_t)name[0] << 24) | ((uint32_t)name[1] << 16) |
           ((uint32_t)name[2] << 8) | (uint32_t)name[3];
}

io_connect_t PB_SMCOpen(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault,
                                                 IOServiceMatching("AppleSMC"));
    if (!svc) return 0;
    io_connect_t c = 0;
    if (IOServiceOpen(svc, mach_task_self(), 0, &c) != kIOReturnSuccess) c = 0;
    IOObjectRelease(svc);
    return c;
}

static int call(io_connect_t c, SMCKeyData *in, SMCKeyData *out) {
    size_t sz = sizeof(*out);
    return IOConnectCallStructMethod(c, kSMCHandleYPCEvent, in, sizeof(*in),
                                     out, &sz) == kIOReturnSuccess && out->result == 0;
}

int PB_SMCKeyInfo(io_connect_t c, uint32_t key, uint32_t *type, uint32_t *size) {
    SMCKeyData in = {0}, out = {0};
    in.key = key;
    in.data8 = kSMCGetKeyInfo;
    if (!call(c, &in, &out)) return 0;
    if (type) *type = out.keyInfo.dataType;
    if (size) *size = out.keyInfo.dataSize;
    return 1;
}

static int readBytes(io_connect_t c, uint32_t key, uint32_t size, char *outBytes) {
    SMCKeyData in = {0}, out = {0};
    in.key = key;
    in.keyInfo.dataSize = size;
    in.data8 = kSMCReadKey;
    if (!call(c, &in, &out)) return 0;
    memcpy(outBytes, out.bytes, size < 32 ? size : 32);
    return 1;
}

int PB_SMCReadFlt(io_connect_t c, uint32_t key, float *out) {
    uint32_t type, size;
    if (!PB_SMCKeyInfo(c, key, &type, &size) || type != 'flt ' || size != 4) return 0;
    char b[4];
    if (!readBytes(c, key, 4, b)) return 0;
    memcpy(out, b, 4);
    return 1;
}

int PB_SMCReadUI8(io_connect_t c, uint32_t key, uint8_t *out) {
    uint32_t type, size;
    if (!PB_SMCKeyInfo(c, key, &type, &size) || type != 'ui8 ' || size != 1) return 0;
    char b;
    if (!readBytes(c, key, 1, &b)) return 0;
    *out = (uint8_t)b;
    return 1;
}

int PB_SMCWriteFlt(io_connect_t c, uint32_t key, float v) {
    SMCKeyData in = {0}, out = {0};
    in.key = key;
    in.keyInfo.dataSize = 4;
    in.data8 = kSMCWriteKey;
    memcpy(in.bytes, &v, 4);
    return call(c, &in, &out);
}

int PB_SMCWriteUI8(io_connect_t c, uint32_t key, uint8_t v) {
    SMCKeyData in = {0}, out = {0};
    in.key = key;
    in.keyInfo.dataSize = 1;
    in.data8 = kSMCWriteKey;
    in.bytes[0] = (char)v;
    return call(c, &in, &out);
}

uint32_t PB_SMCIndexCount(io_connect_t c) {
    char b[4];
    if (!readBytes(c, PB_SMCKey("#KEY"), 4, b)) return 0;
    uint32_t n;
    memcpy(&n, b, 4);
    return OSSwapBigToHostInt32(n);
}

uint32_t PB_SMCKeyFromIndex(io_connect_t c, uint32_t i) {
    SMCKeyData in = {0}, out = {0};
    in.key = i;
    in.data8 = kSMCGetKeyFromIndex;
    if (!call(c, &in, &out)) return 0;
    return out.key;
}
