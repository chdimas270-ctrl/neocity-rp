// Android DXVK: which BC -> ETC2/EAC transcode an upload needs. A GPU without BC sampling gets ETC2/EAC images of the same
// block layout (dxgi_format.cpp); the game flags data that tools/etc_convert.py converted ahead of time (batch 48).
#pragma once
#include <dxgiformat.h>
#include <vulkan/vulkan.h>
#include "dxmt_etc.hpp"

namespace dxvk {

constexpr unsigned MACPORT_RESOURCE_MISC_ETC_DATA = 0x40000000u;

inline int EtcUploadKind(DXGI_FORMAT format, VkFormat imageFormat, unsigned miscFlags, unsigned depth = 1)
{
	if ((miscFlags & MACPORT_RESOURCE_MISC_ETC_DATA) || depth != 1
	 || imageFormat < VK_FORMAT_ETC2_R8G8B8_UNORM_BLOCK || imageFormat > VK_FORMAT_EAC_R11G11_SNORM_BLOCK)
		return 0;
	switch (format) {	// dxmt_bcn.hpp's kinds
	case DXGI_FORMAT_BC1_TYPELESS: case DXGI_FORMAT_BC1_UNORM: case DXGI_FORMAT_BC1_UNORM_SRGB: return 1;
	case DXGI_FORMAT_BC2_TYPELESS: case DXGI_FORMAT_BC2_UNORM: case DXGI_FORMAT_BC2_UNORM_SRGB: return 2;
	case DXGI_FORMAT_BC3_TYPELESS: case DXGI_FORMAT_BC3_UNORM: case DXGI_FORMAT_BC3_UNORM_SRGB: return 3;
	case DXGI_FORMAT_BC4_TYPELESS: case DXGI_FORMAT_BC4_UNORM: return 4;
	case DXGI_FORMAT_BC4_SNORM: return 14;
	case DXGI_FORMAT_BC5_TYPELESS: case DXGI_FORMAT_BC5_UNORM: return 5;
	case DXGI_FORMAT_BC5_SNORM: return 15;
	case DXGI_FORMAT_BC7_TYPELESS: case DXGI_FORMAT_BC7_UNORM: case DXGI_FORMAT_BC7_UNORM_SRGB: return 7;
	default: return 0;
	}
}

}
