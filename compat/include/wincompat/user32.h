// user32 subset. The compat implementation backs HWNDs with an NSWindow + CAMetalLayer view and
// turns Cocoa events into the WM_* messages and raw input the game's window procedure expects.
#pragma once

WINCOMPAT_BEGIN

// ---------------------------------------------------------------- messages
typedef struct tagMSG { HWND hwnd; UINT message; WPARAM wParam; LPARAM lParam; DWORD time; POINT pt; } MSG, *PMSG, *LPMSG;
#define WM_NULL             0x0000
#define WM_CREATE           0x0001
#define WM_DESTROY          0x0002
#define WM_MOVE             0x0003
#define WM_SIZE             0x0005
#define WM_ACTIVATE         0x0006
#define WM_SETFOCUS         0x0007
#define WM_KILLFOCUS        0x0008
#define WM_ENABLE           0x000A
#define WM_SETREDRAW        0x000B
#define WM_SETTEXT          0x000C
#define WM_GETTEXT          0x000D
#define WM_PAINT            0x000F
#define WM_CLOSE            0x0010
#define WM_QUERYENDSESSION  0x0011
#define WM_QUIT             0x0012
#define WM_ERASEBKGND       0x0014
#define WM_SYSCOLORCHANGE   0x0015
#define WM_ENDSESSION       0x0016
#define WM_SHOWWINDOW       0x0018
#define WM_SETTINGCHANGE    0x001A
#define WM_ACTIVATEAPP      0x001C
#define WM_SETCURSOR        0x0020
#define WM_MOUSEACTIVATE    0x0021
#define WM_GETMINMAXINFO    0x0024
#define WM_WINDOWPOSCHANGING 0x0046
#define WM_WINDOWPOSCHANGED 0x0047
#define WM_DISPLAYCHANGE    0x007E
#define WM_GETICON          0x007F
#define WM_SETICON          0x0080
#define WM_NCCREATE         0x0081
#define WM_NCDESTROY        0x0082
#define WM_NCCALCSIZE       0x0083
#define WM_NCHITTEST        0x0084
#define WM_NCPAINT          0x0085
#define WM_NCACTIVATE       0x0086
#define WM_GETDLGCODE       0x0087
#define WM_NCMOUSEMOVE      0x00A0
#define WM_NCLBUTTONDOWN    0x00A1
#define WM_INPUT_DEVICE_CHANGE 0x00FE
#define WM_INPUT            0x00FF
#define WM_KEYFIRST         0x0100
#define WM_KEYDOWN          0x0100
#define WM_KEYUP            0x0101
#define WM_CHAR             0x0102
#define WM_DEADCHAR         0x0103
#define WM_SYSKEYDOWN       0x0104
#define WM_SYSKEYUP         0x0105
#define WM_SYSCHAR          0x0106
#define WM_UNICHAR          0x0109
#define WM_KEYLAST          0x0109
#define UNICODE_NOCHAR      0xFFFF
#define WM_IME_STARTCOMPOSITION 0x010D
#define WM_IME_ENDCOMPOSITION   0x010E
#define WM_IME_COMPOSITION      0x010F
#define WM_INITDIALOG       0x0110
#define WM_COMMAND          0x0111
#define WM_SYSCOMMAND       0x0112
#define WM_TIMER            0x0113
#define WM_MENUCHAR         0x0120
#define WM_ENTERIDLE        0x0121
#define WM_MOUSEFIRST       0x0200
#define WM_MOUSEMOVE        0x0200
#define WM_LBUTTONDOWN      0x0201
#define WM_LBUTTONUP        0x0202
#define WM_LBUTTONDBLCLK    0x0203
#define WM_RBUTTONDOWN      0x0204
#define WM_RBUTTONUP        0x0205
#define WM_RBUTTONDBLCLK    0x0206
#define WM_MBUTTONDOWN      0x0207
#define WM_MBUTTONUP        0x0208
#define WM_MBUTTONDBLCLK    0x0209
#define WM_MOUSEWHEEL       0x020A
#define WM_XBUTTONDOWN      0x020B
#define WM_XBUTTONUP        0x020C
#define WM_XBUTTONDBLCLK    0x020D
#define WM_MOUSEHWHEEL      0x020E
#define WM_MOUSELAST        0x020E
#define WM_DEVICECHANGE     0x0219
#define WM_CAPTURECHANGED   0x0215
#define WM_INPUTLANGCHANGEREQUEST 0x0050
#define WM_INPUTLANGCHANGE  0x0051
#define WM_IME_CONTROL      0x0283
#define WM_IME_SELECT       0x0285
#define WM_IME_KEYDOWN      0x0290
#define WM_IME_KEYUP        0x0291
#define WM_ENTERSIZEMOVE    0x0231
#define WM_EXITSIZEMOVE     0x0232
#define WM_IME_SETCONTEXT   0x0281
#define WM_IME_NOTIFY       0x0282
#define WM_IME_CHAR         0x0286
#define WM_IME_REQUEST      0x0288
#define WM_MOUSEHOVER       0x02A1
#define WM_MOUSELEAVE       0x02A3
#define WM_WTSSESSION_CHANGE 0x02B1
#define WM_DPICHANGED       0x02E0
#define WM_POWERBROADCAST   0x0218
#define WM_HOTKEY           0x0312
#define WM_APP              0x8000
#define WM_USER             0x0400
#define WHEEL_DELTA         120
#define GET_WHEEL_DELTA_WPARAM(w)   ((short)HIWORD(w))
#define GET_KEYSTATE_WPARAM(w)      (LOWORD(w))
#define GET_XBUTTON_WPARAM(w)       (HIWORD(w))
#define XBUTTON1            0x0001
#define XBUTTON2            0x0002
#define MK_LBUTTON          0x0001
#define MK_RBUTTON          0x0002
#define MK_SHIFT            0x0004
#define MK_CONTROL          0x0008
#define MK_MBUTTON          0x0010
#define MK_XBUTTON1         0x0020
#define MK_XBUTTON2         0x0040
#define WA_INACTIVE         0
#define WA_ACTIVE           1
#define WA_CLICKACTIVE      2
#define SIZE_RESTORED       0
#define SIZE_MINIMIZED      1
#define SIZE_MAXIMIZED      2
#define SC_SIZE             0xF000
#define SC_MOVE             0xF010
#define SC_MINIMIZE         0xF020
#define SC_MAXIMIZE         0xF030
#define SC_CLOSE            0xF060
#define SC_KEYMENU          0xF100
#define SC_RESTORE          0xF120
#define SC_SCREENSAVE       0xF140
#define SC_MONITORPOWER     0xF170
#define PM_NOREMOVE         0x0000
#define PM_REMOVE           0x0001
#define PM_NOYIELD          0x0002
#define HTCLIENT            1
#define HTCAPTION           2

BOOL WINAPI PeekMessageA(LPMSG msg, HWND hwnd, UINT minFilter, UINT maxFilter, UINT remove);
BOOL WINAPI PeekMessageW(LPMSG msg, HWND hwnd, UINT minFilter, UINT maxFilter, UINT remove);
BOOL WINAPI GetMessageA(LPMSG msg, HWND hwnd, UINT minFilter, UINT maxFilter);
BOOL WINAPI GetMessageW(LPMSG msg, HWND hwnd, UINT minFilter, UINT maxFilter);
BOOL WINAPI TranslateMessage(const MSG *msg);
LRESULT WINAPI DispatchMessageA(const MSG *msg);
LRESULT WINAPI DispatchMessageW(const MSG *msg);
BOOL WINAPI PostMessageA(HWND hwnd, UINT msg, WPARAM w, LPARAM l);
BOOL WINAPI PostMessageW(HWND hwnd, UINT msg, WPARAM w, LPARAM l);
BOOL WINAPI PostThreadMessageA(DWORD tid, UINT msg, WPARAM w, LPARAM l);
LRESULT WINAPI SendMessageA(HWND hwnd, UINT msg, WPARAM w, LPARAM l);
LRESULT WINAPI SendMessageW(HWND hwnd, UINT msg, WPARAM w, LPARAM l);
void WINAPI PostQuitMessage(int code);
BOOL WINAPI WaitMessage(void);
LRESULT WINAPI DefWindowProcA(HWND hwnd, UINT msg, WPARAM w, LPARAM l);
LRESULT WINAPI DefWindowProcW(HWND hwnd, UINT msg, WPARAM w, LPARAM l);
LRESULT WINAPI CallWindowProcA(WNDPROC proc, HWND hwnd, UINT msg, WPARAM w, LPARAM l);
DWORD WINAPI GetMessageTime(void);
#define PeekMessage PeekMessageA
#define GetMessage GetMessageA
#define DispatchMessage DispatchMessageA
#define PostMessage PostMessageA
#define PostThreadMessage PostThreadMessageA
#define SendMessage SendMessageA
#define DefWindowProc DefWindowProcA
#define CallWindowProc CallWindowProcA
UINT_PTR WINAPI SetTimer(HWND hwnd, UINT_PTR id, UINT ms, TIMERPROC fn);
BOOL WINAPI KillTimer(HWND hwnd, UINT_PTR id);

// ---------------------------------------------------------------- windows
#define WS_OVERLAPPED       0x00000000L
#define WS_POPUP            0x80000000L
#define WS_CHILD            0x40000000L
#define WS_MINIMIZE         0x20000000L
#define WS_VISIBLE          0x10000000L
#define WS_DISABLED         0x08000000L
#define WS_CLIPSIBLINGS     0x04000000L
#define WS_CLIPCHILDREN     0x02000000L
#define WS_MAXIMIZE         0x01000000L
#define WS_CAPTION          0x00C00000L
#define WS_BORDER           0x00800000L
#define WS_DLGFRAME         0x00400000L
#define WS_VSCROLL          0x00200000L
#define WS_HSCROLL          0x00100000L
#define WS_SYSMENU          0x00080000L
#define WS_THICKFRAME       0x00040000L
#define WS_GROUP            0x00020000L
#define WS_TABSTOP          0x00010000L
#define WS_MINIMIZEBOX      0x00020000L
#define WS_MAXIMIZEBOX      0x00010000L
#define WS_SIZEBOX          WS_THICKFRAME
#define WS_OVERLAPPEDWINDOW (WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_THICKFRAME | WS_MINIMIZEBOX | WS_MAXIMIZEBOX)
#define WS_POPUPWINDOW      (WS_POPUP | WS_BORDER | WS_SYSMENU)
#define WS_EX_DLGMODALFRAME 0x00000001L
#define WS_EX_TOPMOST       0x00000008L
#define WS_EX_ACCEPTFILES   0x00000010L
#define WS_EX_TRANSPARENT   0x00000020L
#define WS_EX_TOOLWINDOW    0x00000080L
#define WS_EX_WINDOWEDGE    0x00000100L
#define WS_EX_CLIENTEDGE    0x00000200L
#define WS_EX_APPWINDOW     0x00040000L
#define WS_EX_LAYERED       0x00080000L
#define WS_EX_NOACTIVATE    0x08000000L
#define WS_EX_OVERLAPPEDWINDOW (WS_EX_WINDOWEDGE | WS_EX_CLIENTEDGE)
#define CS_VREDRAW          0x0001
#define CS_HREDRAW          0x0002
#define CS_DBLCLKS          0x0008
#define CS_OWNDC            0x0020
#define CS_CLASSDC          0x0040
#define CS_NOCLOSE          0x0200
#define CW_USEDEFAULT       ((int)0x80000000)
#define GWL_STYLE           (-16)
#define GWL_EXSTYLE         (-20)
#define GWL_ID              (-12)
#define GWLP_WNDPROC        (-4)
#define GWLP_HINSTANCE      (-6)
#define GWLP_USERDATA       (-21)
#define GWL_WNDPROC         GWLP_WNDPROC
#define GWL_USERDATA        GWLP_USERDATA
#define SW_HIDE             0
#define SW_SHOWNORMAL       1
#define SW_NORMAL           1
#define SW_SHOWMINIMIZED    2
#define SW_SHOWMAXIMIZED    3
#define SW_MAXIMIZE         3
#define SW_SHOWNOACTIVATE   4
#define SW_SHOW             5
#define SW_MINIMIZE         6
#define SW_SHOWMINNOACTIVE  7
#define SW_SHOWNA           8
#define SW_RESTORE          9
#define SW_SHOWDEFAULT      10
#define SWP_NOSIZE          0x0001
#define SWP_NOMOVE          0x0002
#define SWP_NOZORDER        0x0004
#define SWP_NOREDRAW        0x0008
#define SWP_NOACTIVATE      0x0010
#define SWP_FRAMECHANGED    0x0020
#define SWP_SHOWWINDOW      0x0040
#define SWP_HIDEWINDOW      0x0080
#define SWP_NOCOPYBITS      0x0100
#define SWP_NOOWNERZORDER   0x0200
#define SWP_NOSENDCHANGING  0x0400
#define SWP_ASYNCWINDOWPOS  0x4000
#define HWND_TOP            ((HWND)0)
#define HWND_BOTTOM         ((HWND)1)
#define HWND_TOPMOST        ((HWND)-1)
#define HWND_NOTOPMOST      ((HWND)-2)
#define HWND_DESKTOP        ((HWND)0)
#define HWND_MESSAGE        ((HWND)-3)
#define RDW_INVALIDATE      0x0001
#define RDW_ERASE           0x0004
#define RDW_ALLCHILDREN     0x0080
#define RDW_UPDATENOW       0x0100
#define RDW_FRAME           0x0400

typedef struct tagWNDCLASSA {
	UINT style; WNDPROC lpfnWndProc; int cbClsExtra, cbWndExtra; HINSTANCE hInstance; HICON hIcon;
	HCURSOR hCursor; HBRUSH hbrBackground; LPCSTR lpszMenuName, lpszClassName;
} WNDCLASSA, *PWNDCLASSA, *LPWNDCLASSA;
typedef struct tagWNDCLASSW {
	UINT style; WNDPROC lpfnWndProc; int cbClsExtra, cbWndExtra; HINSTANCE hInstance; HICON hIcon;
	HCURSOR hCursor; HBRUSH hbrBackground; LPCWSTR lpszMenuName, lpszClassName;
} WNDCLASSW, *PWNDCLASSW, *LPWNDCLASSW;
typedef struct tagWNDCLASSEXA {
	UINT cbSize, style; WNDPROC lpfnWndProc; int cbClsExtra, cbWndExtra; HINSTANCE hInstance; HICON hIcon;
	HCURSOR hCursor; HBRUSH hbrBackground; LPCSTR lpszMenuName, lpszClassName; HICON hIconSm;
} WNDCLASSEXA, *PWNDCLASSEXA, *LPWNDCLASSEXA;
typedef struct tagWNDCLASSEXW {
	UINT cbSize, style; WNDPROC lpfnWndProc; int cbClsExtra, cbWndExtra; HINSTANCE hInstance; HICON hIcon;
	HCURSOR hCursor; HBRUSH hbrBackground; LPCWSTR lpszMenuName, lpszClassName; HICON hIconSm;
} WNDCLASSEXW, *PWNDCLASSEXW, *LPWNDCLASSEXW;
typedef WNDCLASSA WNDCLASS, *LPWNDCLASS;
typedef WNDCLASSEXA WNDCLASSEX, *LPWNDCLASSEX;
typedef struct tagCREATESTRUCTA {
	LPVOID lpCreateParams; HINSTANCE hInstance; HMENU hMenu; HWND hwndParent; int cy, cx, y, x; LONG style; LPCSTR lpszName, lpszClass; DWORD dwExStyle;
} CREATESTRUCTA, *LPCREATESTRUCTA;
typedef CREATESTRUCTA CREATESTRUCT, *LPCREATESTRUCT;
typedef struct tagMINMAXINFO { POINT ptReserved, ptMaxSize, ptMaxPosition, ptMinTrackSize, ptMaxTrackSize; } MINMAXINFO, *PMINMAXINFO, *LPMINMAXINFO;
typedef struct tagWINDOWPOS { HWND hwnd, hwndInsertAfter; int x, y, cx, cy; UINT flags; } WINDOWPOS, *LPWINDOWPOS, *PWINDOWPOS;
typedef struct tagWINDOWPLACEMENT { UINT length, flags, showCmd; POINT ptMinPosition, ptMaxPosition; RECT rcNormalPosition; } WINDOWPLACEMENT, *PWINDOWPLACEMENT, *LPWINDOWPLACEMENT;
typedef struct tagFLASHWINFO { UINT cbSize; HWND hwnd; DWORD dwFlags; UINT uCount; DWORD dwTimeout; } FLASHWINFO, *PFLASHWINFO;
#define FLASHW_STOP         0
#define FLASHW_CAPTION      0x00000001
#define FLASHW_TRAY         0x00000002
#define FLASHW_ALL          (FLASHW_CAPTION | FLASHW_TRAY)
#define FLASHW_TIMER        0x00000004
#define FLASHW_TIMERNOFG    0x0000000C

ATOM WINAPI RegisterClassA(const WNDCLASSA *wc);
ATOM WINAPI RegisterClassW(const WNDCLASSW *wc);
ATOM WINAPI RegisterClassExA(const WNDCLASSEXA *wc);
ATOM WINAPI RegisterClassExW(const WNDCLASSEXW *wc);
BOOL WINAPI UnregisterClassA(LPCSTR name, HINSTANCE inst);
BOOL WINAPI UnregisterClassW(LPCWSTR name, HINSTANCE inst);
#define RegisterClass RegisterClassA
#define RegisterClassEx RegisterClassExA
#define UnregisterClass UnregisterClassA
HWND WINAPI CreateWindowExA(DWORD exStyle, LPCSTR cls, LPCSTR title, DWORD style, int x, int y, int w, int h, HWND parent, HMENU menu, HINSTANCE inst, LPVOID param);
HWND WINAPI CreateWindowExW(DWORD exStyle, LPCWSTR cls, LPCWSTR title, DWORD style, int x, int y, int w, int h, HWND parent, HMENU menu, HINSTANCE inst, LPVOID param);
#define CreateWindowEx CreateWindowExA
#define CreateWindowA(c, t, s, x, y, w, h, p, m, i, l) CreateWindowExA(0, c, t, s, x, y, w, h, p, m, i, l)
#define CreateWindow CreateWindowA
BOOL WINAPI DestroyWindow(HWND hwnd);
BOOL WINAPI ShowWindow(HWND hwnd, int cmd);
BOOL WINAPI UpdateWindow(HWND hwnd);
BOOL WINAPI IsWindow(HWND hwnd);
BOOL WINAPI IsWindowVisible(HWND hwnd);
BOOL WINAPI IsIconic(HWND hwnd);
BOOL WINAPI IsZoomed(HWND hwnd);
BOOL WINAPI EnableWindow(HWND hwnd, BOOL enable);
BOOL WINAPI IsWindowEnabled(HWND hwnd);
BOOL WINAPI MoveWindow(HWND hwnd, int x, int y, int w, int h, BOOL repaint);
BOOL WINAPI SetWindowPos(HWND hwnd, HWND after, int x, int y, int cx, int cy, UINT flags);
BOOL WINAPI GetWindowPlacement(HWND hwnd, WINDOWPLACEMENT *wp);
BOOL WINAPI SetWindowPlacement(HWND hwnd, const WINDOWPLACEMENT *wp);
BOOL WINAPI GetWindowRect(HWND hwnd, LPRECT r);
BOOL WINAPI GetClientRect(HWND hwnd, LPRECT r);
BOOL WINAPI AdjustWindowRect(LPRECT r, DWORD style, BOOL menu);
BOOL WINAPI AdjustWindowRectEx(LPRECT r, DWORD style, BOOL menu, DWORD exStyle);
BOOL WINAPI ClientToScreen(HWND hwnd, LPPOINT p);
BOOL WINAPI ScreenToClient(HWND hwnd, LPPOINT p);
int WINAPI MapWindowPoints(HWND from, HWND to, LPPOINT pts, UINT n);
LONG WINAPI GetWindowLongA(HWND hwnd, int idx);
LONG WINAPI SetWindowLongA(HWND hwnd, int idx, LONG v);
LONG_PTR WINAPI GetWindowLongPtrA(HWND hwnd, int idx);
LONG_PTR WINAPI SetWindowLongPtrA(HWND hwnd, int idx, LONG_PTR v);
LONG_PTR WINAPI GetWindowLongPtrW(HWND hwnd, int idx);
LONG_PTR WINAPI SetWindowLongPtrW(HWND hwnd, int idx, LONG_PTR v);
#define GetWindowLong GetWindowLongA
#define SetWindowLong SetWindowLongA
#define GetWindowLongPtr GetWindowLongPtrA
#define SetWindowLongPtr SetWindowLongPtrA
int WINAPI GetWindowTextA(HWND hwnd, LPSTR buf, int n);
BOOL WINAPI SetWindowTextA(HWND hwnd, LPCSTR text);
BOOL WINAPI SetWindowTextW(HWND hwnd, LPCWSTR text);
#define GetWindowText GetWindowTextA
#define SetWindowText SetWindowTextA
int WINAPI GetClassNameA(HWND hwnd, LPSTR buf, int n);
#define GetClassName GetClassNameA
HWND WINAPI FindWindowA(LPCSTR cls, LPCSTR title);
#define FindWindow FindWindowA
HWND WINAPI GetParent(HWND hwnd);
HWND WINAPI SetParent(HWND hwnd, HWND parent);
HWND WINAPI GetDesktopWindow(void);
HWND WINAPI GetForegroundWindow(void);
BOOL WINAPI SetForegroundWindow(HWND hwnd);
BOOL WINAPI LockSetForegroundWindow(UINT code);
HWND WINAPI GetActiveWindow(void);
HWND WINAPI SetActiveWindow(HWND hwnd);
HWND WINAPI GetFocus(void);
HWND WINAPI SetFocus(HWND hwnd);
HWND WINAPI GetLastActivePopup(HWND hwnd);
HWND WINAPI GetCapture(void);
HWND WINAPI SetCapture(HWND hwnd);
BOOL WINAPI ReleaseCapture(void);
BOOL WINAPI BringWindowToTop(HWND hwnd);
BOOL WINAPI FlashWindowEx(PFLASHWINFO info);
BOOL WINAPI RedrawWindow(HWND hwnd, const RECT *r, HRGN rgn, UINT flags);
BOOL WINAPI InvalidateRect(HWND hwnd, const RECT *r, BOOL erase);
BOOL WINAPI ValidateRect(HWND hwnd, const RECT *r);
BOOL WINAPI EnumWindows(WNDENUMPROC fn, LPARAM l);
DWORD WINAPI GetWindowThreadProcessId(HWND hwnd, LPDWORD pid);
HMENU WINAPI GetSystemMenu(HWND hwnd, BOOL revert);
BOOL WINAPI EnableMenuItem(HMENU menu, UINT id, UINT enable);
#define MF_BYCOMMAND    0x00000000L
#define MF_ENABLED      0x00000000L
#define MF_GRAYED       0x00000001L
#define MF_DISABLED     0x00000002L

// ---------------------------------------------------------------- painting (debug windows only)
typedef struct tagPAINTSTRUCT { HDC hdc; BOOL fErase; RECT rcPaint; BOOL fRestore, fIncUpdate; BYTE rgbReserved[32]; } PAINTSTRUCT, *LPPAINTSTRUCT;
HDC WINAPI BeginPaint(HWND hwnd, LPPAINTSTRUCT ps);
BOOL WINAPI EndPaint(HWND hwnd, const PAINTSTRUCT *ps);
HDC WINAPI GetDC(HWND hwnd);
int WINAPI ReleaseDC(HWND hwnd, HDC dc);
int WINAPI FillRect(HDC dc, const RECT *r, HBRUSH brush);
DWORD WINAPI GetSysColor(int idx);
#define COLOR_WINDOW    5
#define COLOR_BTNFACE   15
int WINAPI DrawTextA(HDC dc, LPCSTR text, int n, LPRECT r, UINT format);
#define DrawText DrawTextA
#define DT_LEFT         0x00000000
#define DT_CENTER       0x00000001
#define DT_VCENTER      0x00000004
#define DT_SINGLELINE   0x00000020
#define DT_CALCRECT     0x00000400
#define DT_WORDBREAK    0x00000010
BOOL WINAPI DrawIcon(HDC dc, int x, int y, HICON icon);
BOOL WINAPI SetRect(LPRECT r, int l, int t, int rgt, int b);
BOOL WINAPI SetRectEmpty(LPRECT r);
BOOL WINAPI IsRectEmpty(const RECT *r);
BOOL WINAPI PtInRect(const RECT *r, POINT p);
BOOL WINAPI OffsetRect(LPRECT r, int dx, int dy);
BOOL WINAPI IntersectRect(LPRECT out, const RECT *a, const RECT *b);
BOOL WINAPI EqualRect(const RECT *a, const RECT *b);

// ---------------------------------------------------------------- resources / icons / cursors
HICON WINAPI LoadIconA(HINSTANCE inst, LPCSTR name);
HICON WINAPI LoadIconW(HINSTANCE inst, LPCWSTR name);
HCURSOR WINAPI LoadCursorA(HINSTANCE inst, LPCSTR name);
HCURSOR WINAPI LoadCursorW(HINSTANCE inst, LPCWSTR name);
#define LoadIcon LoadIconA
#define LoadCursor LoadCursorA
BOOL WINAPI DestroyIcon(HICON icon);
HANDLE WINAPI LoadImageA(HINSTANCE inst, LPCSTR name, UINT type, int cx, int cy, UINT flags);
#define LoadImage LoadImageA
#define IMAGE_BITMAP    0
#define IMAGE_ICON      1
#define IMAGE_CURSOR    2
#define LR_DEFAULTCOLOR 0x0000
#define LR_LOADFROMFILE 0x0010
#define LR_DEFAULTSIZE  0x0040
#define LR_SHARED       0x8000
#define IDC_ARROW       MAKEINTRESOURCEA(32512)
#define IDC_IBEAM       MAKEINTRESOURCEA(32513)
#define IDC_WAIT        MAKEINTRESOURCEA(32514)
#define IDC_CROSS       MAKEINTRESOURCEA(32515)
#define IDC_HAND        MAKEINTRESOURCEA(32649)
#define IDI_APPLICATION MAKEINTRESOURCEA(32512)
#define IDI_ERROR       MAKEINTRESOURCEA(32513)
#define IDI_WARNING     MAKEINTRESOURCEA(32515)
int WINAPI LoadStringA(HINSTANCE inst, UINT id, LPSTR buf, int n);
int WINAPI LoadStringW(HINSTANCE inst, UINT id, LPWSTR buf, int n);
#define LoadString LoadStringA
HCURSOR WINAPI SetCursor(HCURSOR cursor);
HCURSOR WINAPI GetCursor(void);
int WINAPI ShowCursor(BOOL show);
BOOL WINAPI GetCursorPos(LPPOINT p);
BOOL WINAPI SetCursorPos(int x, int y);
BOOL WINAPI ClipCursor(const RECT *r);
BOOL WINAPI GetClipCursor(LPRECT r);
typedef struct tagCURSORINFO { DWORD cbSize, flags; HCURSOR hCursor; POINT ptScreenPos; } CURSORINFO, *PCURSORINFO, *LPCURSORINFO;
#define CURSOR_SHOWING      0x00000001
BOOL WINAPI GetCursorInfo(PCURSORINFO ci);
UINT WINAPI GetDoubleClickTime(void);

// ---------------------------------------------------------------- keyboard
#define VK_LBUTTON      0x01
#define VK_RBUTTON      0x02
#define VK_CANCEL       0x03
#define VK_MBUTTON      0x04
#define VK_XBUTTON1     0x05
#define VK_XBUTTON2     0x06
#define VK_BACK         0x08
#define VK_TAB          0x09
#define VK_CLEAR        0x0C
#define VK_RETURN       0x0D
#define VK_SHIFT        0x10
#define VK_CONTROL      0x11
#define VK_MENU         0x12
#define VK_PAUSE        0x13
#define VK_CAPITAL      0x14
#define VK_KANA         0x15
#define VK_ESCAPE       0x1B
#define VK_CONVERT      0x1C
#define VK_NONCONVERT   0x1D
#define VK_SPACE        0x20
#define VK_PRIOR        0x21
#define VK_NEXT         0x22
#define VK_END          0x23
#define VK_HOME         0x24
#define VK_LEFT         0x25
#define VK_UP           0x26
#define VK_RIGHT        0x27
#define VK_DOWN         0x28
#define VK_SELECT       0x29
#define VK_PRINT        0x2A
#define VK_EXECUTE      0x2B
#define VK_SNAPSHOT     0x2C
#define VK_INSERT       0x2D
#define VK_DELETE       0x2E
#define VK_HELP         0x2F
#define VK_LWIN         0x5B
#define VK_RWIN         0x5C
#define VK_APPS         0x5D
#define VK_SLEEP        0x5F
#define VK_NUMPAD0      0x60
#define VK_NUMPAD1      0x61
#define VK_NUMPAD2      0x62
#define VK_NUMPAD3      0x63
#define VK_NUMPAD4      0x64
#define VK_NUMPAD5      0x65
#define VK_NUMPAD6      0x66
#define VK_NUMPAD7      0x67
#define VK_NUMPAD8      0x68
#define VK_NUMPAD9      0x69
#define VK_MULTIPLY     0x6A
#define VK_ADD          0x6B
#define VK_SEPARATOR    0x6C
#define VK_SUBTRACT     0x6D
#define VK_DECIMAL      0x6E
#define VK_DIVIDE       0x6F
#define VK_F1           0x70
#define VK_F2           0x71
#define VK_F3           0x72
#define VK_F4           0x73
#define VK_F5           0x74
#define VK_F6           0x75
#define VK_F7           0x76
#define VK_F8           0x77
#define VK_F9           0x78
#define VK_F10          0x79
#define VK_F11          0x7A
#define VK_F12          0x7B
#define VK_F13          0x7C
#define VK_F14          0x7D
#define VK_F15          0x7E
#define VK_F16          0x7F
#define VK_F17          0x80
#define VK_F18          0x81
#define VK_F19          0x82
#define VK_F20          0x83
#define VK_F21          0x84
#define VK_F22          0x85
#define VK_F23          0x86
#define VK_F24          0x87
#define VK_NUMLOCK      0x90
#define VK_SCROLL       0x91
#define VK_LSHIFT       0xA0
#define VK_RSHIFT       0xA1
#define VK_LCONTROL     0xA2
#define VK_RCONTROL     0xA3
#define VK_LMENU        0xA4
#define VK_RMENU        0xA5
#define VK_BROWSER_BACK 0xA6
#define VK_VOLUME_MUTE  0xAD
#define VK_VOLUME_DOWN  0xAE
#define VK_VOLUME_UP    0xAF
#define VK_MEDIA_NEXT_TRACK 0xB0
#define VK_MEDIA_PREV_TRACK 0xB1
#define VK_MEDIA_STOP   0xB2
#define VK_MEDIA_PLAY_PAUSE 0xB3
#define VK_OEM_1        0xBA
#define VK_OEM_PLUS     0xBB
#define VK_OEM_COMMA    0xBC
#define VK_OEM_MINUS    0xBD
#define VK_OEM_PERIOD   0xBE
#define VK_OEM_2        0xBF
#define VK_OEM_3        0xC0
#define VK_OEM_4        0xDB
#define VK_OEM_5        0xDC
#define VK_OEM_6        0xDD
#define VK_OEM_7        0xDE
#define VK_OEM_8        0xDF
#define VK_OEM_102      0xE2
#define VK_PROCESSKEY   0xE5
#define VK_PACKET       0xE7
#define VK_ATTN         0xF6
#define VK_PLAY         0xFA
#define VK_ZOOM         0xFB
#define VK_PA1          0xFD
#define VK_OEM_CLEAR    0xFE
#define MAPVK_VK_TO_VSC     0
#define MAPVK_VSC_TO_VK     1
#define MAPVK_VK_TO_CHAR    2
#define MAPVK_VSC_TO_VK_EX  3
#define KF_EXTENDED     0x0100
#define KF_UP           0x8000
#define KLF_ACTIVATE    0x00000001
#define KLF_SUBSTITUTE_OK 0x00000002
#define KLF_REORDER     0x00000008
#define KLF_REPLACELANG 0x00000010
#define KLF_NOTELLSHELL 0x00000080
#define KLF_SETFORPROCESS 0x00000100
#define KLF_RESET       0x40000000
#define HKL_PREV        0
#define HKL_NEXT        1
#define KL_NAMELENGTH   9
SHORT WINAPI GetAsyncKeyState(int vk);
SHORT WINAPI GetKeyState(int vk);
BOOL WINAPI GetKeyboardState(PBYTE state);
UINT WINAPI MapVirtualKeyA(UINT code, UINT type);
UINT WINAPI MapVirtualKeyW(UINT code, UINT type);
UINT WINAPI MapVirtualKeyExA(UINT code, UINT type, HKL hkl);
UINT WINAPI MapVirtualKeyExW(UINT code, UINT type, HKL hkl);
#define MapVirtualKey MapVirtualKeyA
#define MapVirtualKeyEx MapVirtualKeyExA
int WINAPI ToUnicode(UINT vk, UINT scan, const BYTE *state, LPWSTR buf, int n, UINT flags);
int WINAPI ToUnicodeEx(UINT vk, UINT scan, const BYTE *state, LPWSTR buf, int n, UINT flags, HKL hkl);
int WINAPI GetKeyNameTextA(LONG lparam, LPSTR buf, int n);
int WINAPI GetKeyNameTextW(LONG lparam, LPWSTR buf, int n);
#define GetKeyNameText GetKeyNameTextA
HKL WINAPI GetKeyboardLayout(DWORD tid);
int WINAPI GetKeyboardLayoutList(int n, HKL *list);
HKL WINAPI LoadKeyboardLayoutW(LPCWSTR id, UINT flags);
HKL WINAPI ActivateKeyboardLayout(HKL hkl, UINT flags);
BOOL WINAPI UnloadKeyboardLayout(HKL hkl);
BOOL WINAPI GetKeyboardLayoutNameA(LPSTR name);
typedef struct tagKBDLLHOOKSTRUCT { DWORD vkCode, scanCode, flags, time; ULONG_PTR dwExtraInfo; } KBDLLHOOKSTRUCT, *LPKBDLLHOOKSTRUCT, *PKBDLLHOOKSTRUCT;
#define WH_KEYBOARD_LL  13
#define WH_MOUSE_LL     14
#define HC_ACTION       0
#define LLKHF_EXTENDED  0x00000001
#define LLKHF_ALTDOWN   0x00000020
#define LLKHF_UP        0x00000080
HHOOK WINAPI SetWindowsHookExA(int id, HOOKPROC fn, HINSTANCE mod, DWORD tid);
HHOOK WINAPI SetWindowsHookExW(int id, HOOKPROC fn, HINSTANCE mod, DWORD tid);
#define SetWindowsHookEx SetWindowsHookExA
BOOL WINAPI UnhookWindowsHookEx(HHOOK hook);
LRESULT WINAPI CallNextHookEx(HHOOK hook, int code, WPARAM w, LPARAM l);

// ---------------------------------------------------------------- raw input
#define RIM_INPUT       0
#define RIM_INPUTSINK   1
#define RIM_TYPEMOUSE   0
#define RIM_TYPEKEYBOARD 1
#define RIM_TYPEHID     2
#define RID_INPUT       0x10000003
#define RID_HEADER      0x10000005
#define RIDEV_REMOVE    0x00000001
#define RIDEV_EXCLUDE   0x00000010
#define RIDEV_PAGEONLY  0x00000020
#define RIDEV_NOLEGACY  0x00000030
#define RIDEV_INPUTSINK 0x00000100
#define RIDEV_CAPTUREMOUSE 0x00000200
#define RIDEV_NOHOTKEYS 0x00000200
#define RIDEV_APPKEYS   0x00000400
#define RIDEV_EXINPUTSINK 0x00001000
#define RIDEV_DEVNOTIFY 0x00002000
#define RIDI_DEVICENAME 0x20000007
#define RIDI_DEVICEINFO 0x2000000b
#define MOUSE_MOVE_RELATIVE         0
#define MOUSE_MOVE_ABSOLUTE         1
#define MOUSE_VIRTUAL_DESKTOP       0x02
#define RI_MOUSE_LEFT_BUTTON_DOWN   0x0001
#define RI_MOUSE_LEFT_BUTTON_UP     0x0002
#define RI_MOUSE_RIGHT_BUTTON_DOWN  0x0004
#define RI_MOUSE_RIGHT_BUTTON_UP    0x0008
#define RI_MOUSE_MIDDLE_BUTTON_DOWN 0x0010
#define RI_MOUSE_MIDDLE_BUTTON_UP   0x0020
#define RI_MOUSE_BUTTON_1_DOWN      RI_MOUSE_LEFT_BUTTON_DOWN
#define RI_MOUSE_BUTTON_1_UP        RI_MOUSE_LEFT_BUTTON_UP
#define RI_MOUSE_BUTTON_2_DOWN      RI_MOUSE_RIGHT_BUTTON_DOWN
#define RI_MOUSE_BUTTON_2_UP        RI_MOUSE_RIGHT_BUTTON_UP
#define RI_MOUSE_BUTTON_3_DOWN      RI_MOUSE_MIDDLE_BUTTON_DOWN
#define RI_MOUSE_BUTTON_3_UP        RI_MOUSE_MIDDLE_BUTTON_UP
#define RI_MOUSE_BUTTON_4_DOWN      0x0040
#define RI_MOUSE_BUTTON_4_UP        0x0080
#define RI_MOUSE_BUTTON_5_DOWN      0x0100
#define RI_MOUSE_BUTTON_5_UP        0x0200
#define RI_MOUSE_WHEEL              0x0400
#define RI_MOUSE_HWHEEL             0x0800
#define RI_KEY_MAKE     0
#define RI_KEY_BREAK    1
#define RI_KEY_E0       2
#define RI_KEY_E1       4
typedef struct tagRAWINPUTDEVICE { USHORT usUsagePage, usUsage; DWORD dwFlags; HWND hwndTarget; } RAWINPUTDEVICE, *PRAWINPUTDEVICE, *LPRAWINPUTDEVICE;
typedef const RAWINPUTDEVICE *PCRAWINPUTDEVICE;
typedef struct tagRAWINPUTHEADER { DWORD dwType, dwSize; HANDLE hDevice; WPARAM wParam; } RAWINPUTHEADER, *PRAWINPUTHEADER, *LPRAWINPUTHEADER;
typedef struct tagRAWMOUSE {
	USHORT usFlags;
	union { ULONG ulButtons; struct { USHORT usButtonFlags; USHORT usButtonData; }; };
	ULONG ulRawButtons; LONG lLastX, lLastY; ULONG ulExtraInformation;
} RAWMOUSE, *PRAWMOUSE, *LPRAWMOUSE;
typedef struct tagRAWKEYBOARD { USHORT MakeCode, Flags, Reserved, VKey; UINT Message; ULONG ExtraInformation; } RAWKEYBOARD, *PRAWKEYBOARD, *LPRAWKEYBOARD;
typedef struct tagRAWHID { DWORD dwSizeHid, dwCount; BYTE bRawData[1]; } RAWHID, *PRAWHID, *LPRAWHID;
typedef struct tagRAWINPUT { RAWINPUTHEADER header; union { RAWMOUSE mouse; RAWKEYBOARD keyboard; RAWHID hid; } data; } RAWINPUT, *PRAWINPUT, *LPRAWINPUT;
typedef struct tagRAWINPUTDEVICELIST { HANDLE hDevice; DWORD dwType; } RAWINPUTDEVICELIST, *PRAWINPUTDEVICELIST;
BOOL WINAPI RegisterRawInputDevices(PCRAWINPUTDEVICE devs, UINT n, UINT size);
UINT WINAPI GetRawInputData(HRAWINPUT h, UINT cmd, LPVOID data, PUINT size, UINT headerSize);
UINT WINAPI GetRawInputBuffer(PRAWINPUT data, PUINT size, UINT headerSize);
UINT WINAPI GetRawInputDeviceList(PRAWINPUTDEVICELIST list, PUINT n, UINT size);
UINT WINAPI GetRawInputDeviceInfoA(HANDLE dev, UINT cmd, LPVOID data, PUINT size);
#define GetRawInputDeviceInfo GetRawInputDeviceInfoA

// ---------------------------------------------------------------- monitors / display
typedef struct _POINTL { LONG x, y; } POINTL, *PPOINTL;
#define MONITOR_DEFAULTTONULL       0x00000000
#define MONITOR_DEFAULTTOPRIMARY    0x00000001
#define MONITOR_DEFAULTTONEAREST    0x00000002
#define MONITORINFOF_PRIMARY        0x00000001
#define CCHDEVICENAME 32
typedef struct tagMONITORINFO { DWORD cbSize; RECT rcMonitor, rcWork; DWORD dwFlags; } MONITORINFO, *LPMONITORINFO;
#ifdef __cplusplus
typedef struct tagMONITORINFOEXA : public tagMONITORINFO { CHAR szDevice[CCHDEVICENAME]; } MONITORINFOEXA, *LPMONITORINFOEXA;
typedef struct tagMONITORINFOEXW : public tagMONITORINFO { WCHAR szDevice[CCHDEVICENAME]; } MONITORINFOEXW, *LPMONITORINFOEXW;
#else
typedef struct tagMONITORINFOEXA { DWORD cbSize; RECT rcMonitor, rcWork; DWORD dwFlags; CHAR szDevice[CCHDEVICENAME]; } MONITORINFOEXA, *LPMONITORINFOEXA;
typedef struct tagMONITORINFOEXW { DWORD cbSize; RECT rcMonitor, rcWork; DWORD dwFlags; WCHAR szDevice[CCHDEVICENAME]; } MONITORINFOEXW, *LPMONITORINFOEXW;
#endif
typedef MONITORINFOEXA MONITORINFOEX, *LPMONITORINFOEX;
HMONITOR WINAPI MonitorFromWindow(HWND hwnd, DWORD flags);
HMONITOR WINAPI MonitorFromPoint(POINT p, DWORD flags);
HMONITOR WINAPI MonitorFromRect(LPCRECT r, DWORD flags);
BOOL WINAPI GetMonitorInfoA(HMONITOR mon, LPMONITORINFO info);
BOOL WINAPI GetMonitorInfoW(HMONITOR mon, LPMONITORINFO info);
#define GetMonitorInfo GetMonitorInfoA
BOOL WINAPI EnumDisplayMonitors(HDC dc, LPCRECT clip, MONITORENUMPROC fn, LPARAM l);

typedef struct _devicemodeA {
	BYTE dmDeviceName[CCHDEVICENAME]; WORD dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra; DWORD dmFields;
	union { struct { short dmOrientation, dmPaperSize, dmPaperLength, dmPaperWidth, dmScale, dmCopies, dmDefaultSource, dmPrintQuality; };
	        struct { POINTL dmPosition; DWORD dmDisplayOrientation; DWORD dmDisplayFixedOutput; }; };
	short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate; BYTE dmFormName[32]; WORD dmLogPixels;
	DWORD dmBitsPerPel, dmPelsWidth, dmPelsHeight; union { DWORD dmDisplayFlags; DWORD dmNup; }; DWORD dmDisplayFrequency;
	DWORD dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
} DEVMODEA, *PDEVMODEA, *LPDEVMODEA;
typedef DEVMODEA DEVMODE, *LPDEVMODE;
#define DM_BITSPERPEL       0x00040000L
#define DM_PELSWIDTH        0x00080000L
#define DM_PELSHEIGHT       0x00100000L
#define DM_DISPLAYFREQUENCY 0x00400000L
#define DISP_CHANGE_SUCCESSFUL 0
#define CDS_FULLSCREEN      0x00000004
BOOL WINAPI EnumDisplaySettingsA(LPCSTR device, DWORD mode, DEVMODEA *dm);
#define EnumDisplaySettings EnumDisplaySettingsA
LONG WINAPI ChangeDisplaySettingsA(DEVMODEA *dm, DWORD flags);
#define ChangeDisplaySettings ChangeDisplaySettingsA
typedef struct _DISPLAY_DEVICEA { DWORD cb; CHAR DeviceName[32]; CHAR DeviceString[128]; DWORD StateFlags; CHAR DeviceID[128]; CHAR DeviceKey[128]; } DISPLAY_DEVICEA, *PDISPLAY_DEVICEA;
typedef DISPLAY_DEVICEA DISPLAY_DEVICE, *PDISPLAY_DEVICE;
#define DISPLAY_DEVICE_ATTACHED_TO_DESKTOP 0x00000001
#define DISPLAY_DEVICE_PRIMARY_DEVICE      0x00000004
BOOL WINAPI EnumDisplayDevicesA(LPCSTR device, DWORD idx, PDISPLAY_DEVICEA dd, DWORD flags);
#define EnumDisplayDevices EnumDisplayDevicesA

#define SM_CXSCREEN         0
#define SM_CYSCREEN         1
#define SM_CXVSCROLL        2
#define SM_CYCAPTION        4
#define SM_CXBORDER         5
#define SM_CYBORDER         6
#define SM_CXDLGFRAME       7
#define SM_CYDLGFRAME       8
#define SM_CXICON           11
#define SM_CYICON           12
#define SM_CXCURSOR         13
#define SM_CYCURSOR         14
#define SM_CYMENU           15
#define SM_CXFULLSCREEN     16
#define SM_CYFULLSCREEN     17
#define SM_MOUSEPRESENT     19
#define SM_SWAPBUTTON       23
#define SM_CXMIN            28
#define SM_CYMIN            29
#define SM_CXFRAME          32
#define SM_CYFRAME          33
#define SM_CXSIZEFRAME      SM_CXFRAME
#define SM_CYSIZEFRAME      SM_CYFRAME
#define SM_CXDOUBLECLK      36
#define SM_CYDOUBLECLK      37
#define SM_CXSMICON         49
#define SM_CYSMICON         50
#define SM_CXPADDEDBORDER   92
#define SM_CMONITORS        80
#define SM_XVIRTUALSCREEN   76
#define SM_YVIRTUALSCREEN   77
#define SM_CXVIRTUALSCREEN  78
#define SM_CYVIRTUALSCREEN  79
#define SM_REMOTESESSION    0x1000
int WINAPI GetSystemMetrics(int idx);
#define SPI_GETWORKAREA         0x0030
#define SPI_GETSCREENSAVEACTIVE 0x0010
#define SPI_SETSCREENSAVEACTIVE 0x0011
#define SPI_GETMOUSESPEED       0x0070
#define SPI_GETSTICKYKEYS       0x003A
#define SPI_SETSTICKYKEYS       0x003B
#define SPI_GETTOGGLEKEYS       0x0034
#define SPI_SETTOGGLEKEYS       0x0035
#define SPI_GETFILTERKEYS       0x0032
#define SPI_SETFILTERKEYS       0x0033
BOOL WINAPI SystemParametersInfoA(UINT action, UINT param, PVOID pv, UINT winIni);
#define SystemParametersInfo SystemParametersInfoA
typedef struct tagSTICKYKEYS { UINT cbSize; DWORD dwFlags; } STICKYKEYS, *LPSTICKYKEYS;
typedef struct tagTOGGLEKEYS { UINT cbSize; DWORD dwFlags; } TOGGLEKEYS, *LPTOGGLEKEYS;
typedef struct tagFILTERKEYS { UINT cbSize; DWORD dwFlags, iWaitMSec, iDelayMSec, iRepeatMSec, iBounceMSec; } FILTERKEYS, *LPFILTERKEYS;
#define SKF_STICKYKEYSON    0x00000001
#define SKF_HOTKEYACTIVE    0x00000004
#define SKF_CONFIRMHOTKEY   0x00000008
#define TKF_TOGGLEKEYSON    0x00000001
#define TKF_HOTKEYACTIVE    0x00000004
#define TKF_CONFIRMHOTKEY   0x00000008
#define FKF_FILTERKEYSON    0x00000001
#define FKF_HOTKEYACTIVE    0x00000004
#define FKF_CONFIRMHOTKEY   0x00000008


// ---------------------------------------------------------------- dialogs / message boxes / clipboard
#define MB_OK               0x00000000L
#define MB_OKCANCEL         0x00000001L
#define MB_ABORTRETRYIGNORE 0x00000002L
#define MB_YESNOCANCEL      0x00000003L
#define MB_YESNO            0x00000004L
#define MB_RETRYCANCEL      0x00000005L
#define MB_ICONHAND         0x00000010L
#define MB_ICONQUESTION     0x00000020L
#define MB_ICONEXCLAMATION  0x00000030L
#define MB_ICONASTERISK     0x00000040L
#define MB_ICONERROR        MB_ICONHAND
#define MB_ICONSTOP         MB_ICONHAND
#define MB_ICONWARNING      MB_ICONEXCLAMATION
#define MB_ICONINFORMATION  MB_ICONASTERISK
#define MB_DEFBUTTON2       0x00000100L
#define MB_SYSTEMMODAL      0x00001000L
#define MB_TASKMODAL        0x00002000L
#define MB_SETFOREGROUND    0x00010000L
#define MB_TOPMOST          0x00040000L
#define MB_TYPEMASK         0x0000000FL
#define MB_ICONMASK         0x000000F0L
#define MB_DEFMASK          0x00000F00L
#define IDOK        1
#define IDCANCEL    2
#define IDABORT     3
#define IDRETRY     4
#define IDIGNORE    5
#define IDYES       6
#define IDNO        7
int WINAPI MessageBoxA(HWND hwnd, LPCSTR text, LPCSTR caption, UINT type);
int WINAPI MessageBoxW(HWND hwnd, LPCWSTR text, LPCWSTR caption, UINT type);
#define MessageBox MessageBoxA
BOOL WINAPI MessageBeep(UINT type);
BOOL WINAPI IsDialogMessageA(HWND dlg, LPMSG msg);
#define IsDialogMessage IsDialogMessageA
typedef struct DLGTEMPLATE_COMPAT { DWORD style, dwExtendedStyle; WORD cdit; short x, y, cx, cy; } DLGTEMPLATE, *LPDLGTEMPLATE;
typedef const DLGTEMPLATE *LPCDLGTEMPLATEA;
HWND WINAPI CreateDialogIndirectParamA(HINSTANCE inst, LPCDLGTEMPLATEA templ, HWND parent, DLGPROC fn, LPARAM init);
HWND WINAPI GetDlgItem(HWND dlg, int id);
BOOL WINAPI CheckDlgButton(HWND dlg, int id, UINT check);
LONG WINAPI GetDialogBaseUnits(void);
BOOL WINAPI WinHelpA(HWND hwnd, LPCSTR file, UINT cmd, ULONG_PTR data);
#define CF_TEXT         1
#define CF_UNICODETEXT  13
BOOL WINAPI OpenClipboard(HWND hwnd);
BOOL WINAPI CloseClipboard(void);
BOOL WINAPI EmptyClipboard(void);
HANDLE WINAPI SetClipboardData(UINT fmt, HANDLE mem);
HANDLE WINAPI GetClipboardData(UINT fmt);
BOOL WINAPI IsClipboardFormatAvailable(UINT fmt);
LPSTR WINAPI CharLowerA(LPSTR s);
LPSTR WINAPI CharUpperA(LPSTR s);
DWORD WINAPI CharLowerBuffA(LPSTR s, DWORD n);
DWORD WINAPI CharUpperBuffA(LPSTR s, DWORD n);
#define CharLower CharLowerA
#define CharUpper CharUpperA
#define CharLowerBuff CharLowerBuffA
int WINAPIV wsprintfA(LPSTR buf, LPCSTR fmt, ...);
int WINAPI wvsprintfA(LPSTR buf, LPCSTR fmt, va_list args);
#define wsprintf wsprintfA
#define wvsprintf wvsprintfA

// ---------------------------------------------------------------- power / session
#define PBT_APMSUSPEND          0x0004
#define PBT_APMRESUMEAUTOMATIC  0x0012
#define WTS_SESSION_LOCK        0x7
#define WTS_SESSION_UNLOCK      0x8
#define NOTIFY_FOR_THIS_SESSION 0

// ---------------------------------------------------------------- wide display enumeration
typedef struct _devicemodeW {
	WCHAR dmDeviceName[CCHDEVICENAME]; WORD dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra; DWORD dmFields;
	union { struct { short dmOrientation, dmPaperSize, dmPaperLength, dmPaperWidth, dmScale, dmCopies, dmDefaultSource, dmPrintQuality; };
	        struct { POINTL dmPosition; DWORD dmDisplayOrientation; DWORD dmDisplayFixedOutput; }; };
	short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate; WCHAR dmFormName[32]; WORD dmLogPixels;
	DWORD dmBitsPerPel, dmPelsWidth, dmPelsHeight; union { DWORD dmDisplayFlags; DWORD dmNup; }; DWORD dmDisplayFrequency;
	DWORD dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
} DEVMODEW, *PDEVMODEW, *LPDEVMODEW;
#ifndef ENUM_CURRENT_SETTINGS
#define ENUM_CURRENT_SETTINGS  ((DWORD)-1)
#define ENUM_REGISTRY_SETTINGS ((DWORD)-2)
#endif
#define DMDO_DEFAULT 0
#define DMDO_90      1
#define DMDO_180     2
#define DMDO_270     3
#define DM_DISPLAYORIENTATION 0x00000080L
BOOL WINAPI EnumDisplaySettingsW(LPCWSTR device, DWORD mode, DEVMODEW *dm);
typedef struct _DISPLAY_DEVICEW { DWORD cb; WCHAR DeviceName[32]; WCHAR DeviceString[128]; DWORD StateFlags; WCHAR DeviceID[128]; WCHAR DeviceKey[128]; } DISPLAY_DEVICEW, *PDISPLAY_DEVICEW;
BOOL WINAPI EnumDisplayDevicesW(LPCWSTR device, DWORD idx, PDISPLAY_DEVICEW dd, DWORD flags);

// ---------------------------------------------------------------- display configuration (CCD). The macOS runtime
// answers QueryDisplayConfig with ERROR_NOT_SUPPORTED, so callers use the DXGI output description instead.
#define QDC_ALL_PATHS          0x00000001
#define QDC_ONLY_ACTIVE_PATHS  0x00000002
#define QDC_DATABASE_CURRENT   0x00000004
typedef enum { DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE = 1, DISPLAYCONFIG_MODE_INFO_TYPE_TARGET = 2, DISPLAYCONFIG_MODE_INFO_TYPE_DESKTOP_IMAGE = 3 } DISPLAYCONFIG_MODE_INFO_TYPE;
typedef enum { DISPLAYCONFIG_PIXELFORMAT_8BPP = 1, DISPLAYCONFIG_PIXELFORMAT_16BPP = 2, DISPLAYCONFIG_PIXELFORMAT_24BPP = 3, DISPLAYCONFIG_PIXELFORMAT_32BPP = 4, DISPLAYCONFIG_PIXELFORMAT_NONGDI = 5 } DISPLAYCONFIG_PIXELFORMAT;
typedef enum { DISPLAYCONFIG_ROTATION_IDENTITY = 1, DISPLAYCONFIG_ROTATION_ROTATE90 = 2, DISPLAYCONFIG_ROTATION_ROTATE180 = 3, DISPLAYCONFIG_ROTATION_ROTATE270 = 4 } DISPLAYCONFIG_ROTATION;
typedef enum { DISPLAYCONFIG_SCALING_IDENTITY = 1, DISPLAYCONFIG_SCALING_CENTERED = 2, DISPLAYCONFIG_SCALING_STRETCHED = 3 } DISPLAYCONFIG_SCALING;
typedef enum { DISPLAYCONFIG_SCANLINE_ORDERING_UNSPECIFIED = 0, DISPLAYCONFIG_SCANLINE_ORDERING_PROGRESSIVE = 1 } DISPLAYCONFIG_SCANLINE_ORDERING;
typedef enum { DISPLAYCONFIG_OUTPUT_TECHNOLOGY_OTHER = -1, DISPLAYCONFIG_OUTPUT_TECHNOLOGY_INTERNAL = (int)0x80000000 } DISPLAYCONFIG_VIDEO_OUTPUT_TECHNOLOGY;
typedef enum {
	DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME = 1, DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME = 2,
	DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_PREFERRED_MODE = 3, DISPLAYCONFIG_DEVICE_INFO_GET_ADAPTER_NAME = 4,
	DISPLAYCONFIG_DEVICE_INFO_GET_ADVANCED_COLOR_INFO = 9
} DISPLAYCONFIG_DEVICE_INFO_TYPE;
typedef struct DISPLAYCONFIG_RATIONAL { UINT32 Numerator, Denominator; } DISPLAYCONFIG_RATIONAL;
typedef struct DISPLAYCONFIG_2DREGION { UINT32 cx, cy; } DISPLAYCONFIG_2DREGION;
typedef struct DISPLAYCONFIG_VIDEO_SIGNAL_INFO {
	UINT64 pixelRate; DISPLAYCONFIG_RATIONAL hSyncFreq, vSyncFreq; DISPLAYCONFIG_2DREGION activeSize, totalSize;
	UINT32 videoStandard; DISPLAYCONFIG_SCANLINE_ORDERING scanLineOrdering;
} DISPLAYCONFIG_VIDEO_SIGNAL_INFO;
typedef struct DISPLAYCONFIG_SOURCE_MODE { UINT32 width, height; DISPLAYCONFIG_PIXELFORMAT pixelFormat; POINTL position; } DISPLAYCONFIG_SOURCE_MODE;
typedef struct DISPLAYCONFIG_TARGET_MODE { DISPLAYCONFIG_VIDEO_SIGNAL_INFO targetVideoSignalInfo; } DISPLAYCONFIG_TARGET_MODE;
typedef struct DISPLAYCONFIG_DESKTOP_IMAGE_INFO { POINTL PathSourceSize; RECT DesktopImageRegion; RECT DesktopImageClip; } DISPLAYCONFIG_DESKTOP_IMAGE_INFO;
typedef struct DISPLAYCONFIG_MODE_INFO {
	DISPLAYCONFIG_MODE_INFO_TYPE infoType; UINT32 id; LUID adapterId;
	union { DISPLAYCONFIG_TARGET_MODE targetMode; DISPLAYCONFIG_SOURCE_MODE sourceMode; DISPLAYCONFIG_DESKTOP_IMAGE_INFO desktopImageInfo; };
} DISPLAYCONFIG_MODE_INFO;
typedef struct DISPLAYCONFIG_PATH_SOURCE_INFO { LUID adapterId; UINT32 id; UINT32 modeInfoIdx; UINT32 statusFlags; } DISPLAYCONFIG_PATH_SOURCE_INFO;
typedef struct DISPLAYCONFIG_PATH_TARGET_INFO {
	LUID adapterId; UINT32 id; UINT32 modeInfoIdx; DISPLAYCONFIG_VIDEO_OUTPUT_TECHNOLOGY outputTechnology;
	DISPLAYCONFIG_ROTATION rotation; DISPLAYCONFIG_SCALING scaling; DISPLAYCONFIG_RATIONAL refreshRate;
	DISPLAYCONFIG_SCANLINE_ORDERING scanLineOrdering; BOOL targetAvailable; UINT32 statusFlags;
} DISPLAYCONFIG_PATH_TARGET_INFO;
typedef struct DISPLAYCONFIG_PATH_INFO { DISPLAYCONFIG_PATH_SOURCE_INFO sourceInfo; DISPLAYCONFIG_PATH_TARGET_INFO targetInfo; UINT32 flags; } DISPLAYCONFIG_PATH_INFO;
typedef struct DISPLAYCONFIG_DEVICE_INFO_HEADER { DISPLAYCONFIG_DEVICE_INFO_TYPE type; UINT32 size; LUID adapterId; UINT32 id; } DISPLAYCONFIG_DEVICE_INFO_HEADER;
typedef struct DISPLAYCONFIG_SOURCE_DEVICE_NAME { DISPLAYCONFIG_DEVICE_INFO_HEADER header; WCHAR viewGdiDeviceName[CCHDEVICENAME]; } DISPLAYCONFIG_SOURCE_DEVICE_NAME;
typedef struct DISPLAYCONFIG_TARGET_DEVICE_NAME_FLAGS { UINT32 value; } DISPLAYCONFIG_TARGET_DEVICE_NAME_FLAGS;
typedef struct DISPLAYCONFIG_TARGET_DEVICE_NAME {
	DISPLAYCONFIG_DEVICE_INFO_HEADER header; DISPLAYCONFIG_TARGET_DEVICE_NAME_FLAGS flags;
	DISPLAYCONFIG_VIDEO_OUTPUT_TECHNOLOGY outputTechnology; UINT16 edidManufactureId, edidProductCodeId; UINT32 connectorInstance;
	WCHAR monitorFriendlyDeviceName[64]; WCHAR monitorDevicePath[128];
} DISPLAYCONFIG_TARGET_DEVICE_NAME;
typedef struct DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO {
	DISPLAYCONFIG_DEVICE_INFO_HEADER header;
	union { struct { UINT32 advancedColorSupported : 1, advancedColorEnabled : 1, wideColorEnforced : 1, advancedColorForceDisabled : 1, reserved : 28; }; UINT32 value; };
	UINT32 colorEncoding; UINT32 bitsPerColorChannel;
} DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO;
LONG WINAPI GetDisplayConfigBufferSizes(UINT32 flags, UINT32 *numPaths, UINT32 *numModes);
LONG WINAPI QueryDisplayConfig(UINT32 flags, UINT32 *numPaths, DISPLAYCONFIG_PATH_INFO *paths, UINT32 *numModes, DISPLAYCONFIG_MODE_INFO *modes, UINT32 *topologyId);
LONG WINAPI DisplayConfigGetDeviceInfo(DISPLAYCONFIG_DEVICE_INFO_HEADER *packet);

// ---------------------------------------------------------------- more window messages
#define WM_SIZING             0x0214
#define WM_ENTERMENULOOP      0x0211
#define WM_EXITMENULOOP       0x0212
#define WM_DWMCOMPOSITIONCHANGED 0x031E
#define WMSZ_LEFT             1
#define WMSZ_RIGHT            2
#define WMSZ_TOP              3
#define WMSZ_TOPLEFT          4
#define WMSZ_TOPRIGHT         5
#define WMSZ_BOTTOM           6
#define WMSZ_BOTTOMLEFT       7
#define WMSZ_BOTTOMRIGHT      8
#define USER_TIMER_MINIMUM    0x0000000A
#define USER_TIMER_MAXIMUM    0x7FFFFFFF
#define WTS_CONSOLE_CONNECT     0x1
#define WTS_CONSOLE_DISCONNECT  0x2
#define WTS_REMOTE_CONNECT      0x3
#define WTS_REMOTE_DISCONNECT   0x4
#define WTS_SESSION_LOGON       0x5
#define WTS_SESSION_LOGOFF      0x6
#define LSFW_LOCK             1
#define LSFW_UNLOCK           2

WINCOMPAT_END
