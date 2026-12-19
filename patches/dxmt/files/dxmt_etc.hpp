/* macport: BC -> ETC2/EAC transcoding for GPUs that can't sample BC but sample ETC2/EAC (iPhone A15).
 *
 * Every target block has the size of its source block, so a transcoded subresource keeps the BC layout (row pitch,
 * block rows, copies between textures):
 *   BC1          -> ETC2 RGB8A1 (8 bytes, punch-through alpha like BC1's 3-colour mode)
 *   BC2/BC3/BC7  -> EAC RGBA8   (16 bytes: EAC alpha + ETC2 RGB)
 *   BC4 u/s      -> EAC R11     (8 bytes)
 *   BC5 u/s      -> EAC RG11    (16 bytes)
 * BC6H has no ETC2/EAC counterpart and isn't covered (dxmt_bcn.hpp kinds: 1/2/3/7, 4/5 unsigned, 14/15 signed).
 * The encoders favour speed (uploads happen while the game streams): ETC2 individual/differential modes with the
 * best modifier table per half-block (ranked by each pixel's weighted offset from the base colour, exact unless a
 * channel clamps), EAC with a per-table range fit plus a small refinement (blocks of one value skip the search).
 * The time it takes goes to the log every 10 s ("[macport] etc:"), with the uploads that arrived already converted.
 */
#pragma once
#include <cstddef>
#include <cstdint>

namespace dxmt {

bool etc_can_transcode(int kind);

/* One subresource: `src` holds BC blocks at `src_pitch` bytes per row of blocks, `dst` receives the ETC2/EAC blocks
 * at `dst_pitch` (0 = same as src_pitch). Large images are spread over the CPU cores. */
void etc_transcode_image(
    const uint8_t *src, size_t src_pitch, uint8_t *dst, size_t dst_pitch, uint32_t width, uint32_t height, int kind
);

/* An upload of blocks that tools/etc_convert.py already converted (the game's marker formats, batch 48): only counted,
 * for the same log line. */
void etc_account_preconverted(uint32_t width, uint32_t height);

/* Single blocks (also used by tests). `rgba` is 16 texels, row-major (t = y * 4 + x). */
void etc_encode_rgb(const uint8_t rgba[64], uint8_t out[8], bool punchthrough);
/* EAC: mode 0 = alpha of EAC RGBA8 (values 0..255), 1 = unsigned R11 (0..2047), 2 = signed R11 (-1023..1023). */
void etc_encode_eac(const int16_t values[16], uint8_t out[8], int mode);

} // namespace dxmt
