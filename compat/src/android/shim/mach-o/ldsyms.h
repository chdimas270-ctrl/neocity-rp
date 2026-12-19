// The image's start for rage's memory tracker: the linker's ELF header symbol stands in for Mach-O's.
#pragma once
#ifdef __cplusplus
extern "C"
#endif
char __ehdr_start[] __attribute__((visibility("hidden")));
#define _mh_execute_header __ehdr_start
