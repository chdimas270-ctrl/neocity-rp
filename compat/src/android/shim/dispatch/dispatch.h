// The part of libdispatch the port's portable code uses, for Android (implementation: compat/src/android/apple_shim.cpp).
#pragma once
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct macport_dispatch_queue *dispatch_queue_t;
#define DISPATCH_QUEUE_SERIAL ((void *)0)
#define DISPATCH_APPLY_AUTO ((dispatch_queue_t)0)

__attribute__((visibility("default"))) dispatch_queue_t dispatch_queue_create(const char *label, void *attr);
__attribute__((visibility("default"))) void dispatch_async_f(dispatch_queue_t queue, void *context, void (*work)(void *));
__attribute__((visibility("default"))) void dispatch_apply_f(size_t iterations, dispatch_queue_t queue, void *context, void (*work)(void *, size_t));

#ifdef __cplusplus
}
#endif
