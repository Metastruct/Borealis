const float4 Constants0 : register(c0);
const float4 Constants1 : register(c1);
const float4 Constants2 : register(c2);
const float4 Constants3 : register(c3);
const float4 Constants11 : register(c11);
const float4 Constants12 : register(c12);
const float4 Constants13 : register(c13);
const float4 Constants14 : register(c14);
const float4 Constants15 : register(c15);
const float4 Constants16 : register(c16);
const float4 Constants17 : register(c17);

sampler Frame : register(s0);
sampler Depth : register(s1);
sampler NormalMap : register(s2);
sampler SkyLut : register(s4);
sampler SkyWall : register(s6);

#define R_EARTH 6371.0
#define EYE_H   0.2
#define SKY_EXPOSURE 1.2
#define LUT_WEIGHT  Constants1.w
#define LUT_SCALE   Constants3.w
#define FROZEN      (Constants12.y > 0.5)
#define INV_SCREEN  Constants12.zw
#define WATER_ABSORB Constants15.xyz
#define WATER_TINT   Constants16
#define REFLECT_TINT Constants17.xyz

#define REFRACTION 12.0
#define F0         0.02
#define ICE_TINT   float3(0.75, 0.88, 0.95)

struct PS_IN
{
	float2 uv    : TEXCOORD0;
	float4 color : TEXCOORD1;
	float3 wpos  : TEXCOORD2;
	float4 spos  : TEXCOORD3;
	float2 vpos  : VPOS;
};

#include "include/common.hlsl"
#include "include/water_waves.hlsl"
#include "include/slices.hlsl"
#include "include/skywall.hlsl"
#include "include/water_optics.hlsl"
#include "include/sky_lut.hlsl"

float2 ClipToUV(float4 pixel) {
    return pixel.xy / pixel.w * float2(0.5, -0.5) + 0.5;
}

float3 SkyColor(float3 dir, float3 horizon, float3 zenith) {
    float3 gradient = lerp(horizon, zenith, saturate(dir.z));
    float3 above = normalize(float3(dir.xy, max(dir.z, 1e-3)));
    float3 sky = 1.0 - exp(-max(tex2Dlod(SkyLut, float4(lutUV(above), 0.0, 0.0)).rgb, 0.0) * SKY_EXPOSURE);

    return lerp(gradient, sky * LUT_SCALE, LUT_WEIGHT);
}

float4 main(PS_IN i) : COLOR
{
    ClipSkyWall(SkyWall, i.vpos, INV_SCREEN, i.spos.w);
    float TIME = FROZEN ? 0.0 : Constants0.x;
    float3 EYE_POS = Constants1.xyz;
    float3 HORIZON_COLOR = Constants2.xyz;
    float3 ZENITH_COLOR = Constants0.yzw;

    float across = sqrt(saturate(1.0 - i.uv.y * i.uv.y));
    float3 n = float3(cos(i.uv.x) * across, sin(i.uv.x) * across, i.uv.y);
    float3 viewDir = normalize(i.wpos - EYE_POS);
    clip(-dot(viewDir, n));

    float3 down = float3(n.z * n.x, n.z * n.y, n.z * n.z - 1.0);
    float tilt = length(down);
    down = tilt > 1e-3 ? down / tilt : float3(0.0, 1.0, 0.0);
    float3 side = normalize(cross(n, down));
    float2 p = float2(dot(i.wpos, side), dot(i.wpos, down));

    float2 slope = RippleSlope(NormalMap, p, TIME);
    float3 normal = normalize(n + side * slope.x + down * slope.y);

    float2 uv = ClipToUV(i.spos);
    uv += float2(abs(ddx(uv).x), abs(ddy(uv).y)) * 0.5;
    float2 wobble = slope / i.spos.w * REFRACTION;
    float4 frame = tex2D(Frame, uv + wobble);
    float thickness = SeabedDepth(tex2D(Depth, uv + wobble).r, frame.a, tex2D(SkyWall, uv + wobble).r) - i.spos.w;
    if (thickness < 0) {
        frame = tex2D(Frame, uv);
        thickness = SeabedDepth(tex2D(Depth, uv).r, frame.a, tex2D(SkyWall, uv).r) - i.spos.w;
    }

    float3 transmitted = WaterAttenuate(frame.rgb, thickness, WATER_ABSORB, WaterScatter(ZENITH_COLOR, WATER_TINT));
    if (FROZEN) transmitted *= ICE_TINT;

    float cosTheta = saturate(dot(-viewDir, normal));
    float f = F0 + (1 - F0) * pow(1 - cosTheta, 5);
    float3 color = lerp(transmitted, SkyColor(reflect(viewDir, normal), HORIZON_COLOR, ZENITH_COLOR) * REFLECT_TINT, f);

    return float4(color, ExactDepthAlpha(i.spos.w));
}
