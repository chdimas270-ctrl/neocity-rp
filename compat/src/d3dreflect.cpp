// D3DReflect for the macOS build. The engine reflects compiled vertex shaders to read their input
// signature when it builds input layouts (grcore/effect_d3d11.cpp), so this parses the DXBC
// container's signature chunks (ISGN/ISG1, OSGN/OSG1/OSG5) and the shader version; constant buffer
// and resource reflection are not provided.
#include "kobject.h"

#include <d3d11shader.h>
#include <string.h>
#include <atomic>
#include <string>
#include <vector>

namespace {

struct Signature
{
	std::vector<D3D11_SIGNATURE_PARAMETER_DESC> params;
	std::vector<std::string> names;
};

static uint32_t Rd32(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return v; }

static bool ParseSignature(const uint8_t *chunk, uint32_t size, uint32_t fourcc, Signature &out)
{
	if (size < 8) return false;
	uint32_t count = Rd32(chunk);
	bool v1 = fourcc == 0x31475349 /*ISG1*/ || fourcc == 0x3147534F /*OSG1*/;
	bool v5 = fourcc == 0x3547534F /*OSG5*/;
	uint32_t stride = v1 ? 32 : v5 ? 28 : 24;
	if (8 + (uint64_t)count * stride > size) return false;
	out.params.resize(count);
	out.names.resize(count);
	for (uint32_t i = 0; i < count; i++)
	{
		const uint8_t *e = chunk + 8 + i * stride;
		D3D11_SIGNATURE_PARAMETER_DESC &d = out.params[i];
		memset(&d, 0, sizeof(d));
		uint32_t o = 0;
		if (v1 || v5) { d.Stream = Rd32(e); o = 4; }
		uint32_t nameOfs = Rd32(e + o);
		d.SemanticIndex = Rd32(e + o + 4);
		d.SystemValueType = (D3D_NAME)Rd32(e + o + 8);
		d.ComponentType = (D3D_REGISTER_COMPONENT_TYPE)Rd32(e + o + 12);
		d.Register = Rd32(e + o + 16);
		d.Mask = e[o + 20];
		d.ReadWriteMask = e[o + 21];
		if (v1) d.MinPrecision = (D3D_MIN_PRECISION)Rd32(e + o + 24);
		if (nameOfs < size)
		{
			const char *n = (const char *)chunk + nameOfs;
			out.names[i].assign(n, strnlen(n, size - nameOfs));
		}
	}
	for (uint32_t i = 0; i < count; i++) out.params[i].SemanticName = out.names[i].c_str();
	return true;
}

class Reflection final : public ID3D11ShaderReflection
{
public:
	bool Parse(const void *data, SIZE_T size)
	{
		const uint8_t *p = (const uint8_t *)data;
		if (size < 32 || memcmp(p, "DXBC", 4)) return false;
		uint32_t chunks = Rd32(p + 28);
		if (32 + (uint64_t)chunks * 4 > size) return false;
		for (uint32_t i = 0; i < chunks; i++)
		{
			uint32_t ofs = Rd32(p + 32 + i * 4);
			if ((uint64_t)ofs + 8 > size) return false;
			uint32_t fourcc = Rd32(p + ofs), csize = Rd32(p + ofs + 4);
			if ((uint64_t)ofs + 8 + csize > size) return false;
			const uint8_t *c = p + ofs + 8;
			switch (fourcc)
			{
			case 0x4E475349: case 0x31475349: ParseSignature(c, csize, fourcc, m_in); break;			// ISGN ISG1
			case 0x4E47534F: case 0x3147534F: case 0x3547534F: ParseSignature(c, csize, fourcc, m_out); break;	// OSGN OSG1 OSG5
			case 0x52444853: case 0x58454853:	// SHDR SHEX: first token is the version
				if (csize >= 4)
				{
					uint32_t tok = Rd32(c);
					m_version = ((tok >> 16) << 16) | (((tok >> 4) & 0xF) << 4) | (tok & 0xF);
				}
				break;
			}
		}
		return true;
	}

	HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, void **out) override { AddRef(); *out = this; return S_OK; }
	ULONG STDMETHODCALLTYPE AddRef() override { return ++m_refs; }
	ULONG STDMETHODCALLTYPE Release() override { ULONG r = --m_refs; if (!r) delete this; return r; }

	HRESULT STDMETHODCALLTYPE GetDesc(D3D11_SHADER_DESC *desc) override
	{
		memset(desc, 0, sizeof(*desc));
		desc->Version = m_version;
		desc->Creator = "macport DXBC reflector";
		desc->InputParameters = (UINT)m_in.params.size();
		desc->OutputParameters = (UINT)m_out.params.size();
		return S_OK;
	}
	ID3D11ShaderReflectionConstantBuffer *STDMETHODCALLTYPE GetConstantBufferByIndex(UINT) override { return nullptr; }
	ID3D11ShaderReflectionConstantBuffer *STDMETHODCALLTYPE GetConstantBufferByName(const char *) override { return nullptr; }
	HRESULT STDMETHODCALLTYPE GetResourceBindingDesc(UINT, D3D11_SHADER_INPUT_BIND_DESC *) override { return E_INVALIDARG; }
	HRESULT STDMETHODCALLTYPE GetInputParameterDesc(UINT i, D3D11_SIGNATURE_PARAMETER_DESC *d) override
	{
		if (i >= m_in.params.size()) return E_INVALIDARG;
		*d = m_in.params[i];
		return S_OK;
	}
	HRESULT STDMETHODCALLTYPE GetOutputParameterDesc(UINT i, D3D11_SIGNATURE_PARAMETER_DESC *d) override
	{
		if (i >= m_out.params.size()) return E_INVALIDARG;
		*d = m_out.params[i];
		return S_OK;
	}
	HRESULT STDMETHODCALLTYPE GetPatchConstantParameterDesc(UINT, D3D11_SIGNATURE_PARAMETER_DESC *) override { return E_INVALIDARG; }
	ID3D11ShaderReflectionVariable *STDMETHODCALLTYPE GetVariableByName(const char *) override { return nullptr; }
	HRESULT STDMETHODCALLTYPE GetResourceBindingDescByName(const char *, D3D11_SHADER_INPUT_BIND_DESC *) override { return E_INVALIDARG; }
	UINT STDMETHODCALLTYPE GetMovInstructionCount() override { return 0; }
	UINT STDMETHODCALLTYPE GetMovcInstructionCount() override { return 0; }
	UINT STDMETHODCALLTYPE GetConversionInstructionCount() override { return 0; }
	UINT STDMETHODCALLTYPE GetBitwiseInstructionCount() override { return 0; }
	D3D_PRIMITIVE STDMETHODCALLTYPE GetGSInputPrimitive() override { return D3D_PRIMITIVE_UNDEFINED; }
	WINBOOL STDMETHODCALLTYPE IsSampleFrequencyShader() override { return FALSE; }
	UINT STDMETHODCALLTYPE GetNumInterfaceSlots() override { return 0; }
	HRESULT STDMETHODCALLTYPE GetMinFeatureLevel(D3D_FEATURE_LEVEL *level) override { *level = D3D_FEATURE_LEVEL_11_0; return S_OK; }
	UINT STDMETHODCALLTYPE GetThreadGroupSize(UINT *x, UINT *y, UINT *z) override { if (x) *x = 0; if (y) *y = 0; if (z) *z = 0; return 0; }
	UINT64 STDMETHODCALLTYPE GetRequiresFlags() override { return 0; }

private:
	std::atomic<ULONG> m_refs{1};
	UINT m_version = 0;
	Signature m_in, m_out;
};

} // namespace

extern "C" HRESULT WINAPI D3DReflect(const void *data, SIZE_T size, REFIID, void **reflector)
{
	if (!data || !reflector) return E_INVALIDARG;
	Reflection *r = new Reflection();
	if (!r->Parse(data, size)) { r->Release(); *reflector = nullptr; return E_FAIL; }
	*reflector = static_cast<ID3D11ShaderReflection *>(r);
	return S_OK;
}
