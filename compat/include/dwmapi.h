// dwmapi: macOS always composites
#pragma once
#include <windows.h>
static inline HRESULT DwmIsCompositionEnabled(BOOL *enabled) { *enabled = TRUE; return S_OK; }
static inline HRESULT DwmEnableComposition(UINT) { return S_OK; }
#define DWM_EC_DISABLECOMPOSITION 0
#define DWM_EC_ENABLECOMPOSITION 1
