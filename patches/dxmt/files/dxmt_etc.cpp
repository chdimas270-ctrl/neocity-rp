/* macport: BC -> ETC2/EAC transcoding, see dxmt_etc.hpp. Bit layouts follow the ETC2/EAC specification (OpenGL ES
 * 3.0 annex C): blocks are big-endian 64-bit words; ETC2 pixel indices are two 16-bit planes (MSB plane first) with
 * pixel (x, y) at bit x * 4 + y; EAC indices are 3 bits each, pixel (0, 0) in the most significant bits, then down
 * the columns. */
#include "dxmt_etc.hpp"
#include "dxmt_bcn.hpp"
#include <dispatch/dispatch.h>
#include <atomic>
#include <climits>
#include <cstdio>
#include <time.h>
#include <cmath>
#include <cstring>

namespace dxmt {

namespace {

/* ---- ETC2 RGB ------------------------------------------------------------------------------------------------- */

const int kEtcTable[8][2] = {{2, 8}, {5, 17}, {9, 29}, {13, 42}, {18, 60}, {24, 80}, {33, 106}, {47, 183}};
/* squared-error weights per channel (roughly luma) */
const int kWeight[3] = {3, 6, 1};
const int kWeightSum = 10;

inline int clamp255(int v) { return v < 0 ? 0 : (v > 255 ? 255 : v); }

/* pixel index -> modifier. Index 0 = +a, 1 = +b, 2 = -a, 3 = -b. In a punch-through block whose opaque bit is clear,
 * 0 = no modifier, 1 = +b, 2 = transparent, 3 = -b. */
inline int Modifier(int table, int index, bool nonopaque) {
  if (nonopaque)
    return index == 1 ? kEtcTable[table][1] : (index == 3 ? -kEtcTable[table][1] : 0);
  switch (index) {
  case 0: return kEtcTable[table][0];
  case 1: return kEtcTable[table][1];
  case 2: return -kEtcTable[table][0];
  default: return -kEtcTable[table][1];
  }
}

/* the 8 pixels (t = y * 4 + x) of half-block s for each flip: flip 0 splits left|right, flip 1 top|bottom */
struct HalfBlocks {
  int px[2][2][8];
  HalfBlocks() {
    for (int flip = 0; flip < 2; flip++) {
      int n[2] = {0, 0};
      for (int y = 0; y < 4; y++)
        for (int x = 0; x < 4; x++) {
          const int s = flip ? (y >= 2) : (x >= 2);
          px[flip][s][n[s]++] = y * 4 + x;
        }
    }
  }
};
const HalfBlocks kHalf;

struct HalfFit {
  long long err;
  int table;
  uint8_t idx[8];
};

/* Best table and pixel indices for one half-block around base colour c.
 *
 * A modifier adds the same value m to all three channels, so (unclamped) a pixel's weighted squared error is
 * W * (m - L)^2 + K, with L its weighted mean offset from c and K independent of m: ranking the tables by
 * sum (m - L)^2, each pixel taking the modifier nearest to L, is exact. Only clamping at 0/255 breaks that, so the
 * exact search (every modifier, with clamping) runs only where c +- the table's largest modifier leaves the range. */
HalfFit FitHalf(const uint8_t *rgba, const int *px, const int c[3], bool punchthrough, bool nonopaque) {
  float lum[8];
  bool transparent[8];
  int cmin = c[0], cmax = c[0];
  for (int ch = 1; ch < 3; ch++) {
    cmin = c[ch] < cmin ? c[ch] : cmin;
    cmax = c[ch] > cmax ? c[ch] : cmax;
  }
  for (int k = 0; k < 8; k++) {
    const uint8_t *p = rgba + px[k] * 4;
    transparent[k] = punchthrough && p[3] < 128;
    lum[k] = (float)(kWeight[0] * (p[0] - c[0]) + kWeight[1] * (p[1] - c[1]) + kWeight[2] * (p[2] - c[2])) /
             (float)kWeightSum;
  }
  float approx[8];
  for (int t = 0; t < 8; t++) {
    const float a = (float)kEtcTable[t][0], b = (float)kEtcTable[t][1], mid = (a + b) * 0.5f;
    float e = 0;
    for (int k = 0; k < 8; k++) {
      if (transparent[k])
        continue;
      const float l = fabsf(lum[k]);
      float d;
      if (nonopaque) /* 0, +b, -b */
        d = l < b * 0.5f ? l : l - b;
      else
        d = l - (l < mid ? a : b);
      e += d * d;
    }
    approx[t] = e;
  }
  int cand[2] = {0, 1};
  if (approx[1] < approx[0]) { cand[0] = 1; cand[1] = 0; }
  for (int t = 2; t < 8; t++) {
    if (approx[t] < approx[cand[0]]) { cand[1] = cand[0]; cand[0] = t; }
    else if (approx[t] < approx[cand[1]]) cand[1] = t;
  }
  HalfFit best;
  best.err = LLONG_MAX;
  for (int ci = 0; ci < 2; ci++) {
    const int t = cand[ci];
    const int big = kEtcTable[t][1];
    const bool clamps = cmin - big < 0 || cmax + big > 255;
    if (ci == 1 && !clamps)
      break; /* unclamped, the ranking above is exact: the runner-up can't win */
    const float a = (float)kEtcTable[t][0], b = (float)big, mid = (a + b) * 0.5f;
    HalfFit fit;
    fit.err = 0;
    fit.table = t;
    for (int k = 0; k < 8; k++) {
      if (transparent[k]) {
        fit.idx[k] = 2;
        continue;
      }
      const uint8_t *p = rgba + px[k] * 4;
      int bi;
      if (!clamps) {
        const float l = lum[k];
        if (nonopaque)
          bi = l > b * 0.5f ? 1 : (l < -b * 0.5f ? 3 : 0);
        else
          bi = l >= 0 ? (l < mid ? 0 : 1) : (-l < mid ? 2 : 3);
      } else {
        long long be = LLONG_MAX;
        bi = 0;
        for (int i = 0; i < 4; i++) {
          if (nonopaque && i == 2)
            continue;
          const int m = Modifier(t, i, nonopaque);
          long long e = 0;
          for (int ch = 0; ch < 3; ch++) {
            const int d = p[ch] - clamp255(c[ch] + m);
            e += (long long)kWeight[ch] * d * d;
          }
          if (e < be) { be = e; bi = i; }
        }
      }
      const int m = Modifier(t, bi, nonopaque);
      long long e = 0;
      for (int ch = 0; ch < 3; ch++) {
        const int d = p[ch] - clamp255(c[ch] + m);
        e += (long long)kWeight[ch] * d * d;
      }
      fit.idx[k] = (uint8_t)bi;
      fit.err += e;
    }
    if (fit.err < best.err)
      best = fit;
  }
  return best;
}

inline int Expand4(int v) { return (v << 4) | v; }
inline int Expand5(int v) { return (v << 3) | (v >> 2); }
inline int Quant(float v, int maxq) {
  int q = (int)lrintf(v * maxq / 255.0f);
  return q < 0 ? 0 : (q > maxq ? maxq : q);
}

struct RgbCandidate {
  long long err = LLONG_MAX;
  bool diff;
  int flip;
  int q[2][3]; /* 4-bit (individual) or 5-bit (differential) base colours */
  HalfFit half[2];
};

void PackRgb(const RgbCandidate &c, bool punchthrough, bool opaque, uint8_t out[8]) {
  if (c.diff) {
    for (int ch = 0; ch < 3; ch++) {
      const int d = c.q[1][ch] - c.q[0][ch];
      out[ch] = (uint8_t)((c.q[0][ch] << 3) | (d & 7));
    }
  } else {
    for (int ch = 0; ch < 3; ch++)
      out[ch] = (uint8_t)((c.q[0][ch] << 4) | c.q[1][ch]);
  }
  const int diffbit = punchthrough ? (opaque ? 1 : 0) : (c.diff ? 1 : 0);
  out[3] = (uint8_t)((c.half[0].table << 5) | (c.half[1].table << 2) | (diffbit << 1) | c.flip);
  uint32_t msb = 0, lsb = 0;
  for (int s = 0; s < 2; s++)
    for (int k = 0; k < 8; k++) {
      const int t = kHalf.px[c.flip][s][k];
      const int x = t & 3, y = t >> 2, bit = x * 4 + y;
      const int idx = c.half[s].idx[k];
      msb |= (uint32_t)(idx >> 1) << bit;
      lsb |= (uint32_t)(idx & 1) << bit;
    }
  const uint32_t word = (msb << 16) | lsb;
  out[4] = (uint8_t)(word >> 24);
  out[5] = (uint8_t)(word >> 16);
  out[6] = (uint8_t)(word >> 8);
  out[7] = (uint8_t)word;
}

/* ---- EAC ------------------------------------------------------------------------------------------------------ */

const int kEacTable[16][8] = {
    {-3, -6, -9, -15, 2, 5, 8, 14}, {-3, -7, -10, -13, 2, 6, 9, 12}, {-2, -5, -8, -13, 1, 4, 7, 12},
    {-2, -4, -6, -13, 1, 3, 5, 12}, {-3, -6, -8, -12, 2, 5, 7, 11},  {-3, -7, -9, -11, 2, 6, 8, 10},
    {-4, -7, -8, -11, 3, 6, 7, 10}, {-3, -5, -8, -11, 2, 4, 7, 10},  {-2, -6, -8, -10, 1, 5, 7, 9},
    {-2, -5, -8, -10, 1, 4, 7, 9},  {-2, -4, -8, -10, 1, 3, 7, 9},   {-2, -5, -7, -10, 1, 4, 6, 9},
    {-3, -4, -7, -10, 2, 3, 6, 9},  {-1, -2, -3, -10, 0, 1, 2, 9},   {-4, -6, -8, -9, 3, 5, 7, 8},
    {-3, -5, -7, -9, 2, 4, 6, 8},
};

struct EacMode {
  int scale, offset, lo, hi, base_lo, base_hi;
};
/* decoded = clamp(base * scale + offset + modifier * multiplier * scale, lo, hi) */
const EacMode kEacModes[3] = {{1, 0, 0, 255, 0, 255}, {8, 4, 0, 2047, 0, 255}, {8, 0, -1023, 1023, -127, 127}};

inline int EacDecode(const EacMode &m, int base, int mult, int modifier) {
  int v = base * m.scale + m.offset + modifier * mult * m.scale;
  return v < m.lo ? m.lo : (v > m.hi ? m.hi : v);
}

/* Palette outer, pixels inner: the 16-pixel loops vectorise. */
long long EacError(const int16_t *v, const EacMode &mode, int table, int mult, int base, uint8_t *idx) {
  int best[16], bestk[16];
  const int p0 = EacDecode(mode, base, mult, kEacTable[table][0]);
  for (int i = 0; i < 16; i++) {
    const int d = v[i] - p0;
    best[i] = d * d;
    bestk[i] = 0;
  }
  for (int k = 1; k < 8; k++) {
    const int pk = EacDecode(mode, base, mult, kEacTable[table][k]);
    for (int i = 0; i < 16; i++) {
      const int d = v[i] - pk, e = d * d;
      const bool better = e < best[i];
      best[i] = better ? e : best[i];
      bestk[i] = better ? k : bestk[i];
    }
  }
  long long err = 0;
  for (int i = 0; i < 16; i++)
    err += best[i];
  if (idx)
    for (int i = 0; i < 16; i++)
      idx[i] = (uint8_t)bestk[i];
  return err;
}

/* ---- transcoding -------------------------------------------------------------------------------------------- */

void TranscodeBlock(const uint8_t *src, uint8_t *dst, int kind) {
  uint8_t texels[64];
  int16_t v[16];
  switch (kind) {
  case 1:
    bcn_bc1_block(src, texels, /*punchthrough=*/true);
    etc_encode_rgb(texels, dst, true);
    return;
  case 2: bcn_bc2_block(src, texels); break;
  case 3: bcn_bc3_block(src, texels); break;
  case 7: bcn_bc7_block(src, texels); break;
  case 4:
  case 5: {
    for (int c = 0; c < (kind == 5 ? 2 : 1); c++) {
      uint8_t r[16];
      bcn_scalar_block(src + c * 8, r);
      for (int i = 0; i < 16; i++)
        v[i] = (int16_t)((r[i] * 2047 + 127) / 255);
      etc_encode_eac(v, dst + c * 8, 1);
    }
    return;
  }
  case 14:
  case 15: {
    for (int c = 0; c < (kind == 15 ? 2 : 1); c++) {
      int8_t s[16];
      bcn_scalar_block_signed(src + c * 8, s);
      for (int i = 0; i < 16; i++)
        v[i] = (int16_t)lrintf(s[i] * 1023.0f / 127.0f);
      etc_encode_eac(v, dst + c * 8, 2);
    }
    return;
  }
  default:
    memset(dst, 0, 8);
    return;
  }
  /* BC2/BC3/BC7 -> EAC RGBA8: alpha block, then the colour block */
  for (int i = 0; i < 16; i++)
    v[i] = texels[i * 4 + 3];
  etc_encode_eac(v, dst, 0);
  etc_encode_rgb(texels, dst + 8, false);
}

struct TranscodeJob {
  const uint8_t *src;
  size_t src_pitch;
  uint8_t *dst;
  size_t dst_pitch;
  uint32_t blocks_x;
  uint32_t block_bytes;
  int kind;
};

void TranscodeRow(void *ctx, size_t row) {
  const TranscodeJob &j = *(const TranscodeJob *)ctx;
  const uint8_t *s = j.src + row * j.src_pitch;
  uint8_t *d = j.dst + row * j.dst_pitch;
  for (uint32_t bx = 0; bx < j.blocks_x; bx++)
    TranscodeBlock(s + (size_t)bx * j.block_bytes, d + (size_t)bx * j.block_bytes, j.kind);
}

} // namespace

bool etc_can_transcode(int kind) {
  switch (kind) {
  case 1: case 2: case 3: case 4: case 5: case 7: case 14: case 15: return true;
  default: return false;
  }
}

void etc_encode_rgb(const uint8_t rgba[64], uint8_t out[8], bool punchthrough) {
  bool any_transparent = false;
  if (punchthrough)
    for (int t = 0; t < 16; t++)
      any_transparent |= rgba[t * 4 + 3] < 128;
  const bool nonopaque = punchthrough && any_transparent;

  RgbCandidate best;
  for (int flip = 0; flip < 2; flip++) {
    float avg[2][3];
    int counts[2];
    for (int s = 0; s < 2; s++) {
      float sum[3] = {0, 0, 0};
      int n = 0;
      for (int k = 0; k < 8; k++) {
        const uint8_t *p = rgba + kHalf.px[flip][s][k] * 4;
        if (punchthrough && p[3] < 128)
          continue;
        sum[0] += p[0]; sum[1] += p[1]; sum[2] += p[2];
        n++;
      }
      counts[s] = n;
      for (int ch = 0; ch < 3; ch++)
        avg[s][ch] = n ? sum[ch] / n : 0.0f;
    }
    for (int s = 0; s < 2; s++)
      if (!counts[s] && counts[1 - s])
        for (int ch = 0; ch < 3; ch++)
          avg[s][ch] = avg[1 - s][ch];

    /* differential mode first; individual mode (no punch-through variant) only when the half-block colours are too
       far apart for differential's 3-bit deltas */
    bool clamped = false;
    for (int ch = 0; ch < 3 && !punchthrough; ch++) {
      const int q0 = Quant(avg[0][ch], 31), d = Quant(avg[1][ch], 31) - q0;
      clamped |= d < -4 || d > 3;
    }
    for (int diff = 1; diff >= (clamped ? 0 : 1); diff--) {
      RgbCandidate c;
      c.diff = diff;
      c.flip = flip;
      int base[2][3];
      for (int ch = 0; ch < 3; ch++) {
        if (diff) {
          const int q0 = Quant(avg[0][ch], 31);
          int d = Quant(avg[1][ch], 31) - q0;
          const int dmin = q0 - 4 < 0 ? -q0 : -4, dmax = q0 + 3 > 31 ? 31 - q0 : 3;
          d = d < dmin ? dmin : (d > dmax ? dmax : d);
          c.q[0][ch] = q0;
          c.q[1][ch] = q0 + d;
          base[0][ch] = Expand5(c.q[0][ch]);
          base[1][ch] = Expand5(c.q[1][ch]);
        } else {
          c.q[0][ch] = Quant(avg[0][ch], 15);
          c.q[1][ch] = Quant(avg[1][ch], 15);
          base[0][ch] = Expand4(c.q[0][ch]);
          base[1][ch] = Expand4(c.q[1][ch]);
        }
      }
      c.err = 0;
      for (int s = 0; s < 2; s++) {
        c.half[s] = FitHalf(rgba, kHalf.px[flip][s], base[s], punchthrough, nonopaque);
        c.err += c.half[s].err;
      }
      if (c.err < best.err)
        best = c;
    }
  }
  PackRgb(best, punchthrough, !nonopaque, out);
}

void etc_encode_eac(const int16_t values[16], uint8_t out[8], int mode_index) {
  const EacMode &mode = kEacModes[mode_index];
  int mn = values[0], mx = values[0];
  for (int i = 1; i < 16; i++) {
    mn = values[i] < mn ? values[i] : mn;
    mx = values[i] > mx ? values[i] : mx;
  }
  auto clamp_base = [&](int b) { return b < mode.base_lo ? mode.base_lo : (b > mode.base_hi ? mode.base_hi : b); };
  if (mn == mx) {
    /* one value (opaque alpha, a flat channel): table 13 has a 0 modifier; base nearest to it, multiplier 1 */
    const int b = clamp_base((int)lrintf((float)(mn - mode.offset) / (float)mode.scale));
    uint8_t idx[16];
    EacError(values, mode, 13, 1, b, idx);
    out[0] = (uint8_t)b;
    out[1] = (uint8_t)((1 << 4) | 13);
    uint64_t bits = 0;
    for (int x = 0; x < 4; x++)
      for (int y = 0; y < 4; y++)
        bits = (bits << 3) | idx[y * 4 + x];
    for (int i = 0; i < 6; i++)
      out[2 + i] = (uint8_t)(bits >> (40 - 8 * i));
    return;
  }
  long long best = LLONG_MAX;
  int bt = 0, bm = 1, bb = 0;
  for (int t = 0; t < 16; t++) {
    const int lo = kEacTable[t][3], hi = kEacTable[t][7];
    int m = (int)lrintf((float)(mx - mn) / (float)((hi - lo) * mode.scale));
    m = m < 1 ? 1 : (m > 15 ? 15 : m);
    const int b = clamp_base(
        (int)lrintf(((mn + mx) * 0.5f - mode.offset) / mode.scale - (lo + hi) * m * 0.5f));
    const long long e = EacError(values, mode, t, m, b, nullptr);
    if (e < best) { best = e; bt = t; bm = m; bb = b; }
  }
  /* refine around the best fit: its four neighbours (base +-1, multiplier +-1) */
  const int t = bt, m0 = bm, b0 = bb;
  static const int kStep[4][2] = {{0, -1}, {0, 1}, {-1, 0}, {1, 0}};
  for (int n = 0; n < 4 && best; n++) {
    const int m = m0 + kStep[n][0], b = clamp_base(b0 + kStep[n][1]);
    if (m < 1 || m > 15 || (m == m0 && b == b0))
      continue;
    const long long e = EacError(values, mode, t, m, b, nullptr);
    if (e < best) { best = e; bm = m; bb = b; }
  }
  uint8_t idx[16];
  EacError(values, mode, bt, bm, bb, idx);
  out[0] = (uint8_t)bb;  /* signed R11: the two's complement byte */
  out[1] = (uint8_t)((bm << 4) | bt);
  uint64_t bits = 0;
  for (int x = 0; x < 4; x++)
    for (int y = 0; y < 4; y++)
      bits = (bits << 3) | idx[y * 4 + x];
  for (int i = 0; i < 6; i++)
    out[2 + i] = (uint8_t)(bits >> (40 - 8 * i));
}

/* The cost, in the log every 10 s while textures stream: how many images and blocks, the time spent (wall clock: the
   big images use every core) and the longest single image. */
namespace {
std::atomic<uint64_t> s_images{0}, s_blocks{0}, s_ns{0}, s_max_ns{0}, s_window_start{0}, s_pre_images{0}, s_pre_blocks{0};
void Report(uint64_t now) {
  uint64_t start = s_window_start.load();
  if (!start) {
    s_window_start.compare_exchange_strong(start, now);
    return;
  }
  if (now - start >= 10000000000ull && s_window_start.compare_exchange_strong(start, now)) {
    fprintf(stderr, "[macport] etc: %llu images, %llu k blocks, %.0f ms transcoding in the last %.0f s (longest %.1f ms); "
            "%llu images, %llu k blocks arrived converted\n",
            (unsigned long long)s_images.exchange(0), (unsigned long long)(s_blocks.exchange(0) / 1000),
            s_ns.exchange(0) / 1e6, (now - start) / 1e9, s_max_ns.exchange(0) / 1e6,
            (unsigned long long)s_pre_images.exchange(0), (unsigned long long)(s_pre_blocks.exchange(0) / 1000));
  }
}
void Account(uint64_t blocks, uint64_t ns, uint64_t now) {
  s_images++;
  s_blocks += blocks;
  s_ns += ns;
  uint64_t m = s_max_ns.load();
  while (ns > m && !s_max_ns.compare_exchange_weak(m, ns)) {
  }
  Report(now);
}
} // namespace

void etc_account_preconverted(uint32_t width, uint32_t height) {
  s_pre_images++;
  s_pre_blocks += (uint64_t)((width + 3u) / 4u) * ((height + 3u) / 4u);
  Report(clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
}

void etc_transcode_image(
    const uint8_t *src, size_t src_pitch, uint8_t *dst, size_t dst_pitch, uint32_t width, uint32_t height, int kind
) {
  const uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  TranscodeJob j;
  j.src = src;
  j.src_pitch = src_pitch;
  j.dst = dst;
  j.dst_pitch = dst_pitch ? dst_pitch : src_pitch;
  j.blocks_x = (width + 3u) / 4u;
  j.block_bytes = bcn_block_bytes(kind);
  j.kind = kind;
  const uint32_t blocks_y = (height + 3u) / 4u;
  if ((uint64_t)j.blocks_x * blocks_y >= 1024)
    dispatch_apply_f(blocks_y, DISPATCH_APPLY_AUTO, &j, TranscodeRow);
  else
    for (uint32_t y = 0; y < blocks_y; y++)
      TranscodeRow(&j, y);
  const uint64_t t1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  Account((uint64_t)j.blocks_x * blocks_y, t1 - t0, t1);
}

} // namespace dxmt
