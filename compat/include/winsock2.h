// Winsock on macOS: BSD sockets underneath. rage's net layer has POSIX (Orbis/Linux) paths for most
// of this; the header lets the PC-only includes compile. (NTFS is case-insensitive, so this also
// serves #include <WinSock2.h>.)
#pragma once
typedef unsigned short ADDRESS_FAMILY;
#include <windows.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
typedef int SOCKET;
#define INVALID_SOCKET  (-1)
#define SOCKET_ERROR    (-1)
#define closesocket     close
#define ioctlsocket     ioctl
typedef struct sockaddr SOCKADDR, *PSOCKADDR, *LPSOCKADDR;
typedef struct sockaddr_in SOCKADDR_IN, *PSOCKADDR_IN, *LPSOCKADDR_IN;
typedef struct sockaddr_in6 SOCKADDR_IN6, *PSOCKADDR_IN6;
typedef struct sockaddr_storage SOCKADDR_STORAGE, *PSOCKADDR_STORAGE;
typedef struct in_addr IN_ADDR, *PIN_ADDR;
typedef struct hostent HOSTENT, *PHOSTENT, *LPHOSTENT;
typedef struct addrinfo ADDRINFOA, *PADDRINFOA, ADDRINFO, *PADDRINFO, *LPADDRINFO;
typedef struct linger LINGER;
#define WSADESCRIPTION_LEN 256
#define WSASYS_STATUS_LEN 128
typedef struct WSAData {
	WORD wVersion, wHighVersion; unsigned short iMaxSockets, iMaxUdpDg; char *lpVendorInfo;
	char szDescription[WSADESCRIPTION_LEN + 1]; char szSystemStatus[WSASYS_STATUS_LEN + 1];
} WSADATA, *LPWSADATA;
WINCOMPAT_BEGIN
int WINAPI WSAStartup(WORD version, LPWSADATA data);
int WINAPI WSACleanup(void);
int WINAPI WSAGetLastError(void);
void WINAPI WSASetLastError(int err);
INT WINAPI WSAAddressToStringA(LPSOCKADDR addr, DWORD len, void *proto, LPSTR buf, LPDWORD bufLen);
WINCOMPAT_END
#define WSAEWOULDBLOCK      EWOULDBLOCK
#define WSAEINPROGRESS      EINPROGRESS
#define WSAEALREADY         EALREADY
#define WSAECONNRESET       ECONNRESET
#define WSAECONNREFUSED     ECONNREFUSED
#define WSAECONNABORTED     ECONNABORTED
#define WSAENOTCONN         ENOTCONN
#define WSAEISCONN          EISCONN
#define WSAETIMEDOUT        ETIMEDOUT
#define WSAEADDRINUSE       EADDRINUSE
#define WSAEMSGSIZE         EMSGSIZE
#define WSAEINTR            EINTR
#define WSAEINVAL           EINVAL
#define WSAEHOSTUNREACH     EHOSTUNREACH
#define WSAENETUNREACH      ENETUNREACH
#define WSAENOBUFS          ENOBUFS
#define WSAEACCES           EACCES
#define WSAENETDOWN         ENETDOWN
#define WSAEADDRNOTAVAIL    EADDRNOTAVAIL
#define WSAEAFNOSUPPORT     EAFNOSUPPORT
#define SD_RECEIVE          SHUT_RD
#define SD_SEND             SHUT_WR
#define SD_BOTH             SHUT_RDWR

#ifdef __cplusplus
// Winsock signatures (int* lengths, char* option values) next to the BSD ones.
inline int getsockopt(int s, int level, int name, char *val, int *len) { socklen_t l = (socklen_t)*len; int r = ::getsockopt(s, level, name, (void *)val, &l); *len = (int)l; return r; }
inline int setsockopt(int s, int level, int name, const char *val, int len) { return ::setsockopt(s, level, name, (const void *)val, (socklen_t)len); }
inline int getsockname(int s, struct sockaddr *a, int *len) { socklen_t l = (socklen_t)*len; int r = ::getsockname(s, a, &l); *len = (int)l; return r; }
inline int getpeername(int s, struct sockaddr *a, int *len) { socklen_t l = (socklen_t)*len; int r = ::getpeername(s, a, &l); *len = (int)l; return r; }
inline int accept(int s, struct sockaddr *a, int *len) { socklen_t l = len ? (socklen_t)*len : 0; int r = ::accept(s, a, len ? &l : nullptr); if (len) *len = (int)l; return r; }
inline int recvfrom(int s, char *buf, int n, int flags, struct sockaddr *a, int *len) { socklen_t l = len ? (socklen_t)*len : 0; int r = (int)::recvfrom(s, buf, (size_t)n, flags, a, len ? &l : nullptr); if (len) *len = (int)l; return r; }
#endif
