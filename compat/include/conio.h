// MSVC <conio.h>: no console keyboard on macOS
#pragma once
static inline int _kbhit(void) { return 0; }
static inline int _getch(void) { return -1; }
#define kbhit _kbhit
#define getch _getch
