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

#endif
