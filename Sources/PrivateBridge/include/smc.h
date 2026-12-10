#ifndef SMC_H
#define SMC_H

#include <stdint.h>
#include <IOKit/IOKitLib.h>

#ifdef __cplusplus
extern "C" {
#endif

uint32_t PB_SMCKey(const char name[4]);
io_connect_t PB_SMCOpen(void);
int PB_SMCKeyInfo(io_connect_t c, uint32_t key, uint32_t *type, uint32_t *size);
int PB_SMCReadFlt(io_connect_t c, uint32_t key, float *out);
int PB_SMCReadUI8(io_connect_t c, uint32_t key, uint8_t *out);
int PB_SMCWriteFlt(io_connect_t c, uint32_t key, float v);
int PB_SMCWriteUI8(io_connect_t c, uint32_t key, uint8_t v);
uint32_t PB_SMCIndexCount(io_connect_t c);
uint32_t PB_SMCKeyFromIndex(io_connect_t c, uint32_t i);

#ifdef __cplusplus
}
#endif

#endif
