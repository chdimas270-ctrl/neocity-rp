#pragma once
#include <windows.h>
#define WTS_CURRENT_SERVER_HANDLE ((HANDLE)0)
BOOL WINAPI WTSRegisterSessionNotification(HWND hwnd, DWORD flags);
BOOL WINAPI WTSUnRegisterSessionNotification(HWND hwnd);
