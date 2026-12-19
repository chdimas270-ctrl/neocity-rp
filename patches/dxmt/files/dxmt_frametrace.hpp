#pragma once
// macport: a one-frame render-pass trace, to find where a frame goes wrong on one GPU and not another.
//
// DXMT_FRAMETRACE=<seconds>: that long after the first submission, every render pass submitted in the next 100 ms
// gets a 16x16 patch from the middle of its first color attachment copied out after it. Two seconds later (the GPU
// has long finished) each patch is summarised on stderr:
//   [frametrace] cb 1234 pass 17 fmt 115 1688x780 l0 s0: mean r g b a | min .. | max .. | nan n inf n
// Run the same scene on two machines and the first pass whose numbers part ways is the culprit.
#include "Metal.hpp"
#include "dxmt_context.hpp"
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

namespace dxmt::frametrace {

struct Patch {
  WMT::Reference<WMT::Buffer> buffer;
  void *contents;
  uint64_t seq, vs, ps;
  unsigned pass, draws, format, width, height, level, slice, pw, ph, bpp;
  // the first vertices of the pass's last non-indexed draw, as the GPU had them right after the pass
  WMT::Reference<WMT::Buffer> vb_copy;
  void *vb_contents;
  unsigned vb_stride, vb_count;
  // the first 1 KB of the pixel shader's first constant buffer, as the GPU had them right after the pass (rows past 16
  // are printed for the DXMT_FRAMETRACE_PS shader only)
  WMT::Reference<WMT::Buffer> cb_copy;
  void *cb_contents;
  unsigned cb_length;
  uint32_t srv[8], srv_size[8]; // slot << 24 | 0x800000 | format, width << 16 | height
  unsigned nsrv;
  // up to 8x8 texels from the middle of each texture's mip 0, as the GPU had them right after the pass
  WMT::Reference<WMT::Buffer> srv_copy[8];
  void *srv_contents[8];
  unsigned srv_format[8], srv_pw[8], srv_ph[8], srv_bpp[8];
};

struct State {
  bool enabled = false;
  double delay = 0;
  std::chrono::steady_clock::time_point first, window_start, report_at;
  int phase = 0;    // 0 waiting, 1 capturing, 2 waiting to report, 3 done
  unsigned pass_in_cb = 0;
  WMT::Reference<WMT::Fence> fence;
  std::vector<Patch> patches;
  bool last_pushed = false; // whether the last after_end recorded a patch (note_srv attaches to it)
};

inline State &
state() {
  static State s = [] {
    State s;
    if (const char *e = getenv("DXMT_FRAMETRACE")) {
      s.enabled = true;
      s.delay = atof(e);
    }
    s.first = std::chrono::steady_clock::now();
    return s;
  }();
  return s;
}

inline unsigned
bytes_per_pixel(unsigned f) {
  switch (f) {
  case WMTPixelFormatA8Unorm: case WMTPixelFormatR8Unorm: case WMTPixelFormatR8Unorm_sRGB: case WMTPixelFormatR8Snorm:
  case WMTPixelFormatR8Uint: case WMTPixelFormatR8Sint:
    return 1;
  case WMTPixelFormatR16Unorm: case WMTPixelFormatR16Snorm: case WMTPixelFormatR16Uint: case WMTPixelFormatR16Sint:
  case WMTPixelFormatR16Float: case WMTPixelFormatRG8Unorm: case WMTPixelFormatRG8Unorm_sRGB: case WMTPixelFormatRG8Snorm:
  case WMTPixelFormatRG8Uint: case WMTPixelFormatRG8Sint: case WMTPixelFormatB5G6R5Unorm:
    return 2;
  case WMTPixelFormatR32Uint: case WMTPixelFormatR32Sint: case WMTPixelFormatR32Float: case WMTPixelFormatRG16Unorm:
  case WMTPixelFormatRG16Snorm: case WMTPixelFormatRG16Uint: case WMTPixelFormatRG16Sint: case WMTPixelFormatRG16Float:
  case WMTPixelFormatRGBA8Unorm: case WMTPixelFormatRGBA8Unorm_sRGB: case WMTPixelFormatRGBA8Snorm:
  case WMTPixelFormatRGBA8Uint: case WMTPixelFormatRGBA8Sint: case WMTPixelFormatBGRA8Unorm:
  case WMTPixelFormatBGRA8Unorm_sRGB: case WMTPixelFormatRGB10A2Unorm: case WMTPixelFormatRGB10A2Uint:
  case WMTPixelFormatRG11B10Float: case WMTPixelFormatRGB9E5Float: case WMTPixelFormatBGR10A2Unorm:
    return 4;
  case WMTPixelFormatRG32Uint: case WMTPixelFormatRG32Sint: case WMTPixelFormatRG32Float: case WMTPixelFormatRGBA16Unorm:
  case WMTPixelFormatRGBA16Snorm: case WMTPixelFormatRGBA16Uint: case WMTPixelFormatRGBA16Sint:
  case WMTPixelFormatRGBA16Float:
    return 8;
  case WMTPixelFormatRGBA32Uint: case WMTPixelFormatRGBA32Sint: case WMTPixelFormatRGBA32Float:
    return 16;
  default:
    return 0;
  }
}

inline float
half_to_float(uint16_t h) {
  uint32_t sign = (h >> 15) & 1, exp = (h >> 10) & 31, man = h & 1023;
  float v;
  if (exp == 0)
    v = std::ldexp((float)man, -24);
  else if (exp == 31)
    v = man ? NAN : INFINITY;
  else
    v = std::ldexp((float)(man | 1024), (int)exp - 25);
  return sign ? -v : v;
}

// unsigned float with a 5-bit exponent and `bits` of mantissa (RG11B10)
inline float
small_float(uint32_t x, unsigned bits) {
  uint32_t exp = x >> bits, man = x & ((1u << bits) - 1);
  if (exp == 0)
    return std::ldexp((float)man, -14 - (int)bits);
  if (exp == 31)
    return man ? NAN : INFINITY;
  return std::ldexp((float)(man | (1u << bits)), (int)exp - 15 - (int)bits);
}

// 4 channels of one texel; false if the format isn't decoded
inline bool
decode(unsigned f, const uint8_t *p, float out[4]) {
  out[0] = out[1] = out[2] = 0;
  out[3] = 1;
  auto u16 = [&](int i) { uint16_t v; memcpy(&v, p + 2 * i, 2); return v; };
  auto f32 = [&](int i) { float v; memcpy(&v, p + 4 * i, 4); return v; };
  switch (f) {
  case WMTPixelFormatR8Unorm: case WMTPixelFormatR8Unorm_sRGB: out[0] = p[0] / 255.f; return true;
  case WMTPixelFormatA8Unorm: out[3] = p[0] / 255.f; return true;
  case WMTPixelFormatRG8Unorm: out[0] = p[0] / 255.f; out[1] = p[1] / 255.f; return true;
  case WMTPixelFormatR16Unorm: out[0] = u16(0) / 65535.f; return true;
  case WMTPixelFormatR16Float: out[0] = half_to_float(u16(0)); return true;
  case WMTPixelFormatRG16Unorm: out[0] = u16(0) / 65535.f; out[1] = u16(1) / 65535.f; return true;
  case WMTPixelFormatRG16Float: out[0] = half_to_float(u16(0)); out[1] = half_to_float(u16(1)); return true;
  case WMTPixelFormatR32Float: out[0] = f32(0); return true;
  case WMTPixelFormatRG32Float: out[0] = f32(0); out[1] = f32(1); return true;
  case WMTPixelFormatRGBA8Unorm: case WMTPixelFormatRGBA8Unorm_sRGB:
    for (int i = 0; i < 4; i++) out[i] = p[i] / 255.f;
    return true;
  case WMTPixelFormatBGRA8Unorm: case WMTPixelFormatBGRA8Unorm_sRGB:
    out[0] = p[2] / 255.f; out[1] = p[1] / 255.f; out[2] = p[0] / 255.f; out[3] = p[3] / 255.f;
    return true;
  case WMTPixelFormatRGB10A2Unorm: {
    uint32_t v; memcpy(&v, p, 4);
    out[0] = (v & 1023) / 1023.f; out[1] = ((v >> 10) & 1023) / 1023.f; out[2] = ((v >> 20) & 1023) / 1023.f;
    out[3] = (v >> 30) / 3.f;
    return true;
  }
  case WMTPixelFormatRG11B10Float: {
    uint32_t v; memcpy(&v, p, 4);
    out[0] = small_float(v & 2047, 6); out[1] = small_float((v >> 11) & 2047, 6); out[2] = small_float(v >> 22, 5);
    return true;
  }
  case WMTPixelFormatRGBA16Unorm: for (int i = 0; i < 4; i++) out[i] = u16(i) / 65535.f; return true;
  case WMTPixelFormatRGBA16Float: for (int i = 0; i < 4; i++) out[i] = half_to_float(u16(i)); return true;
  case WMTPixelFormatRGBA32Float: for (int i = 0; i < 4; i++) out[i] = f32(i); return true;
  default:
    return false;
  }
}

inline void
report(State &s) {
  for (auto &p : s.patches) {
    auto bytes = (const uint8_t *)p.contents;
    float sum[4] = {}, lo[4], hi[4];
    unsigned nan = 0, inf = 0, n = 0;
    for (int i = 0; i < 4; i++) { lo[i] = INFINITY; hi[i] = -INFINITY; }
    bool decoded = true;
    for (unsigned i = 0; i < p.pw * p.ph && decoded; i++) {
      float t[4];
      decoded = decode(p.format, bytes + i * p.bpp, t);
      if (!decoded)
        break;
      for (int c = 0; c < 4; c++) {
        if (std::isnan(t[c])) { nan++; continue; }
        if (std::isinf(t[c])) { inf++; continue; }
        sum[c] += t[c];
        lo[c] = std::fmin(lo[c], t[c]);
        hi[c] = std::fmax(hi[c], t[c]);
      }
      n++;
    }
    char who[64];
    snprintf(who, sizeof(who), "d%u vs %016llx ps %016llx", p.draws, (unsigned long long)p.vs, (unsigned long long)p.ps);
    if (!decoded || !n) {
      uint32_t raw[4] = {};
      memcpy(raw, bytes, p.bpp < 16 ? p.bpp : 16);
      fprintf(stderr, "[frametrace] cb %llu pass %u fmt %u %ux%u l%u s%u %s: raw %08x %08x %08x %08x\n",
              (unsigned long long)p.seq, p.pass, p.format, p.width, p.height, p.level, p.slice, who, raw[0], raw[1],
              raw[2], raw[3]);
      continue;
    }
    fprintf(stderr,
            "[frametrace] cb %llu pass %u fmt %u %ux%u l%u s%u %s: mean %.4g %.4g %.4g %.4g | min %.4g %.4g %.4g %.4g | "
            "max %.4g %.4g %.4g %.4g | nan %u inf %u\n",
            (unsigned long long)p.seq, p.pass, p.format, p.width, p.height, p.level, p.slice, who, sum[0] / n, sum[1] / n,
            sum[2] / n, sum[3] / n, lo[0], lo[1], lo[2], lo[3], hi[0], hi[1], hi[2], hi[3], nan, inf);
    if (p.pw == p.width && p.ph == p.height) { // a whole small target: where the out-of-range pixels are
      unsigned listed = 0, bad = 0;
      for (unsigned i = 0; i < p.pw * p.ph; i++) {
        float t[4];
        decode(p.format, bytes + i * p.bpp, t);
        bool out = false;
        for (int c = 0; c < 3; c++)
          out |= !std::isfinite(t[c]) || std::fabs(t[c]) > 100.f;
        if (!out)
          continue;
        bad++;
        if (listed++ < 12)
          fprintf(stderr, "[frametrace]   bad pixel %u,%u: %.4g %.4g %.4g\n", i % p.pw, i / p.pw, t[0], t[1], t[2]);
      }
      if (bad > listed)
        fprintf(stderr, "[frametrace]   ... %u bad pixels in all\n", bad);
    }
    if (p.vb_contents && p.vb_stride) {
      for (unsigned v = 0; v < p.vb_count; v++) {
        char line[512];
        int len = snprintf(line, sizeof(line), "[frametrace]   vertex %u:", v);
        for (unsigned w = 0; w < p.vb_stride / 4 && w < 16 && len < (int)sizeof(line) - 24; w++) {
          uint32_t bits;
          memcpy(&bits, (const char *)p.vb_contents + v * p.vb_stride + w * 4, 4);
          float f;
          memcpy(&f, &bits, 4);
          len += snprintf(line + len, sizeof(line) - len, " %.4g/%08x", f, bits);
        }
        fprintf(stderr, "%s\n", line);
      }
    }
    for (unsigned k = 0; k < p.nsrv; k++) {
      char texels[320] = "";
      if (p.srv_contents[k]) {
        float tsum[4] = {}, tlo[4], thi[4];
        unsigned tn = 0, tbad = 0;
        for (int c = 0; c < 4; c++) { tlo[c] = INFINITY; thi[c] = -INFINITY; }
        for (unsigned i = 0; i < p.srv_pw[k] * p.srv_ph[k]; i++) {
          float t[4];
          if (!decode(p.srv_format[k], (const uint8_t *)p.srv_contents[k] + i * p.srv_bpp[k], t))
            break;
          for (int c = 0; c < 4; c++) {
            if (!std::isfinite(t[c])) { tbad++; continue; }
            tsum[c] += t[c]; tlo[c] = std::fmin(tlo[c], t[c]); thi[c] = std::fmax(thi[c], t[c]);
          }
          tn++;
        }
        uint32_t raw0 = 0;
        memcpy(&raw0, p.srv_contents[k], std::min(4u, p.srv_bpp[k]));
        if (tn)
          snprintf(texels, sizeof(texels),
                   " | mtl %u %ux%u texels: mean %.3g %.3g %.3g %.3g min %.3g %.3g %.3g %.3g max %.3g %.3g %.3g %.3g bad %u "
                   "first %08x",
                   p.srv_format[k], p.srv_pw[k], p.srv_ph[k], tsum[0] / tn, tsum[1] / tn, tsum[2] / tn, tsum[3] / tn,
                   tlo[0], tlo[1], tlo[2], tlo[3], thi[0], thi[1], thi[2], thi[3], tbad, raw0);
        else
          snprintf(texels, sizeof(texels), " | mtl %u first %08x", p.srv_format[k], raw0);
      }
      fprintf(stderr, "[frametrace]   ps t%u: format %u, %ux%u%s\n", p.srv[k] >> 24, p.srv[k] & 0x7FFFFF, p.srv_size[k] >> 16,
              p.srv_size[k] & 0xFFFF, texels);
    }
    if (p.cb_contents) {
      const float *f = (const float *)p.cb_contents;
      const char *ps_filter = getenv("DXMT_FRAMETRACE_PS");
      char label[20];
      snprintf(label, sizeof(label), "%016llx", (unsigned long long)p.ps);
      const unsigned rows = ps_filter && *ps_filter && !strncmp(label, ps_filter, strlen(ps_filter)) ? 64 : 16;
      for (unsigned row = 0; row < rows && row * 16 < p.cb_length; row++)
        fprintf(stderr, "[frametrace]   ps cb0 c%u: %.4g %.4g %.4g %.4g\n", row, f[row * 4], f[row * 4 + 1], f[row * 4 + 2],
                f[row * 4 + 3]);
    }
  }
  fprintf(stderr, "[frametrace] %zu passes\n", s.patches.size());
  s.patches.clear();
}

// at the start of flushCommands: move through the phases
inline void
begin_command_buffer() {
  auto &s = state();
  if (!s.enabled || s.phase == 3)
    return;
  s.pass_in_cb = 0;
  auto now = std::chrono::steady_clock::now();
  if (s.phase == 0 && std::chrono::duration<double>(now - s.first).count() >= s.delay) {
    s.phase = 1;
    s.window_start = now;
    fprintf(stderr, "[frametrace] capturing\n");
  } else if (s.phase == 1 && now - s.window_start > std::chrono::milliseconds(100)) {
    s.phase = 2;
    s.report_at = now + std::chrono::seconds(2);
  } else if (s.phase == 2 && now >= s.report_at) {
    report(s);
    s.phase = 3;
  }
}

inline bool
capturing() {
  auto &s = state();
  return s.enabled && s.phase == 1;
}

// on the D3D11 side: one draw per render pass from a little before the capture until well after it, so each
// captured patch shows what a single draw left behind (the device context runs ahead of the encoder)
inline bool
splitting() {
  auto &s = state();
  if (!s.enabled || s.phase >= 2)
    return false;
  double t = std::chrono::duration<double>(std::chrono::steady_clock::now() - s.first).count();
  return t >= s.delay - 0.5;
}

// first 8 bytes of a shader's SHA-1, as a label
inline uint64_t
label(const uint8_t *sha1) {
  uint64_t v = 0;
  for (int i = 0; i < 8; i++)
    v = (v << 8) | sha1[i];
  return v;
}

// before the render encoder ends: let the copy wait for its fragment work (DXMT resources are untracked)
inline void
before_end(WMT::Device device, WMT::RenderCommandEncoder encoder) {
  auto &s = state();
  if (!s.fence)
    s.fence = device.newFence();
  encoder.updateFence(s.fence, WMTRenderStageFragment);
}

// after the render encoder ended: copy the middle of color attachment 0
inline void
after_end(
    WMT::Device device, WMT::CommandBuffer cmdbuf, uint64_t seq, WMT::Texture tex, unsigned level, unsigned slice,
    uint64_t vs, uint64_t ps, unsigned draws, WMT::Buffer vb = {}, uint64_t vb_offset = 0, unsigned vb_stride = 0,
    unsigned vb_count = 0, WMT::Buffer cb = {}, uint64_t cb_offset = 0, unsigned cb_length = 0
) {
  auto &s = state();
  unsigned pass = s.pass_in_cb++;
  s.last_pushed = false;
  if (!tex || s.patches.size() >= 6000)
    return;
  unsigned format = (unsigned)tex.pixelFormat();
  unsigned w = std::max<unsigned>(1, (unsigned)tex.width() >> level), h = std::max<unsigned>(1, (unsigned)tex.height() >> level);
  Patch p{};
  p.seq = seq; p.pass = pass; p.format = format; p.width = w; p.height = h; p.level = level; p.slice = slice;
  p.vs = vs; p.ps = ps; p.draws = draws;
  p.bpp = bytes_per_pixel(format);
  if (!p.bpp) {	// (multisampled attachments aren't expected: the phone and Mac settings have MSAA off)
    fprintf(stderr, "[frametrace] cb %llu pass %u fmt %u %ux%u: not copied\n", (unsigned long long)seq, pass, format, w, h);
    return;
  }
  // small targets (reflection faces, downsample chains) whole, so bad pixels can be located; others the middle 16x16
  const bool whole = w * h <= 64 * 64;
  p.pw = whole ? w : std::min(16u, w);
  p.ph = whole ? h : std::min(16u, h);
  WMTBufferInfo info{};
  info.length = p.pw * p.ph * p.bpp;
  info.options = WMTResourceHazardTrackingModeUntracked;
  info.memory.set(nullptr);
  p.buffer = device.newBuffer(info);
  p.contents = info.memory.get();
  if (!p.buffer || !p.contents)
    return;
  auto blit = cmdbuf.blitCommandEncoder();
  blit.waitForFence(s.fence);
  struct wmtcmd_blit_copy_from_texture_to_buffer cmd {};
  cmd.type = WMTBlitCommandCopyFromTextureToBuffer;
  cmd.next.set(nullptr);
  cmd.src = tex.handle;
  cmd.slice = slice;
  cmd.level = level;
  cmd.origin = {(w - p.pw) / 2, (h - p.ph) / 2, 0};
  cmd.size = {p.pw, p.ph, 1};
  cmd.dst = p.buffer.handle;
  cmd.offset = 0;
  cmd.bytes_per_row = p.pw * p.bpp;
  cmd.bytes_per_image = p.pw * p.ph * p.bpp;
  blit.encodeCommands((const wmtcmd_blit_nop *)&cmd);
  if (vb && vb_stride && vb_count) {
    p.vb_stride = vb_stride;
    p.vb_count = std::min(vb_count, 24u);
    WMTBufferInfo vinfo{};
    vinfo.length = p.vb_count * vb_stride;
    vinfo.options = WMTResourceHazardTrackingModeUntracked;
    vinfo.memory.set(nullptr);
    p.vb_copy = device.newBuffer(vinfo);
    p.vb_contents = vinfo.memory.get();
    if (p.vb_copy && p.vb_contents) {
      struct wmtcmd_blit_copy_from_buffer_to_buffer vcmd {};
      vcmd.type = WMTBlitCommandCopyFromBufferToBuffer;
      vcmd.next.set(nullptr);
      vcmd.src = vb.handle;
      vcmd.src_offset = vb_offset;
      vcmd.dst = p.vb_copy.handle;
      vcmd.dst_offset = 0;
      vcmd.copy_length = vinfo.length;
      blit.encodeCommands((const wmtcmd_blit_nop *)&vcmd);
    } else {
      p.vb_contents = nullptr;
    }
  }
  if (cb && cb_length >= 16) {
    WMTBufferInfo cinfo{};
    cinfo.length = 1024;
    cinfo.options = WMTResourceHazardTrackingModeUntracked;
    cinfo.memory.set(nullptr);
    p.cb_copy = device.newBuffer(cinfo);
    p.cb_contents = cinfo.memory.get();
    p.cb_length = std::min(1024u, cb_length & ~15u);
    if (p.cb_copy && p.cb_contents) {
      struct wmtcmd_blit_copy_from_buffer_to_buffer ccmd {};
      ccmd.type = WMTBlitCommandCopyFromBufferToBuffer;
      ccmd.next.set(nullptr);
      ccmd.src = cb.handle;
      ccmd.src_offset = cb_offset;
      ccmd.dst = p.cb_copy.handle;
      ccmd.dst_offset = 0;
      ccmd.copy_length = std::min(1024u, cb_length & ~15u);
      blit.encodeCommands((const wmtcmd_blit_nop *)&ccmd);
    } else {
      p.cb_contents = nullptr;
    }
  }
  blit.endEncoding();
  s.patches.push_back(std::move(p));
  s.last_pushed = true;
}

// right after after_end: a texture the pass's draw sampled, and a copy of the middle of its mip 0
inline void
note_srv(uint32_t srv, uint32_t size, WMT::Device device = {}, WMT::CommandBuffer cmdbuf = {}, WMT::Texture tex = {}) {
  auto &s = state();
  if (!s.last_pushed || s.patches.empty())
    return;
  auto &p = s.patches.back();
  if (p.nsrv >= 8)
    return;
  unsigned k = p.nsrv++;
  p.srv[k] = srv;
  p.srv_size[k] = size;
  if (!tex || !cmdbuf)
    return;
  unsigned format = (unsigned)tex.pixelFormat(), bpp = bytes_per_pixel(format); // the real Metal format (BC stand-ins)
  if (!bpp)
    return;
  unsigned w = (unsigned)tex.width(), h = (unsigned)tex.height();
  unsigned pw = std::min(8u, w), ph = std::min(8u, h);
  WMTBufferInfo info{};
  info.length = pw * ph * bpp;
  info.options = WMTResourceHazardTrackingModeUntracked;
  info.memory.set(nullptr);
  p.srv_copy[k] = device.newBuffer(info);
  p.srv_contents[k] = info.memory.get();
  if (!p.srv_copy[k] || !p.srv_contents[k]) {
    p.srv_contents[k] = nullptr;
    return;
  }
  p.srv_format[k] = format; p.srv_pw[k] = pw; p.srv_ph[k] = ph; p.srv_bpp[k] = bpp;
  auto blit = cmdbuf.blitCommandEncoder();
  struct wmtcmd_blit_copy_from_texture_to_buffer cmd {};
  cmd.type = WMTBlitCommandCopyFromTextureToBuffer;
  cmd.next.set(nullptr);
  cmd.src = tex.handle;
  cmd.slice = 0;
  cmd.level = 0;
  cmd.origin = {(w - pw) / 2, (h - ph) / 2, 0};
  cmd.size = {pw, ph, 1};
  cmd.dst = p.srv_copy[k].handle;
  cmd.offset = 0;
  cmd.bytes_per_row = pw * bpp;
  cmd.bytes_per_image = pw * ph * bpp;
  blit.encodeCommands((const wmtcmd_blit_nop *)&cmd);
  blit.endEncoding();
}

} // namespace dxmt::frametrace
