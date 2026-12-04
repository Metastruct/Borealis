#include "include/common.hlsl"
#include "include/skywall.hlsl"

const float4 Constants0 : register(c0);
const float4 Constants1 : register(c1);
const float4 Constants2 : register(c2);
const float4 Constants3 : register(c3);
const float4 Constants11 : register(c11);
const float4 Constants12 : register(c12);
const float4 Constants13 : register(c13);
const float4 Constants14 : register(c14);

sampler Trail : register(s0);
sampler3D Noise : register(s1);
sampler DynamicLights : register(s2);
sampler SkyWall : register(s3);
sampler Flashlight : register(s4);

#include "include/dynamic_lights.hlsl"

#define EYE         Constants0.xyz
#define TIME        Constants0.w
#define TRAIL_EYE   Constants1.xy
#define SUN         Constants2.xyz
#define LIGHT_SCALE Constants2.w
#define FILL        Constants3.x
#define BRIGHTNESS  Constants3.y
#define FADE_START  Constants3.z
#define FADE_END    Constants3.w
#define FOG_COLOR   Constants11.xyz
#define FOG_START   Constants11.w
#define FOG_END     Constants12.x
#define FOG_MAX     Constants12.y
#define SKY_TINT    Constants13.xyz
#define INV_SCREEN  Constants14.xy
#define INV_FLASH   Constants14.zw

#define SNOW_DEPTH 10.0
#define TRAIL_TEXEL 2.0
#define TRAIL_LEVEL 768.0
#define TRAIL_STRIDE 770.0
#define TRAIL_ATLAS 1540.0
#define TRAIL_LEVELS 4.0
#define TRAIL_REACH 732.0
#define TRAIL_BLEND 0.7
#define MIN_THICK 0.12
#define WALL_NZ 0.3
#define POM_STEPS 16
#define POM_REFINE 5
#define POM_MAX_DISTANCE 48.0
#define POM_MIN_SLOPE 0.12
#define TRAIL_PEAK_MIN 0.01
#define TRAIL_FLOOR 0.5
#define MELT_GAIN 2.0
#define MELT_CLIP 1.5
#define SOFT_A float2(1.8, 0.7)
#define SOFT_B float2(-0.7, 1.8)
#define GRAD_STEP 2.0
#define SHADOW_STEPS 6
#define SHADOW_MIN_SUN 0.2
#define SHADOW_BIAS 0.3
#define SHADOW_SOFT 2.0
#define SLICE_TILT float2(0.21, 0.13)
#define OCTAVE_TEXELS 32.0
#define BUMP_SCALE_A (1.0 / 48.0)
#define BUMP_SCALE_B (1.0 / 137.0)
#define BUMP_SCALE_C (1.0 / 19.0)
#define BUMP_WEIGHTS float3(1.0, 0.7, 0.35)
#define BUMP_STEP 0.125
#define BUMP 0.35
#define ROT_B float2x2(0.799, -0.602, 0.602, 0.799)
#define ROT_C float2x2(0.485, 0.875, -0.875, 0.485)
#define FLAKE_SCALE_B (1.0 / 563.0)
#define FRESH_ALBEDO float3(0.235, 0.24, 0.25)
#define PACKED_ALBEDO float3(0.165, 0.175, 0.195)
#define PACKED_GAIN 1.5
#define CAVITY 0.35
#define SSS 0.35
#define FLAKE_SCALE (1.0 / 160.0)
#define FLAKE_VAR 0.12
#define GLINT_RANGE 700.0
#define GLINT_SCALE (1.0 / 2.5)
#define GLINT_SHIFT 0.8
#define GLINT_THRESHOLD 0.8
#define GLINT_GAIN 1.5

struct PS_IN
{
	float2 uv    : TEXCOORD0;
	float4 color : TEXCOORD1;
	float3 wpos  : TEXCOORD2;
	float4 spos  : TEXCOORD3;
	float4 row0  : TEXCOORD4;
	float4 row1  : TEXCOORD5;
	float4 row2  : TEXCOORD6;
	float4 row3  : TEXCOORD7;
	float2 vpos  : VPOS;
};

struct PS_OUT
{
	float4 color : COLOR0;
	float depth  : DEPTH0;
};

static float3 trailA;
static float3 trailB;
static float trailBlend;
static float trailKeep;
static float trailOn;

float3 trailLevel(float k)
{
	return float3(float2(fmod(k, 2.0), floor(k * 0.5)) * TRAIL_STRIDE + 1.0, TRAIL_TEXEL * exp2(k));
}

void trailSelect(float2 xy)
{
	float d = length(xy - TRAIL_EYE);
	float k = max(ceil(log2(max(d, 1.0) / TRAIL_REACH)), 0.0);
	float reach = TRAIL_REACH * exp2(k);
	trailOn = k < TRAIL_LEVELS ? 1.0 : 0.0;
	trailBlend = smoothstep(reach * TRAIL_BLEND, reach, d);
	trailKeep = k < TRAIL_LEVELS - 1.0 ? 1.0 : 0.0;
	trailA = trailLevel(min(k, TRAIL_LEVELS - 1.0));
	trailB = trailLevel(min(k + 1.0, TRAIL_LEVELS - 1.0));
}

float2 trailTap(float2 xy, float3 level)
{
	float2 u = frac(float2(xy.x, -xy.y) / (level.z * TRAIL_LEVEL)) * TRAIL_LEVEL;

	return tex2Dlod(Trail, float4((level.xy + u) / TRAIL_ATLAS, 0.0, 0.0)).rb;
}

float2 trailPair(float2 xy)
{
	float2 v = trailTap(xy, trailA);
	[branch] if (trailBlend > 0.0)
	{
		v = lerp(v, trailTap(xy, trailB) * trailKeep, trailBlend);
	}

	return v * trailOn;
}

float trailAt(float2 xy)
{
	return trailPair(xy).x;
}

float meltOf(float2 t)
{
	return saturate(t.y * MELT_GAIN);
}

float carveAt(float2 xy, float thick)
{
	float2 t = trailPair(xy);

	return max(min(thick * t.x, thick - TRAIL_FLOOR), thick * meltOf(t));
}

float carveFrac(float2 xy)
{
	float2 t = trailPair(xy);

	return max(t.x, meltOf(t));
}

float softTrail(float2 xy)
{
	return (carveFrac(xy + SOFT_A) + carveFrac(xy - SOFT_A) + carveFrac(xy + SOFT_B) + carveFrac(xy - SOFT_B)) * 0.25;
}

float noiseSlice(float2 uv, float slice)
{
	return tex3Dlod(Noise, float4(uv, dot(uv, SLICE_TILT) + slice, 0.0)).r;
}

float octaveWeight(float footprint, float scale)
{
	return saturate(2.0 - footprint * scale * OCTAVE_TEXELS);
}

float2 bumpOctave(float2 uv, float slice)
{
	float here = noiseSlice(uv, slice);

	return float2(noiseSlice(uv + float2(BUMP_STEP, 0.0), slice) - here, noiseSlice(uv + float2(0.0, BUMP_STEP), slice) - here) * 2.0;
}

float2 snowBump(float2 xy, float footprint)
{
	float3 w = BUMP_WEIGHTS * float3(octaveWeight(footprint, BUMP_SCALE_A), octaveWeight(footprint, BUMP_SCALE_B), octaveWeight(footprint, BUMP_SCALE_C));
	float2 bump = 0.0;
	[branch] if (w.x > 0.0)
	{
		bump += bumpOctave(xy * BUMP_SCALE_A, 0.6) * w.x;
	}

	[branch] if (w.y > 0.0)
	{
		bump += mul(bumpOctave(mul(ROT_B, xy) * BUMP_SCALE_B, 0.15), ROT_B) * w.y;
	}

	[branch] if (w.z > 0.0)
	{
		bump += mul(bumpOctave(mul(ROT_C, xy) * BUMP_SCALE_C, 0.85), ROT_C) * w.z;
	}

	return bump;
}

float flakeAt(float2 xy, float footprint)
{
	float wa = octaveWeight(footprint, FLAKE_SCALE);
	float a = noiseSlice(xy * FLAKE_SCALE, 0.3);
	float b = noiseSlice(mul(ROT_B, xy) * FLAKE_SCALE_B, 0.45);

	return lerp(0.5, a, wa) * 0.5 + b * 0.5;
}

PS_OUT main(PS_IN i)
{
	float3 p = i.wpos;
	float3 n = float3(i.uv, sqrt(saturate(1.0 - dot(i.uv, i.uv))));
	float a = i.color.a;
	float footprint = max(length(ddx(p.xy)), length(ddy(p.xy)));
	float3 face = cross(ddx(p), ddy(p));
	face *= sign(face.z) / max(length(face), 1e-6);
	float faceZ = max(face.z, WALL_NZ);
	float dist = distance(p, EYE);
	trailSelect(p.xy);
	clip(smoothstep(FADE_END, FADE_START, dist) - hash(floor(p.xy * 0.25)));
	ClipSkyWall(SkyWall, i.vpos, INV_SCREEN, i.spos.w);

	float3 v = normalize(p - EYE);
	float3 q = p;
	float3 nrm = n;
	float carve = 0.0;
	float sunShadow = 0.0;

	float share = length(SUN);
	float3 sunDir = SUN / max(share, 1e-4);

	[branch] if (n.z < WALL_NZ)
	{
		float2 t = trailPair(p.xy);
		clip(min(max(1.0 - t.x, TRAIL_FLOOR / SNOW_DEPTH), 1.0 - meltOf(t)) - a);
	}
	else
	{
		clip(a - MIN_THICK);
		float thick = a * SNOW_DEPTH;
		float descent = -dot(v, face) / faceZ;
		float rayLength = min(thick / max(descent, POM_MIN_SLOPE), POM_MAX_DISTANCE);
		float3 dir = v * rayLength;
		float trailPeak = max(carveFrac(p.xy), max(carveFrac(p.xy + dir.xy * 0.5), carveFrac(p.xy + dir.xy)));
		[branch] if (trailPeak > TRAIL_PEAK_MIN)
		{
			float rayDepth = rayLength * max(descent, 0.0);
			float s = 1.0;
			float sPrev = 0.0;
			[loop] for (int k = 0; k <= POM_STEPS; k++)
			{
				float t = (float)k / POM_STEPS;
				if (t * rayDepth >= carveAt(p.xy + dir.xy * t, thick))
				{
					s = t;
					break;
				}
				sPrev = t;
			}

			[loop] for (int r = 0; r < POM_REFINE; r++)
			{
				float m = (sPrev + s) * 0.5;
				if (m * rayDepth >= carveAt(p.xy + dir.xy * m, thick))
				{
					s = m;
				}
				else
				{
					sPrev = m;
				}
			}

			q = p + dir * s;
			float2 t = trailPair(q.xy);
			float melt = meltOf(t);
			clip(thick * (1.0 - melt) - MELT_CLIP);
			carve = max(t.x, melt);
			float2 e = float2(GRAD_STEP, 0.0);
			float2 g = float2(softTrail(q.xy + e.xy) - softTrail(q.xy - e.xy), softTrail(q.xy + e.yx) - softTrail(q.xy - e.yx));
			nrm = normalize(n + float3(g * (thick / (2.0 * GRAD_STEP)), 0.0));

			float hitDepth = s * rayDepth;
			float rise = dot(sunDir, face) / faceZ;
			[branch] if (hitDepth > SHADOW_BIAS && rise > 0.0)
			{
				float stride = hitDepth / max(rise, SHADOW_MIN_SUN) / SHADOW_STEPS;
				[loop] for (int k = 1; k <= SHADOW_STEPS; k++)
				{
					float3 sp = q + sunDir * (stride * k);
					float depthHere = hitDepth - rise * stride * k;
					sunShadow = max(sunShadow, saturate((depthHere - carveAt(sp.xy, thick) - SHADOW_BIAS) / SHADOW_SOFT));
				}
			}
		}

		float2 bump = snowBump(q.xy, footprint);
		nrm = normalize(nrm - float3(bump * BUMP * (1.0 - carve), 0.0));
	}

	float3 albedo = lerp(FRESH_ALBEDO, PACKED_ALBEDO, saturate(carve * PACKED_GAIN));
	albedo *= 1.0 + (flakeAt(q.xy, footprint) - 0.5) * FLAKE_VAR;

	float flatLight = share * saturate(sunDir.z) + (1.0 - share);
	float slopeLight = share * saturate(dot(nrm, sunDir)) * (1.0 - sunShadow) + (1.0 - share) * (0.5 + 0.5 * nrm.z);
	float3 light = (i.color.rgb * 2.0 * LIGHT_SCALE + unpackColor(FILL)) * (slopeLight / max(flatLight, 1e-3)) + DynamicLightAt(DynamicLights, q.xy, EYE.xy);

	float3 flashlight = tex2Dlod(Flashlight, float4((i.vpos + 0.5) * INV_FLASH, 0.0, 0.0)).rgb * (albedo / FRESH_ALBEDO);
	float3 color = (albedo * light * BRIGHTNESS + flashlight) * (1.0 - CAVITY * carve);
	color += SKY_TINT * SSS * carve * saturate(1.0 - nrm.z);

	[branch] if (dist < GLINT_RANGE)
	{
		float sparkle = tex3Dlod(Noise, float4(q * GLINT_SCALE + v * GLINT_SHIFT, 0.0)).r;
		float glint = pow(saturate((sparkle - GLINT_THRESHOLD) / (1.0 - GLINT_THRESHOLD)), 4.0) * share * saturate(dot(nrm, sunDir)) * (1.0 - dist / GLINT_RANGE);
		color += light * glint * GLINT_GAIN * BRIGHTNESS;
	}

	float4 clipPos = q.x * i.row0 + q.y * i.row1 + q.z * i.row2 + i.row3;
	float fog = saturate((clipPos.w - FOG_START) / max(FOG_END - FOG_START, 1.0)) * FOG_MAX;

	PS_OUT o;
	o.color = float4(lerp(color, FOG_COLOR, fog), 1.0);
	o.depth = clipPos.z / clipPos.w;

	return o;
}
