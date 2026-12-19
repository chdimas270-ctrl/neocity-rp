// 16-bit wchar_t C library for the macOS build (compiled, like the game, with -fshort-wchar).
// libSystem's wcs*/mbstowcs/wprintf work on 32-bit wchar_t; these definitions in the executable take
// precedence for every call the game makes. Built with -fno-builtin so the loops below aren't turned
// back into calls to themselves.
//
// Conversions between char and wchar_t use UTF-8 <-> UTF-16 (see utf.h); the wide printf family
// follows MSVC: in a wide format %s/%c take wide arguments and %S/%C narrow ones (h/l/w override).
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <inttypes.h>
#include <wctype.h>

#include "utf.h"

static_assert(sizeof(wchar_t) == 2, "compat/src must be built with -fshort-wchar");

typedef uint16_t wunit;	// compare as unsigned UTF-16 code units

extern "C" FILE *compat_fopen_utf8(const char *path, const char *mode);	// kernel32 file layer (path mapping)

extern "C" {

// ---------------------------------------------------------------- strings
size_t wcslen(const wchar_t *s) { const wchar_t *p = s; while (*p) ++p; return (size_t)(p - s); }
size_t wcsnlen(const wchar_t *s, size_t n) { size_t i = 0; while (i < n && s[i]) ++i; return i; }

wchar_t *wcscpy(wchar_t *d, const wchar_t *s) { wchar_t *r = d; while ((*d++ = *s++) != 0) {} return r; }
wchar_t *wcsncpy(wchar_t *d, const wchar_t *s, size_t n)
{
	size_t i = 0;
	for (; i < n && s[i]; ++i) d[i] = s[i];
	for (; i < n; ++i) d[i] = 0;
	return d;
}
wchar_t *wcscat(wchar_t *d, const wchar_t *s) { wcscpy(d + wcslen(d), s); return d; }
wchar_t *wcsncat(wchar_t *d, const wchar_t *s, size_t n)
{
	wchar_t *p = d + wcslen(d);
	size_t i = 0;
	for (; i < n && s[i]; ++i) p[i] = s[i];
	p[i] = 0;
	return d;
}
size_t wcslcpy(wchar_t *d, const wchar_t *s, size_t n)
{
	size_t len = wcslen(s);
	if (n) { size_t c = len < n - 1 ? len : n - 1; for (size_t i = 0; i < c; ++i) d[i] = s[i]; d[c] = 0; }
	return len;
}
size_t wcslcat(wchar_t *d, const wchar_t *s, size_t n)
{
	size_t dl = wcsnlen(d, n);
	if (dl == n) return n + wcslen(s);
	return dl + wcslcpy(d + dl, s, n - dl);
}
wchar_t *wcsdup(const wchar_t *s)
{
	size_t n = (wcslen(s) + 1) * sizeof(wchar_t);
	wchar_t *d = (wchar_t *)malloc(n);
	if (d) memcpy(d, s, n);
	return d;
}

int wcscmp(const wchar_t *a, const wchar_t *b)
{
	while (*a && *a == *b) { ++a; ++b; }
	return (int)(wunit)*a - (int)(wunit)*b;
}
int wcsncmp(const wchar_t *a, const wchar_t *b, size_t n)
{
	for (; n; --n, ++a, ++b)
	{
		if (*a != *b) return (int)(wunit)*a - (int)(wunit)*b;
		if (!*a) return 0;
	}
	return 0;
}
static inline int fold(wchar_t c) { return (int)towlower((wint_t)(wunit)c); }
int wcscasecmp(const wchar_t *a, const wchar_t *b)
{
	for (;; ++a, ++b)
	{
		int x = fold(*a), y = fold(*b);
		if (x != y || !x) return x - y;
	}
}
int wcsncasecmp(const wchar_t *a, const wchar_t *b, size_t n)
{
	for (; n; --n, ++a, ++b)
	{
		int x = fold(*a), y = fold(*b);
		if (x != y || !x) return x - y;
	}
	return 0;
}
int wcscoll(const wchar_t *a, const wchar_t *b) { return wcscmp(a, b); }
size_t wcsxfrm(wchar_t *d, const wchar_t *s, size_t n)
{
	size_t len = wcslen(s);
	if (n) wcslcpy(d, s, n);
	return len;
}

wchar_t *wcschr(const wchar_t *s, wchar_t c)
{
	for (;; ++s) { if (*s == c) return (wchar_t *)s; if (!*s) return NULL; }
}
wchar_t *wcsrchr(const wchar_t *s, wchar_t c)
{
	const wchar_t *r = NULL;
	for (;; ++s) { if (*s == c) r = s; if (!*s) return (wchar_t *)r; }
}
wchar_t *wcsstr(const wchar_t *h, const wchar_t *n)
{
	if (!*n) return (wchar_t *)h;
	size_t nl = wcslen(n);
	for (; *h; ++h)
		if (*h == *n && wcsncmp(h, n, nl) == 0) return (wchar_t *)h;
	return NULL;
}
size_t wcsspn(const wchar_t *s, const wchar_t *set)
{
	size_t i = 0;
	for (; s[i]; ++i) { const wchar_t *p = set; while (*p && *p != s[i]) ++p; if (!*p) break; }
	return i;
}
size_t wcscspn(const wchar_t *s, const wchar_t *set)
{
	size_t i = 0;
	for (; s[i]; ++i) { const wchar_t *p = set; while (*p && *p != s[i]) ++p; if (*p) break; }
	return i;
}
wchar_t *wcspbrk(const wchar_t *s, const wchar_t *set) { s += wcscspn(s, set); return *s ? (wchar_t *)s : NULL; }
wchar_t *wcstok(wchar_t *s, const wchar_t *delim, wchar_t **ctx)
{
	if (!s) s = *ctx;
	if (!s) return NULL;
	s += wcsspn(s, delim);
	if (!*s) { *ctx = NULL; return NULL; }
	wchar_t *e = s + wcscspn(s, delim);
	if (*e) { *e = 0; *ctx = e + 1; } else *ctx = NULL;
	return s;
}

wchar_t *wmemcpy(wchar_t *d, const wchar_t *s, size_t n) { return (wchar_t *)memcpy(d, s, n * sizeof(wchar_t)); }
wchar_t *wmemmove(wchar_t *d, const wchar_t *s, size_t n) { return (wchar_t *)memmove(d, s, n * sizeof(wchar_t)); }
wchar_t *wmemset(wchar_t *d, wchar_t c, size_t n) { for (size_t i = 0; i < n; ++i) d[i] = c; return d; }
int wmemcmp(const wchar_t *a, const wchar_t *b, size_t n)
{
	for (size_t i = 0; i < n; ++i) if (a[i] != b[i]) return (int)(wunit)a[i] - (int)(wunit)b[i];
	return 0;
}
wchar_t *wmemchr(const wchar_t *s, wchar_t c, size_t n)
{
	for (size_t i = 0; i < n; ++i) if (s[i] == c) return (wchar_t *)(s + i);
	return NULL;
}

// ---------------------------------------------------------------- numbers (digits are ASCII: narrow and reuse libc)
static const wchar_t *narrow_number(const wchar_t *s, char *buf, size_t cap)
{
	while (iswspace((wint_t)(wunit)*s)) ++s;
	size_t i = 0;
	while (i + 1 < cap && s[i] > 0 && (wunit)s[i] < 0x80) { buf[i] = (char)s[i]; ++i; }
	buf[i] = 0;
	return s;
}
#define WCSTO(name, type, call)                                                         \
	type name(const wchar_t *s, wchar_t **end, int base)                                \
	{                                                                                   \
		char buf[128]; char *e;                                                         \
		const wchar_t *start = narrow_number(s, buf, sizeof(buf));                      \
		type v = call(buf, &e, base);                                                   \
		if (end) *end = (wchar_t *)(e == buf ? s : start + (e - buf));                  \
		return v;                                                                       \
	}
WCSTO(wcstol, long, strtol)
WCSTO(wcstoul, unsigned long, strtoul)
WCSTO(wcstoll, long long, strtoll)
WCSTO(wcstoull, unsigned long long, strtoull)
WCSTO(wcstoimax, intmax_t, strtoimax)
WCSTO(wcstoumax, uintmax_t, strtoumax)
#undef WCSTO
#define WCSTOF(name, type, call)                                                        \
	type name(const wchar_t *s, wchar_t **end)                                          \
	{                                                                                   \
		char buf[128]; char *e;                                                         \
		const wchar_t *start = narrow_number(s, buf, sizeof(buf));                      \
		type v = call(buf, &e);                                                         \
		if (end) *end = (wchar_t *)(e == buf ? s : start + (e - buf));                  \
		return v;                                                                       \
	}
WCSTOF(wcstod, double, strtod)
WCSTOF(wcstof, float, strtof)
WCSTOF(wcstold, long double, strtold)
#undef WCSTOF

// ---------------------------------------------------------------- multibyte (UTF-8) <-> wide (UTF-16)
size_t mbstowcs(wchar_t *dst, const char *src, size_t n)
{
	if (!dst) return compat::utf8_to_utf16_bounded(src, NULL, 0, NULL);
	size_t w = compat::utf8_to_utf16_bounded(src, (char16_t *)dst, n, NULL);
	if (w < n) dst[w] = 0;
	return w;
}
size_t wcstombs(char *dst, const wchar_t *src, size_t n)
{
	if (!dst) return compat::utf16_to_utf8_bounded((const char16_t *)src, NULL, 0, NULL);
	size_t w = compat::utf16_to_utf8_bounded((const char16_t *)src, dst, n, NULL);
	if (w < n) dst[w] = 0;
	return w;
}
size_t mbsrtowcs(wchar_t *dst, const char **src, size_t n, mbstate_t *)
{
	if (!dst) return compat::utf8_to_utf16_bounded(*src, NULL, 0, NULL);
	const char *stop;
	size_t w = compat::utf8_to_utf16_bounded(*src, (char16_t *)dst, n, &stop);
	if (w < n) { dst[w] = 0; *src = NULL; } else *src = stop;
	return w;
}
size_t wcsrtombs(char *dst, const wchar_t **src, size_t n, mbstate_t *)
{
	if (!dst) return compat::utf16_to_utf8_bounded((const char16_t *)*src, NULL, 0, NULL);
	const char16_t *stop;
	size_t w = compat::utf16_to_utf8_bounded((const char16_t *)*src, dst, n, &stop);
	if (w < n) { dst[w] = 0; *src = NULL; } else *src = (const wchar_t *)stop;
	return w;
}
int mbtowc(wchar_t *pwc, const char *s, size_t n)
{
	if (!s) return 0;
	if (!n) return -1;
	if (!*s) { if (pwc) *pwc = 0; return 0; }
	uint32_t cp;
	size_t used = compat::utf8_decode((const unsigned char *)s, n, &cp);
	if (pwc) *pwc = (wchar_t)(cp > 0xFFFF ? 0xFFFD : cp);	// a single wchar_t can't hold it
	return (int)used;
}
size_t mbrtowc(wchar_t *pwc, const char *s, size_t n, mbstate_t *)
{
	if (!s) return 0;
	if (!n) return (size_t)-2;
	int r = mbtowc(pwc, s, n);
	return r < 0 ? (size_t)-1 : (size_t)r;
}
int wctomb(char *s, wchar_t wc)
{
	if (!s) return 0;
	return (int)compat::utf8_encode((uint32_t)(wunit)wc, s);
}
size_t wcrtomb(char *s, wchar_t wc, mbstate_t *)
{
	char buf[4];
	return compat::utf8_encode((uint32_t)(wunit)wc, s ? s : buf);
}

// ---------------------------------------------------------------- wide printf (MSVC conventions)
struct WOut
{
	wchar_t *buf;		// NULL: count only
	size_t cap;			// units including the terminator
	size_t len;
	FILE *file;			// fwprintf: emit UTF-8 here instead
	void put(wchar_t c)
	{
		if (file) { char u[4]; fwrite(u, 1, compat::utf8_encode((uint32_t)(wunit)c, u), file); }
		else if (buf && len + 1 < cap) buf[len] = c;
		++len;
	}
	void put_ascii(const char *s, size_t n) { for (size_t i = 0; i < n; ++i) put((wchar_t)(unsigned char)s[i]); }
	void pad(size_t n, wchar_t c) { while (n--) put(c); }
};

static int wformat(WOut &out, const wchar_t *fmt, va_list ap)
{
	while (*fmt)
	{
		if (*fmt != L'%') { out.put(*fmt++); continue; }
		const wchar_t *specStart = fmt++;
		if (*fmt == L'%') { out.put(L'%'); ++fmt; continue; }

		char spec[32]; size_t sp = 0;
		spec[sp++] = '%';
		bool left = false;
		while (*fmt && wcschr(L"-+ #0'", *fmt)) { if (*fmt == L'-') left = true; if (sp < 20) spec[sp++] = (char)*fmt; ++fmt; }
		int width = -1, prec = -1;
		if (*fmt == L'*') { width = va_arg(ap, int); if (width < 0) { left = true; width = -width; } ++fmt; }
		else { if (*fmt >= L'0' && *fmt <= L'9') width = 0; while (*fmt >= L'0' && *fmt <= L'9') width = width * 10 + (*fmt++ - L'0'); }
		if (*fmt == L'.')
		{
			++fmt; prec = 0;
			if (*fmt == L'*') { prec = va_arg(ap, int); ++fmt; }
			else while (*fmt >= L'0' && *fmt <= L'9') prec = prec * 10 + (*fmt++ - L'0');
		}
		// length: 0 none, 'H' hh, 'h', 'l', 'L' (ll / I64 / L), 'z' (size_t / I), 'j', 't', 'w' (wide)
		int len = 0;
		if (*fmt == L'h') { ++fmt; len = 'h'; if (*fmt == L'h') { ++fmt; len = 'H'; } }
		else if (*fmt == L'l') { ++fmt; len = 'l'; if (*fmt == L'l') { ++fmt; len = 'L'; } }
		else if (*fmt == L'L' || *fmt == L'q') { ++fmt; len = 'L'; }
		else if (*fmt == L'z' || *fmt == L'j' || *fmt == L't') { len = 'z'; ++fmt; }
		else if (*fmt == L'w') { ++fmt; len = 'w'; }
		else if (*fmt == L'I')
		{
			if (fmt[1] == L'6' && fmt[2] == L'4') { fmt += 3; len = 'L'; }
			else if (fmt[1] == L'3' && fmt[2] == L'2') { fmt += 3; len = 0; }
			else { ++fmt; len = 'z'; }
		}
		wchar_t conv = *fmt;
		if (!conv) { for (const wchar_t *p = specStart; *p; ++p) out.put(*p); break; }
		++fmt;

		char tmp[512];
		int n = 0;
		switch (conv)
		{
		case L'd': case L'i': case L'u': case L'o': case L'x': case L'X':
		{
			bool sgn = conv == L'd' || conv == L'i';
			if (width >= 0) sp += (size_t)snprintf(spec + sp, sizeof(spec) - sp, "%d", width);
			if (prec >= 0) sp += (size_t)snprintf(spec + sp, sizeof(spec) - sp, ".%d", prec);
			spec[sp++] = 'l'; spec[sp++] = 'l'; spec[sp++] = (char)conv; spec[sp] = 0;
			long long v;
			if (len == 'L') v = va_arg(ap, long long);
			else if (len == 'l' || len == 'z') v = sgn ? (long long)va_arg(ap, long) : (long long)va_arg(ap, unsigned long);
			else
			{
				int i = va_arg(ap, int);
				if (len == 'h') v = sgn ? (long long)(short)i : (long long)(unsigned short)i;
				else if (len == 'H') v = sgn ? (long long)(signed char)i : (long long)(unsigned char)i;
				else v = sgn ? (long long)i : (long long)(unsigned)i;
			}
			n = snprintf(tmp, sizeof(tmp), spec, v);
			out.put_ascii(tmp, n < (int)sizeof(tmp) ? (size_t)n : sizeof(tmp) - 1);
			break;
		}
		case L'e': case L'E': case L'f': case L'F': case L'g': case L'G': case L'a': case L'A':
		{
			if (width >= 0) sp += (size_t)snprintf(spec + sp, sizeof(spec) - sp, "%d", width);
			if (prec >= 0) sp += (size_t)snprintf(spec + sp, sizeof(spec) - sp, ".%d", prec);
			if (len == 'L') spec[sp++] = 'L';
			spec[sp++] = (char)conv; spec[sp] = 0;
			if (len == 'L') n = snprintf(tmp, sizeof(tmp), spec, va_arg(ap, long double));
			else n = snprintf(tmp, sizeof(tmp), spec, va_arg(ap, double));
			out.put_ascii(tmp, n < (int)sizeof(tmp) ? (size_t)n : sizeof(tmp) - 1);
			break;
		}
		case L'p':
			n = snprintf(tmp, sizeof(tmp), "%p", va_arg(ap, void *));
			out.put_ascii(tmp, (size_t)n);
			break;
		case L'n':
			if (len == 'L') *va_arg(ap, long long *) = (long long)out.len;
			else if (len == 'l' || len == 'z') *va_arg(ap, long *) = (long)out.len;
			else if (len == 'h') *va_arg(ap, short *) = (short)out.len;
			else *va_arg(ap, int *) = (int)out.len;
			break;
		case L'c': case L'C':
		{
			bool wide = conv == L'c' ? (len != 'h') : (len == 'l' || len == 'w');
			wchar_t c = wide ? (wchar_t)va_arg(ap, int) : (wchar_t)(unsigned char)va_arg(ap, int);
			if (!left && width > 1) out.pad((size_t)width - 1, L' ');
			out.put(c);
			if (left && width > 1) out.pad((size_t)width - 1, L' ');
			break;
		}
		case L's': case L'S':
		{
			bool wide = conv == L's' ? (len != 'h') : (len == 'l' || len == 'w');
			if (wide)
			{
				const wchar_t *s = va_arg(ap, const wchar_t *);
				if (!s) s = L"(null)";
				size_t l = prec >= 0 ? wcsnlen(s, (size_t)prec) : wcslen(s);
				if (!left && width > (int)l) out.pad((size_t)width - l, L' ');
				for (size_t i = 0; i < l; ++i) out.put(s[i]);
				if (left && width > (int)l) out.pad((size_t)width - l, L' ');
			}
			else
			{
				const char *s = va_arg(ap, const char *);
				if (!s) s = "(null)";
				size_t bytes = prec >= 0 ? strnlen(s, (size_t)prec) : strlen(s);
				std::u16string w = compat::to_utf16(s, bytes);
				size_t l = w.size();
				if (!left && width > (int)l) out.pad((size_t)width - l, L' ');
				for (size_t i = 0; i < l; ++i) out.put((wchar_t)w[i]);
				if (left && width > (int)l) out.pad((size_t)width - l, L' ');
			}
			break;
		}
		default:	// unknown conversion: copy it through
			for (const wchar_t *p = specStart; p < fmt; ++p) out.put(*p);
			break;
		}
	}
	return (int)out.len;
}

int vswprintf(wchar_t *buf, size_t n, const wchar_t *fmt, va_list ap)
{
	WOut out = { buf, n, 0, NULL };
	va_list cp; va_copy(cp, ap);
	int r = wformat(out, fmt, cp);
	va_end(cp);
	if (buf && n) buf[out.len < n ? out.len : n - 1] = 0;
	return (size_t)r < n ? r : -1;	// ISO/MSVC: negative when it didn't fit
}
int swprintf(wchar_t *buf, size_t n, const wchar_t *fmt, ...)
{
	va_list ap; va_start(ap, fmt);
	int r = vswprintf(buf, n, fmt, ap);
	va_end(ap);
	return r;
}
int vfwprintf(FILE *f, const wchar_t *fmt, va_list ap)
{
	WOut out = { NULL, 0, 0, f };
	va_list cp; va_copy(cp, ap);
	int r = wformat(out, fmt, cp);
	va_end(cp);
	return r;
}
int fwprintf(FILE *f, const wchar_t *fmt, ...)
{
	va_list ap; va_start(ap, fmt);
	int r = vfwprintf(f, fmt, ap);
	va_end(ap);
	return r;
}
int vwprintf(const wchar_t *fmt, va_list ap) { return vfwprintf(stdout, fmt, ap); }
int wprintf(const wchar_t *fmt, ...)
{
	va_list ap; va_start(ap, fmt);
	int r = vfwprintf(stdout, fmt, ap);
	va_end(ap);
	return r;
}

// MSVC _vsnwprintf / _snwprintf: like vswprintf, but -1 on truncation without a guaranteed terminator
int _vsnwprintf(wchar_t *buf, size_t n, const wchar_t *fmt, va_list ap)
{
	WOut out = { buf, n + 1, 0, NULL };		// may fill all n units
	va_list cp; va_copy(cp, ap);
	int r = wformat(out, fmt, cp);
	va_end(cp);
	if ((size_t)r < n) buf[r] = 0;
	return (size_t)r <= n ? r : -1;
}
int _snwprintf(wchar_t *buf, size_t n, const wchar_t *fmt, ...)
{
	va_list ap; va_start(ap, fmt);
	int r = _vsnwprintf(buf, n, fmt, ap);
	va_end(ap);
	return r;
}

// swscanf: narrow both sides and use vsscanf. Only numeric conversions are supported (the game's one
// use parses numbers); a %s/%c/%[ in the format makes it fail rather than write narrow text into wide buffers.
int vswscanf(const wchar_t *s, const wchar_t *fmt, va_list ap)
{
	for (const wchar_t *p = fmt; *p; ++p)
		if (*p == L'%' && p[1] != L'%')
		{
			const wchar_t *q = p + 1;
			while (*q && !wcschr(L"diouxXeEfgGaAspncS[", *q)) ++q;
			if (*q && wcschr(L"scS[", *q)) { errno = EINVAL; return -1; }
		}
	std::string ns = compat::to_utf8(s), nf = compat::to_utf8(fmt);
	return vsscanf(ns.c_str(), nf.c_str(), ap);
}
int swscanf(const wchar_t *s, const wchar_t *fmt, ...)
{
	va_list ap; va_start(ap, fmt);
	int r = vswscanf(s, fmt, ap);
	va_end(ap);
	return r;
}

// ---------------------------------------------------------------- wide stdio (MSVC text mode: UTF-8 bytes in the
// file, "\r\n" read as "\n"; code points beyond the BMP become U+FFFD, as one wchar_t can't hold them)
wint_t fgetwc(FILE *f)
{
	int c = getc(f);
	if (c == EOF) return WEOF;
	if (c == '\r')
	{
		int n = getc(f);
		if (n == '\n') return L'\n';
		if (n != EOF) ungetc(n, f);
		return L'\r';
	}
	if (c < 0x80) return (wint_t)c;
	unsigned char buf[4] = { (unsigned char)c };
	size_t len = (c & 0xE0) == 0xC0 ? 2 : (c & 0xF0) == 0xE0 ? 3 : (c & 0xF8) == 0xF0 ? 4 : 1;
	for (size_t i = 1; i < len; i++)
	{
		int n = getc(f);
		if (n == EOF || (n & 0xC0) != 0x80) { if (n != EOF) ungetc(n, f); len = i; break; }
		buf[i] = (unsigned char)n;
	}
	uint32_t cp;
	compat::utf8_decode(buf, len, &cp);
	return (wint_t)(cp > 0xFFFF ? 0xFFFD : cp);
}
wint_t getwc(FILE *f) { return fgetwc(f); }
wint_t getwchar(void) { return fgetwc(stdin); }
wint_t ungetwc(wint_t c, FILE *f)
{
	if (c == WEOF) return WEOF;
	char buf[4];
	size_t n = compat::utf8_encode((uint32_t)c, buf);
	while (n--) if (ungetc((unsigned char)buf[n], f) == EOF) return WEOF;	// only one byte is guaranteed; enough for ASCII
	return c;
}
wchar_t *fgetws(wchar_t *buf, int n, FILE *f)
{
	if (n <= 0) return NULL;
	int i = 0;
	while (i < n - 1)
	{
		wint_t c = fgetwc(f);
		if (c == WEOF) break;
		buf[i++] = (wchar_t)c;
		if (c == L'\n') break;
	}
	if (i == 0) return NULL;
	buf[i] = 0;
	return buf;
}
wint_t fputwc(wchar_t c, FILE *f)
{
	char buf[4];
	size_t n = compat::utf8_encode((uint32_t)(wunit)c, buf);
	return fwrite(buf, 1, n, f) == n ? (wint_t)(wunit)c : WEOF;
}
wint_t putwc(wchar_t c, FILE *f) { return fputwc(c, f); }
wint_t putwchar(wchar_t c) { return fputwc(c, stdout); }
int fputws(const wchar_t *s, FILE *f)
{
	std::string u = compat::to_utf8(s);
	return fwrite(u.data(), 1, u.size(), f) == u.size() ? 0 : -1;
}

// ---------------------------------------------------------------- files
FILE *_wfopen(const wchar_t *name, const wchar_t *mode)
{
	return compat_fopen_utf8(compat::to_utf8(name).c_str(), compat::to_utf8(mode).c_str());
}

} // extern "C"
