// macport: the phone's ETC2/EAC encoders (patches/dxmt/files/dxmt_etc.cpp, DXMT's own, namespace renamed) for the
// launcher's IMPORT MOD (launcher.mm, 2026-10-27), and what tools/etcconv/etcconv.cpp makes of them for
// tools/make_mod_rpf.py: community textures that come uncompressed (2048 x 2048 x 32 bits: 21 MB with its mips) or
// larger than any page the game makes room for are encoded the way tools/etc_convert.py marks converted textures (the
// BC layout: DXT5's 16-byte blocks for EDX5, DXT1's 8-byte ones for EDX1), which DXMT uploads as they are.
#define dxmt compat_etc
#include "dxmt_etc.cpp"	// patches/dxmt/files: build.py and the launcher harness put it on the include path
#undef dxmt
#include <algorithm>
#include <vector>

namespace compat_etc {
namespace {

struct EncodeRows {
	const uint8_t *rgba;	// w x h texels, R G B A
	uint8_t *dst;
	uint32_t w, h, blocksX;
	bool alpha;
};

void EncodeRow(void *ctx, size_t by)
{
	const EncodeRows &j = *(const EncodeRows *)ctx;
	uint8_t texels[64];
	int16_t a[16];
	uint8_t *out = j.dst + by * j.blocksX * (j.alpha ? 16 : 8);
	for (uint32_t bx = 0; bx < j.blocksX; bx++)
	{
		for (int t = 0; t < 16; t++)	// edge blocks repeat the last row / column
		{
			const uint32_t x = std::min(bx * 4 + (t & 3), j.w - 1), y = std::min((uint32_t)by * 4 + (t >> 2), j.h - 1);
			const uint8_t *p = j.rgba + ((size_t)y * j.w + x) * 4;
			texels[t * 4] = p[0], texels[t * 4 + 1] = p[1], texels[t * 4 + 2] = p[2];
			texels[t * 4 + 3] = j.alpha ? p[3] : 255;
			a[t] = p[3];
		}
		if (j.alpha)	// EAC RGBA8 as dxmt_etc.cpp makes it from BC3: alpha block, then the colour block
		{
			etc_encode_eac(a, out, 0);
			etc_encode_rgb(texels, out + 8, false);
			out += 16;
		}
		else	// ETC2 RGB8A1, as from BC1 (alpha below 128: a transparent texel)
		{
			etc_encode_rgb(texels, out, true);
			out += 8;
		}
	}
}

// cur (w x h RGBA texels) halved `skip` times, then `mips` levels encoded into dst, each box-filtered from the one
// before; returns the bytes written
size_t EncodeChain(std::vector<uint8_t> &cur, uint32_t w, uint32_t h, uint8_t *dst, uint32_t mips, uint32_t skip, bool alpha)
{
	std::vector<uint8_t> next;
	size_t offset = 0;
	for (uint32_t m = 0; m < skip + mips; m++)
	{
		if (m >= skip)
		{
			EncodeRows job = { cur.data(), dst + offset, w, h, (w + 3) / 4, alpha };
			dispatch_apply_f((h + 3) / 4, DISPATCH_APPLY_AUTO, &job, EncodeRow);
			offset += (size_t)job.blocksX * ((h + 3) / 4) * (alpha ? 16 : 8);
		}
		if (m + 1 == skip + mips) break;
		const uint32_t nw = std::max(1u, w / 2), nh = std::max(1u, h / 2);
		next.assign((size_t)nw * nh * 4, 0);
		for (uint32_t y = 0; y < nh; y++)
			for (uint32_t x = 0; x < nw; x++)
			{
				const uint32_t x0 = std::min(x * 2, w - 1), x1 = std::min(x * 2 + 1, w - 1);
				const uint32_t y0 = std::min(y * 2, h - 1), y1 = std::min(y * 2 + 1, h - 1);
				for (int c = 0; c < 4; c++)
					next[((size_t)y * nw + x) * 4 + c] = (uint8_t)((cur[((size_t)y0 * w + x0) * 4 + c] + cur[((size_t)y0 * w + x1) * 4 + c] +
					                                                cur[((size_t)y1 * w + x0) * 4 + c] + cur[((size_t)y1 * w + x1) * 4 + c] + 2) / 4);
			}
		cur.swap(next);
		w = nw, h = nh;
	}
	return offset;
}

}  // namespace

// An uncompressed texture's top mip (D3DFMT_A8R8G8B8 / X8R8G8B8: B, G, R, A bytes, rows `pitch` apart; opaque: the
// fourth byte means nothing) as EDX5's blocks (alpha) or EDX1's, halved `skip` times, `mips` levels
size_t EncodeBgraTexture(const uint8_t *src, uint32_t pitch, uint8_t *dst, uint32_t width, uint32_t height, uint32_t mips,
                         uint32_t skip, bool alpha, bool opaque)
{
	std::vector<uint8_t> cur((size_t)width * height * 4);
	for (uint32_t y = 0; y < height; y++)
		for (uint32_t x = 0; x < width; x++)
		{
			const uint8_t *p = src + (size_t)y * pitch + (size_t)x * 4;
			uint8_t *q = &cur[((size_t)y * width + x) * 4];
			q[0] = p[2], q[1] = p[1], q[2] = p[0], q[3] = opaque ? 255 : p[3];
		}
	return EncodeChain(cur, width, height, dst, mips, skip, alpha);
}

// The same from a BC texture's top mip (kind: 1/2/3/7 = BC1/2/3/7); 0 for another kind
size_t EncodeBcTexture(const uint8_t *src, int kind, uint8_t *dst, uint32_t width, uint32_t height, uint32_t mips, uint32_t skip,
                       bool alpha)
{
	if (kind != 1 && kind != 2 && kind != 3 && kind != 7) return 0;
	std::vector<uint8_t> cur((size_t)width * height * 4);
	const uint32_t bx = (width + 3) / 4, by = (height + 3) / 4, blockBytes = bcn_block_bytes(kind);
	uint8_t texels[64];
	for (uint32_t j = 0; j < by; j++)
		for (uint32_t i = 0; i < bx; i++)
		{
			const uint8_t *b = src + ((size_t)j * bx + i) * blockBytes;
			switch (kind)
			{
			case 1: bcn_bc1_block(b, texels, true); break;
			case 2: bcn_bc2_block(b, texels); break;
			case 3: bcn_bc3_block(b, texels); break;
			default: bcn_bc7_block(b, texels); break;
			}
			for (int t = 0; t < 16; t++)
			{
				const uint32_t x = i * 4 + (t & 3), y = j * 4 + (t >> 2);
				if (x < width && y < height) memcpy(&cur[((size_t)y * width + x) * 4], texels + t * 4, 4);
			}
		}
	return EncodeChain(cur, width, height, dst, mips, skip, alpha);
}

}  // namespace compat_etc
