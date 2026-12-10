#include "include/slices.hlsl"

const float4 Constants0 : register(c0);

sampler Base : register(s0);

#define ALPHA_REF     Constants0.x
#define FADE_START_SQ Constants0.y
#define FADE_INV      Constants0.z
#define INV_SCALE_SQ  Constants0.w

struct PS_IN
{
	float2 uv    : TEXCOORD0;
	float4 color : TEXCOORD1;
	float3 wpos  : TEXCOORD2;
	float4 spos  : TEXCOORD3;
};

float4 main(PS_IN i) : COLOR
{
	float fade = 1.0 - saturate((i.color.x * INV_SCALE_SQ - FADE_START_SQ) * FADE_INV);
	clip(tex2D(Base, i.uv).a * fade - ALPHA_REF);
	float d = i.spos.w / DEPTH_SCALE;

	return float4(d, d, d, 1.0);
}
