// winerror subset
#pragma once
#define ERROR_SUCCESS               0L
#define NO_ERROR                    0L
#define ERROR_INVALID_FUNCTION      1L
#define ERROR_FILE_NOT_FOUND        2L
#define ERROR_PATH_NOT_FOUND        3L
#define ERROR_TOO_MANY_OPEN_FILES   4L
#define ERROR_ACCESS_DENIED         5L
#define ERROR_INVALID_HANDLE        6L
#define ERROR_NOT_ENOUGH_MEMORY     8L
#define ERROR_INVALID_DATA          13L
#define ERROR_OUTOFMEMORY           14L
#define ERROR_NO_MORE_FILES         18L
#define ERROR_WRITE_PROTECT         19L
#define ERROR_NOT_READY             21L
#define ERROR_SHARING_VIOLATION     32L
#define ERROR_LOCK_VIOLATION        33L
#define ERROR_HANDLE_EOF            38L
#define ERROR_NOT_SUPPORTED         50L
#define ERROR_FILE_EXISTS           80L
#define ERROR_INVALID_PARAMETER     87L
#define ERROR_BROKEN_PIPE           109L
#define ERROR_DISK_FULL             112L
#define ERROR_CALL_NOT_IMPLEMENTED  120L
#define ERROR_INSUFFICIENT_BUFFER   122L
#define ERROR_INVALID_NAME          123L
#define ERROR_MOD_NOT_FOUND         126L
#define ERROR_PROC_NOT_FOUND        127L
#define ERROR_NEGATIVE_SEEK         131L
#define ERROR_DIR_NOT_EMPTY         145L
#define ERROR_BAD_PATHNAME          161L
#define ERROR_ALREADY_EXISTS        183L
#define ERROR_ENVVAR_NOT_FOUND      203L
#define ERROR_MORE_DATA             234L
#define ERROR_NO_MORE_ITEMS         259L
#define ERROR_DIRECTORY             267L
#define ERROR_OPERATION_ABORTED     995L
#define ERROR_IO_INCOMPLETE         996L
#define ERROR_IO_PENDING            997L
#define ERROR_NOACCESS              998L
#define ERROR_CANCELLED             1223L
#define ERROR_NOT_FOUND             1168L
#define ERROR_TIMEOUT               1460L
#define ERROR_INVALID_WINDOW_HANDLE 1400L
#define ERROR_CLASS_ALREADY_EXISTS  1410L
#define ERROR_DEVICE_NOT_CONNECTED  1167L
#define ERROR_EMPTY                 4306L
#define WAIT_IO_COMPLETION_COMPAT   0xC0L

#define SEVERITY_SUCCESS    0
#define SEVERITY_ERROR      1
#define FACILITY_WIN32      7
#define FACILITY_WINDOWS    8
#define FACILITY_ITF        4
#define HRESULT_FROM_WIN32(x) ((HRESULT)(x) <= 0 ? ((HRESULT)(x)) : ((HRESULT)(((x) & 0x0000FFFF) | (FACILITY_WIN32 << 16) | 0x80000000)))
#define HRESULT_CODE(hr)    ((hr) & 0xFFFF)
#define HRESULT_FACILITY(hr) (((hr) >> 16) & 0x1fff)
#define SCODE_CODE(sc)      ((sc) & 0xFFFF)
#define IS_ERROR(s)         ((unsigned long)(s) >> 31 == SEVERITY_ERROR)
typedef LONG SCODE;

#define E_UNEXPECTED        ((HRESULT)0x8000FFFF)
#define E_ABORT             ((HRESULT)0x80004004)
#define E_ACCESSDENIED      ((HRESULT)0x80070005)
#define E_HANDLE            ((HRESULT)0x80070006)
#define E_PENDING           ((HRESULT)0x8000000A)
#define CO_E_NOTINITIALIZED ((HRESULT)0x800401F0)
#define RPC_E_CHANGED_MODE  ((HRESULT)0x80010106)
#define REGDB_E_CLASSNOTREG ((HRESULT)0x80040154)
#define CLASS_E_NOAGGREGATION ((HRESULT)0x80040110)
#define D3DERR_INVALIDCALL  MAKE_HRESULT(1, 0x876, 2156)
