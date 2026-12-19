#include "utf.h"

namespace compat {

size_t utf8_decode(const unsigned char *s, size_t n, uint32_t *cp)
{
	unsigned char c = s[0];
	if (c < 0x80) { *cp = c; return 1; }
	size_t len; uint32_t v, min;
	if ((c & 0xE0) == 0xC0) { len = 2; v = c & 0x1F; min = 0x80; }
	else if ((c & 0xF0) == 0xE0) { len = 3; v = c & 0x0F; min = 0x800; }
	else if ((c & 0xF8) == 0xF0) { len = 4; v = c & 0x07; min = 0x10000; }
	else { *cp = c; return 1; }		// stray continuation / invalid lead: Latin-1
	if (len > n) { *cp = c; return 1; }
	for (size_t i = 1; i < len; i++)
	{
		if ((s[i] & 0xC0) != 0x80) { *cp = c; return 1; }
		v = (v << 6) | (s[i] & 0x3F);
	}
	if (v < min || v > 0x10FFFF || (v >= 0xD800 && v <= 0xDFFF)) { *cp = c; return 1; }
	*cp = v;
	return len;
}

size_t utf8_encode(uint32_t cp, char *out)
{
	if (cp < 0x80) { out[0] = (char)cp; return 1; }
	if (cp < 0x800) { out[0] = (char)(0xC0 | (cp >> 6)); out[1] = (char)(0x80 | (cp & 0x3F)); return 2; }
	if (cp >= 0xD800 && cp <= 0xDFFF) cp = 0xFFFD;
	if (cp < 0x10000) { out[0] = (char)(0xE0 | (cp >> 12)); out[1] = (char)(0x80 | ((cp >> 6) & 0x3F)); out[2] = (char)(0x80 | (cp & 0x3F)); return 3; }
	if (cp > 0x10FFFF) cp = 0xFFFD;
	if (cp == 0xFFFD) return utf8_encode(cp, out);
	out[0] = (char)(0xF0 | (cp >> 18)); out[1] = (char)(0x80 | ((cp >> 12) & 0x3F));
	out[2] = (char)(0x80 | ((cp >> 6) & 0x3F)); out[3] = (char)(0x80 | (cp & 0x3F));
	return 4;
}

// Next code point of UTF-16 at *p (end bounds the read); advances *p.
static uint32_t next16(const char16_t *&p, const char16_t *end)
{
	uint32_t c = *p++;
	if (c >= 0xD800 && c <= 0xDBFF && p < end && *p >= 0xDC00 && *p <= 0xDFFF)
		return 0x10000 + ((c - 0xD800) << 10) + (*p++ - 0xDC00);
	return c;	// unpaired surrogates are encoded as U+FFFD by utf8_encode
}

std::string to_utf8(const char16_t *s, size_t len)
{
	std::string out;
	if (!s) return out;
	if (len == (size_t)-1) { len = 0; while (s[len]) len++; }
	out.reserve(len);
	const char16_t *p = s, *end = s + len;
	char buf[4];
	while (p < end) out.append(buf, utf8_encode(next16(p, end), buf));
	return out;
}

std::u16string to_utf16(const char *s, size_t len)
{
	std::u16string out;
	if (!s) return out;
	if (len == (size_t)-1) len = __builtin_strlen(s);
	out.reserve(len);
	const unsigned char *p = (const unsigned char *)s, *end = p + len;
	while (p < end)
	{
		uint32_t cp;
		p += utf8_decode(p, (size_t)(end - p), &cp);
		if (cp >= 0x10000) { cp -= 0x10000; out.push_back((char16_t)(0xD800 + (cp >> 10))); out.push_back((char16_t)(0xDC00 + (cp & 0x3FF))); }
		else out.push_back((char16_t)cp);
	}
	return out;
}

size_t utf16_to_utf8_bounded(const char16_t *src, char *dst, size_t dstCap, const char16_t **stoppedAt)
{
	size_t n = 0;
	const char16_t *p = src;
	const char16_t *end = src; while (*end) end++;
	char buf[4];
	while (p < end)
	{
		const char16_t *q = p;
		size_t k = utf8_encode(next16(q, end), buf);
		if (dst)
		{
			if (n + k > dstCap) break;
			for (size_t i = 0; i < k; i++) dst[n + i] = buf[i];
		}
		n += k;
		p = q;
	}
	if (stoppedAt) *stoppedAt = p;
	return n;
}

size_t utf8_to_utf16_bounded(const char *src, char16_t *dst, size_t dstCap, const char **stoppedAt)
{
	size_t n = 0;
	const unsigned char *p = (const unsigned char *)src;
	const unsigned char *end = p + __builtin_strlen(src);
	while (p < end)
	{
		uint32_t cp;
		size_t used = utf8_decode(p, (size_t)(end - p), &cp);
		size_t k = cp >= 0x10000 ? 2 : 1;
		if (dst)
		{
			if (n + k > dstCap) break;
			if (k == 2) { uint32_t v = cp - 0x10000; dst[n] = (char16_t)(0xD800 + (v >> 10)); dst[n + 1] = (char16_t)(0xDC00 + (v & 0x3FF)); }
			else dst[n] = (char16_t)cp;
		}
		n += k;
		p += used;
	}
	if (stoppedAt) *stoppedAt = (const char *)p;
	return n;
}

// 2026-11-05: whole UTF-8 sequences kept, any other byte left out (utf8_decode reads those as Latin-1)
std::string utf8_repair(const char *s, size_t n)
{
	std::string out;
	out.reserve(n);
	const unsigned char *u = (const unsigned char *)s;
	for (size_t i = 0; i < n;)
	{
		uint32_t cp;
		const size_t len = utf8_decode(u + i, n - i, &cp);
		if (len > 1 || u[i] < 0x80) out.append(s + i, len);	// a whole sequence (a broken one comes back as 1 byte >= 0x80)
		i += len;
	}
	return out;
}

} // namespace compat
