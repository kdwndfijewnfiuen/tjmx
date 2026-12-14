#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
bool ywp_init(void);
bool ywp_write_fileoff(uint64_t file_off, const void *bytes, size_t len);
bool ywp_apply(const char *name, bool on);
const char *ywp_err(void);
#ifdef __cplusplus
}
#endif
