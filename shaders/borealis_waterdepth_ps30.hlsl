#include "include/slices.hlsl"

const float4 Constants0 : register(c0);

sampler Behind : register(s0);

#define INV_SIZE  Constants0.xy
#define OVER_SKY  (Constants0.z > 0.5)

struct PS_IN
{
	float2 uv    : TEXCOORD0;
	float4 color : TEXCOORD1;
	float3 wpos  : TEXCOORD2;
	float4 spos  : TEXCOORD3;
	float2 vpos  : VPOS;
};

float4 main(PS_IN i) : COLOR
{
	float d = i.spos.w / DEPTH_SCALE;
	[branch] if (OVER_SKY)
	{
		clip(IsSkyDepth(tex2Dlod(Behind, float4((i.vpos + 0.5) * INV_SIZE, 0.0, 0.0)).r) ? 1.0 : -1.0);
	}

	return float4(d, d, d, 1.0);
}
