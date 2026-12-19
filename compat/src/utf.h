// UTF-8 <-> UTF-16 conversion for the compat runtime (wchar_t is 16-bit in this build).
// Invalid UTF-8 bytes are taken as Latin-1 code points (what MSVC's "C" locale mbstowcs does with every
// byte), so ASCII and Latin-1 text survive; unpaired surrogates become U+FFFD in UTF-8.
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string>

namespace compat {

// Decode one code point from UTF-8 at s (n bytes available). Returns bytes consumed (>= 1).
size_t utf8_decode(const unsigned char *s, size_t n, uint32_t *cp);
// Encode cp as UTF-8 into out (>= 4 bytes). Returns bytes written.
size_t utf8_encode(uint32_t cp, char *out);

// NUL-terminated conversions. len = (size_t)-1 means "until NUL".
std::string to_utf8(const char16_t *s, size_t len = (size_t)-1);
std::u16string to_utf16(const char *s, size_t len = (size_t)-1);

inline std::string to_utf8(const wchar_t *s, size_t len = (size_t)-1) { return to_utf8(reinterpret_cast<const char16_t *>(s), len); }

// Bounded conversions with C-library semantics.
// utf16 -> utf8 into dst (capacity dstCap bytes, no NUL written); returns bytes needed/written,
// never splitting a sequence: stops early if the next one doesn't fit.
size_t utf16_to_utf8_bounded(const char16_t *src, char *dst, size_t dstCap, const char16_t **stoppedAt);
// utf8 -> utf16 into dst (capacity dstCap units, no NUL written); returns units needed/written.
size_t utf8_to_utf16_bounded(const char *src, char16_t *dst, size_t dstCap, const char **stoppedAt);

// 2026-11-05: the game's own text (UTF-8) with what isn't whole UTF-8 left out (a character cut by a fixed-size copy),
// for the UIKit overlays: unlike the Win32 conversions above, a broken byte is dropped, not read as Latin-1
std::string utf8_repair(const char *s, size_t n);

} // namespace compat
