// Bonjour/NAT-PMP through mDNSResponder (LAN room discovery and router port mapping in p2p.cpp): not in the NDK. Every call
// reports failure, which p2p.cpp already treats as "no router help, no Bonjour"; internet sessions go through its DHT/STUN/relay paths.
#pragma once
#include <stdint.h>
typedef struct _DNSServiceRef_t *DNSServiceRef;
typedef uint32_t DNSServiceFlags;
typedef uint32_t DNSServiceProtocol;
typedef int32_t DNSServiceErrorType;
enum { kDNSServiceErr_NoError = 0, kDNSServiceErr_Unknown = -65537 };
enum { kDNSServiceFlagsAdd = 2, kDNSServiceFlagsMoreComing = 1 };
enum { kDNSServiceProtocol_IPv4 = 1, kDNSServiceProtocol_UDP = 16, kDNSServiceProtocol_TCP = 32 };
enum { kDNSServiceInterfaceIndexAny = 0 };
#define DNSSD_FAIL(name) template <typename... A> static inline DNSServiceErrorType name(A...) { return kDNSServiceErr_Unknown; }
DNSSD_FAIL(DNSServiceNATPortMappingCreate)
DNSSD_FAIL(DNSServiceSetDispatchQueue)
DNSSD_FAIL(DNSServiceResolve)
DNSSD_FAIL(DNSServiceBrowse)
DNSSD_FAIL(DNSServiceRegister)
DNSSD_FAIL(DNSServiceGetAddrInfo)
DNSSD_FAIL(DNSServiceProcessResult)
template <typename... A> static inline void DNSServiceRefDeallocate(A...) {}
template <typename... A> static inline int DNSServiceRefSockFD(A...) { return -1; }
template <typename... A> static inline const void *TXTRecordGetValuePtr(A...) { return nullptr; }
