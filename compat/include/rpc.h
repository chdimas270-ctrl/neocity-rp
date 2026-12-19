// rpcrt4 subset
#pragma once
#include <windows.h>
typedef LONG RPC_STATUS;
#define RPC_S_OK                    0
#define RPC_S_UUID_LOCAL_ONLY       1824
#define RPC_S_UUID_NO_ADDRESS       1739
typedef void *RPC_AUTH_IDENTITY_HANDLE;
typedef unsigned char *RPC_CSTR;
WINCOMPAT_BEGIN
RPC_STATUS WINAPI UuidCreate(UUID *uuid);
RPC_STATUS WINAPI UuidCreateSequential(UUID *uuid);
RPC_STATUS WINAPI UuidToStringA(const UUID *uuid, RPC_CSTR *str);
RPC_STATUS WINAPI RpcStringFreeA(RPC_CSTR *str);
WINCOMPAT_END
#define UuidToString UuidToStringA
#define RpcStringFree RpcStringFreeA
