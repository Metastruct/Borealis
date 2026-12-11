#include "include/slices.hlsl"
#include "include/skywall.hlsl"

const float4 Constants0 : register(c0);

sampler SkyWall : register(s3);

#define INV_SCREEN Constants0.xy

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
	ClipSkyWall(SkyWall, i.vpos, INV_SCREEN, i.spos.w);
	float d = i.spos.w / DEPTH_SCALE;

	return float4(d, d, d, 1.0);
}
