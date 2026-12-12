#ifndef SENSORS_H
#define SENSORS_H

#import <Foundation/Foundation.h>

typedef struct {
    float cpu;          // °C, max over CPU keys
    float gpu;          // °C, max over GPU keys
    float battery;      // °C
    unsigned int valid; // bit0 cpu, bit1 gpu, bit2 battery
    double passMs;      // wall time of the last read pass
} PBTemps;

// Discovers SMC temperature keys once. Safe to call more than once.
void PBSensorsInit(void);
// Static description of discovered key lists, e.g. "cpu=Tp01,Tp05 gpu=- bat=TB0T".
const char *PBSensorsDescription(void);
// Reads all chosen keys in one pass (<2 ms target).
PBTemps PBSensorsRead(void);

typedef struct {
    float actual;       // F0Ac rpm
    float target;       // F0Tg rpm
    float minRPM;       // F0Mn
    float maxRPM;       // F0Mx
    unsigned char mode; // F0Md: 0 = auto
    unsigned int valid; // bit0 actual, bit1 target, bit2 min, bit3 max, bit4 mode
} PBFanStats;

// Reads the fan-0 control keys (no root needed).
PBFanStats PBSensorsFan(void);

typedef struct {
    float dcInV;        // VD0R DC-in volts
    float dcInA;        // ID0R DC-in amps
    float dcInW;        // PDTR DC-in watts
    float systemW;      // PSTR total system watts
    unsigned int valid; // bit0 V, bit1 A, bit2 W, bit3 sys
} PBPowerStats;

// Reads the DC-in/system power keys (no root needed).
PBPowerStats PBSensorsPower(void);

#endif
