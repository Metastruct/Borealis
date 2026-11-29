const float4 Constants0 : register(c0);

sampler Source : register(s0);

#define TEXEL  Constants0.xy
#define OFFSET Constants0.zw

struct PS_IN
{
	float2 uv   : TEXCOORD0;
	float2 vpos : VPOS;
};

float4 main(PS_IN i) : COLOR
{
	return tex2D(Source, (i.vpos + 0.5) * TEXEL + OFFSET);
}
