// backtrace() arrives in bionic with API 33; below that compat/src/android/apple_shim.cpp has it, on the unwinder.
#pragma once
#ifdef __cplusplus
extern "C" {
#endif
__attribute__((visibility("default"))) int backtrace(void **frames, int size);
__attribute__((visibility("default"))) char **backtrace_symbols(void *const *frames, int size);
#ifdef __cplusplus
}
#endif
