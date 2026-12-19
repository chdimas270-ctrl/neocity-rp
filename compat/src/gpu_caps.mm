// What the GPU can do, for the game's renderer (grcore), read from Metal's default device (macOS and iOS).
#import <Metal/Metal.h>
#include <stdlib.h>

// Mesh shaders: Apple7 (A14, M1) and later, and Mac GPUs (Mac2). DXMT runs geometry shaders and tessellation as mesh
// shaders, so on the A13 and A12 it leaves those draws out (tools/patch_dxmt_nomesh.py) and the game takes techniques
// without a geometry shader where an effect has them (batch 114, device_d3d11.cpp grcGeometryShadersRun).
// MACPORT_NO_MESH=1 (environment): as on such a GPU, to check it on the Mac (winemetal reads the same switch).
extern "C" __attribute__((visibility("default"))) int compat_GpuHasMeshShaders(void)
{
	static const int s_has = [] {
		const char *e = getenv("MACPORT_NO_MESH");
		if (e && e[0] == '1')
			return 0;
		id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
		return gpu && ([gpu supportsFamily:MTLGPUFamilyApple7] || [gpu supportsFamily:MTLGPUFamilyMac2]) ? 1 : 0;
	}();
	return s_has;
}
