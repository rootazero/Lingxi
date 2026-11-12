#ifndef HYMT_BRIDGE_H
#define HYMT_BRIDGE_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
uint64_t hymt_cancel(void);
uint64_t hymt_epoch(void);
int hymt_load(const char *path, uint64_t epoch);
char *hymt_translate(const char *prompt, uint64_t epoch);
void hymt_release_text(char *text);
void hymt_unload(void);
#ifdef __cplusplus
}
#endif
#endif
