static const float3 WATER_SCATTER = float3(0.0, 0.05, 0.1);
static const float WATER_SCATTER_REF_LUMA = 0.3;

static const float3 WATER_INSCATTER = float3(0.05, 0.28, 0.38);
static const float WATER_INSCATTER_DOWN = 0.35;
static const float WATER_INSCATTER_UP = 1.6;

float WaterLuma(float3 c) {
    return dot(c, float3(0.2126, 0.7152, 0.0722));
}

float3 WaterTint(float3 base, float4 tint) {
    return lerp(base, tint.xyz * WaterLuma(base), tint.w);
}

float3 WaterScatter(float3 zenithColor, float4 tint) {
    return WaterTint(WATER_SCATTER, tint) * min(WaterLuma(zenithColor) / WATER_SCATTER_REF_LUMA, 1.5);
}

float3 WaterInScatter(float3 zenithColor, float4 tint, float3 absorb, float3 rayDir, float depthBelowSurface) {
    float sky = min(WaterLuma(zenithColor) / WATER_SCATTER_REF_LUMA, 1.5);
    float direction = lerp(WATER_INSCATTER_DOWN, WATER_INSCATTER_UP, rayDir.z * 0.5 + 0.5);
    float3 lightAtDepth = exp(-absorb * max(depthBelowSurface, 0.0));

    return WaterTint(WATER_INSCATTER, tint) * sky * direction * lightAtDepth;
}

#define SLICE_TOLERANCE 1.05
#define SEABED_FAR 1e6

float SceneDepth(float engineDepth, float frameAlpha) {
    float slice = floor(frameAlpha * 255.0 + 0.5) - 1.0;
    float nearer = slice < 0.0 ? 0.0 : SLICE_NEAR * pow(SLICE_RATIO, slice);
    float farther = SLICE_NEAR * pow(SLICE_RATIO, slice + 1.0);
    bool occluded = slice < SLICES - 1.0 && engineDepth > farther * SLICE_TOLERANCE;

    return occluded ? (nearer + farther) * 0.5 : engineDepth;
}

float SeabedDepth(float depthSample, float frameAlpha, float skyWallSample) {
    float engineDepth = depthSample * DEPTH_SCALE;
    float depth = SceneDepth(engineDepth, frameAlpha);
    float skyWall = skyWallSample * DEPTH_SCALE;
    bool occluded = depth < engineDepth;
    bool sky = IsSkyDepth(depthSample);
    bool pastSkyWall = skyWall > 0.0 && (occluded ? (sky || engineDepth >= skyWall) && depth * SLICE_RATIO >= skyWall : depth >= skyWall);

    return pastSkyWall || (!occluded && sky) ? SEABED_FAR : depth;
}

float3 WaterAttenuate(float3 scene, float distance, float3 absorb, float3 scatter) {
    float3 transmission = exp(-absorb * max(distance, 0.0));
    return scene * transmission + scatter * (1.0 - transmission);
}
