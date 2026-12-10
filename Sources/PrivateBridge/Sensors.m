#import "include/Sensors.h"
#import <IOKit/IOKitLib.h>
#import <mach/mach.h>
#import <dlfcn.h>
#import <libkern/OSByteOrder.h>
#import <sys/time.h>

#pragma mark - SMC

#define kSMCHandleYPCEvent 2
#define kSMCReadKey 5
#define kSMCGetKeyFromIndex 8
#define kSMCGetKeyInfo 9

typedef struct {
    char major, minor, build, reserved;
    UInt16 release;
} SMCVers;

typedef struct {
    UInt16 version, length;
    UInt32 cpuPLimit, gpuPLimit, memPLimit;
} SMCPLimit;

typedef struct {
    UInt32 dataSize;
    UInt32 dataType;
    char dataAttributes;
} SMCKeyInfo;

typedef struct {
    UInt32 key;
    SMCVers vers;
    SMCPLimit pLimitData;
    SMCKeyInfo keyInfo;
    char result, status, data8;
    UInt32 data32;
    char bytes[32];
} SMCKeyData;

static io_connect_t smcConn;
static UInt32 cpuKeys[32], gpuKeys[32], batKeys[16];
static int nCpu, nGpu, nBat;
static char descBuf[512] = "sensors uninitialised";
static bool inited;

static BOOL smcCall(SMCKeyData *in, SMCKeyData *out) {
    size_t outSize = sizeof(SMCKeyData);
    return IOConnectCallStructMethod(smcConn, kSMCHandleYPCEvent, in, sizeof(SMCKeyData), out, &outSize) == kIOReturnSuccess;
}

static float smcReadFlt(UInt32 key) {
    SMCKeyData in = {0}, out = {0};
    in.key = key;
    in.data8 = kSMCGetKeyInfo;
    if (!smcCall(&in, &out) || out.keyInfo.dataSize != 4) return -1;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = key;
    in.keyInfo.dataSize = 4;
    in.data8 = kSMCReadKey;
    if (!smcCall(&in, &out) || out.result != 0) return -1;
    float v;
    memcpy(&v, out.bytes, 4);
    return v;
}

static UInt32 indexCount(void) {
    SMCKeyData in = {0}, out = {0};
    in.key = ((UInt32)'#') << 24 | ((UInt32)'K') << 16 | ((UInt32)'E') << 8 | 'Y';
    in.keyInfo.dataSize = 4;
    in.data8 = kSMCReadKey;
    UInt32 n = 0;
    if (smcCall(&in, &out) && out.result == 0) {
        memcpy(&n, out.bytes, 4);
        n = OSSwapBigToHostInt32(n);
    }
    return n;
}

static void adopt(UInt32 key) {
    char a = (char)(key >> 24), b = (char)(key >> 16), d = (char)key;
    if (a == 'T' && b == 'p' && nCpu < 32) cpuKeys[nCpu++] = key;
    else if (a == 'T' && b == 'g' && nGpu < 32) gpuKeys[nGpu++] = key;
    else if (a == 'T' && b == 'B' && d == 'T' && nBat < 16) batKeys[nBat++] = key;
}

static void probeByName(void) {
    const char *cs = "0123456789abcefghjkmnoprstuvxzACDEHLPT";
    int cl = (int)strlen(cs);
    const char *pref[] = {"Tp", "Tg"};
    for (int p = 0; p < 2; p++) {
        for (int i = 0; i < cl; i++) for (int j = 0; j < cl; j++) {
            UInt32 key = (UInt32)pref[p][0] << 24 | (UInt32)pref[p][1] << 16 |
                         (UInt32)cs[i] << 8 | (UInt32)cs[j];
            SMCKeyData in = {0}, out = {0};
            in.key = key;
            in.data8 = kSMCGetKeyInfo;
            if (!smcCall(&in, &out) || out.result) continue;
            if (out.keyInfo.dataType != 'flt ' || out.keyInfo.dataSize != 4) continue;
            float v = smcReadFlt(key);
            if (v < 10 || v > 130) continue;
            adopt(key);
        }
    }
    for (int i = 0; i < 10; i++) {
        UInt32 key = 'T' << 24 | 'B' << 16 | (UInt32)('0' + i) << 8 | 'T';
        SMCKeyData in = {0}, out = {0};
        in.key = key;
        in.data8 = kSMCGetKeyInfo;
        if (!smcCall(&in, &out) || out.result) continue;
        if (out.keyInfo.dataType != 'flt ' || out.keyInfo.dataSize != 4) continue;
        float v = smcReadFlt(key);
        if (v < 10 || v > 130) continue;
        adopt(key);
    }
}

static void keyStr(UInt32 key, char *s) {
    s[0] = (char)(key >> 24); s[1] = (char)(key >> 16);
    s[2] = (char)(key >> 8);  s[3] = (char)key; s[4] = 0;
}

void PBSensorsInit(void) {
    if (inited) return;
    inited = true;

    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (svc && IOServiceOpen(svc, mach_task_self(), 0, &smcConn) == kIOReturnSuccess) {
        UInt32 count = indexCount();
        for (UInt32 i = 0; i < count; i++) {
            SMCKeyData in = {0}, out = {0};
            in.key = i;
            in.data8 = kSMCGetKeyFromIndex;
            if (!smcCall(&in, &out)) continue;
            UInt32 key = out.key;
            memset(&in, 0, sizeof(in)); memset(&out, 0, sizeof(out));
            in.key = key;
            in.data8 = kSMCGetKeyInfo;
            if (!smcCall(&in, &out)) continue;
            if (out.keyInfo.dataType != 'flt ' || out.keyInfo.dataSize != 4) continue;
            float v = smcReadFlt(key);
            if (v < 10 || v > 130) continue;
            adopt(key);
        }
        // Apple Silicon SMC shim: index enumeration is a stub (every index
        // returns "#KEY"), so probe candidate key names instead.
        if (!nCpu && !nGpu && !nBat) probeByName();
        IOServiceClose(smcConn);
        smcConn = 0;
        // reopen for reads (some SMC builds drop idle connections)
        svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
        if (svc) IOServiceOpen(svc, mach_task_self(), 0, &smcConn);
        IOObjectRelease(svc);
    }

    int off = snprintf(descBuf, sizeof(descBuf), "cpu=");
    for (int i = 0; i < nCpu; i++) { char s[5]; keyStr(cpuKeys[i], s); off += snprintf(descBuf + off, sizeof(descBuf) - off, "%s%s", i ? "," : "", s); }
    if (!nCpu) off += snprintf(descBuf + off, sizeof(descBuf) - off, "-");
    off += snprintf(descBuf + off, sizeof(descBuf) - off, " gpu=");
    for (int i = 0; i < nGpu; i++) { char s[5]; keyStr(gpuKeys[i], s); off += snprintf(descBuf + off, sizeof(descBuf) - off, "%s%s", i ? "," : "", s); }
    if (!nGpu) off += snprintf(descBuf + off, sizeof(descBuf) - off, "-");
    off += snprintf(descBuf + off, sizeof(descBuf) - off, " bat=");
    for (int i = 0; i < nBat; i++) { char s[5]; keyStr(batKeys[i], s); off += snprintf(descBuf + off, sizeof(descBuf) - off, "%s%s", i ? "," : "", s); }
    if (!nBat) snprintf(descBuf + off, sizeof(descBuf) - off, "-");
}

const char *PBSensorsDescription(void) { return descBuf; }

static float readMax(UInt32 *keys, int n, unsigned *valid, unsigned bit) {
    float m = -1;
    if (!smcConn) return m;
    for (int i = 0; i < n; i++) {
        float v = smcReadFlt(keys[i]);
        if (v > m) m = v;
    }
    if (m > 0) *valid |= bit;
    return m;
}

static float batteryFallback(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
    if (!svc) return -1;
    CFTypeRef t = IORegistryEntryCreateCFProperty(svc, CFSTR("Temperature"), kCFAllocatorDefault, 0);
    IOObjectRelease(svc);
    if (!t) return -1;
    float v = [(__bridge NSNumber *)t floatValue] / 100.0f;
    CFRelease(t);
    return v;
}

#pragma mark - HID fallback (Apple Silicon die sensors)

typedef struct __IOHIDEventSystemClient *IOHIDClient;
typedef struct __IOHIDServiceClient *IOHIDService;

static void hidTemps(float *cpu, float *gpu, unsigned *valid) {
    static IOHIDClient (*pCreate)(CFAllocatorRef) = NULL;
    static CFArrayRef (*pServices)(IOHIDClient) = NULL;
    static CFTypeRef (*pProp)(IOHIDService, CFStringRef) = NULL;
    static bool resolved;
    if (!resolved) {
        resolved = true;
        pCreate = dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCreate");
        pServices = dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCopyServices");
        pProp = dlsym(RTLD_DEFAULT, "IOHIDServiceClientCopyProperty");
    }
    if (!pCreate || !pServices || !pProp) return;
    IOHIDClient client = pCreate(kCFAllocatorDefault);
    if (!client) return;
    CFArrayRef services = pServices(client);
    if (services) {
        for (CFIndex i = 0; i < CFArrayGetCount(services); i++) {
            IOHIDService s = (IOHIDService)CFArrayGetValueAtIndex(services, i);
            CFTypeRef page = pProp(s, CFSTR("PrimaryUsagePage"));
            CFTypeRef usage = pProp(s, CFSTR("PrimaryUsage"));
            if (!page || !usage) { if (page) CFRelease(page); if (usage) CFRelease(usage); continue; }
            long pg = [(__bridge NSNumber *)page longValue];
            long ug = [(__bridge NSNumber *)usage longValue];
            CFRelease(page); CFRelease(usage);
            if (pg != 0xff00 || ug != 5) continue;
            CFTypeRef name = pProp(s, CFSTR("Product"));
            CFTypeRef temp = pProp(s, CFSTR("Temperature"));
            if (name && temp) {
                NSString *n = (__bridge NSString *)name;
                float t = [(__bridge NSNumber *)temp floatValue];
                if ([n rangeOfString:@"GPU"].location != NSNotFound) {
                    if (t > *gpu) *gpu = t;
                    *valid |= 2;
                } else if ([n rangeOfString:@"tdie"].location != NSNotFound ||
                           [n rangeOfString:@"pACC"].location != NSNotFound ||
                           [n rangeOfString:@"eACC"].location != NSNotFound ||
                           [n rangeOfString:@"SOC"].location != NSNotFound) {
                    if (t > *cpu) *cpu = t;
                    *valid |= 1;
                }
            }
            if (name) CFRelease(name);
            if (temp) CFRelease(temp);
        }
        CFRelease(services);
    }
    CFRelease(client);
}

PBTemps PBSensorsRead(void) {
    PBSensorsInit();
    struct timeval t0, t1;
    gettimeofday(&t0, NULL);
    PBTemps r = {-1, -1, -1, 0, 0};
    r.cpu = readMax(cpuKeys, nCpu, &r.valid, 1);
    r.gpu = readMax(gpuKeys, nGpu, &r.valid, 2);
    r.battery = readMax(batKeys, nBat, &r.valid, 4);
    if (!(r.valid & 4)) {
        float b = batteryFallback();
        if (b > 0) { r.battery = b; r.valid |= 4; }
    }
    if (!(r.valid & 1) || !(r.valid & 2)) hidTemps(&r.cpu, &r.gpu, &r.valid);
    gettimeofday(&t1, NULL);
    r.passMs = (t1.tv_sec - t0.tv_sec) * 1000.0 + (t1.tv_usec - t0.tv_usec) / 1000.0;
    return r;
}
