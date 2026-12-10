const float4x4 cModelViewProj : register(c4);

struct VS_INPUT
{
	float4 pos    : POSITION;
	float3 corner : NORMAL;
	float2 uv     : TEXCOORD0;
};

struct VS_OUTPUT
{
	float4 projPos : POSITION;
	float2 uv      : TEXCOORD0;
	float4 color   : TEXCOORD1;
	float3 wpos    : TEXCOORD2;
	float4 spos    : TEXCOORD3;
};

float3 EyePosition()
{
	float3 r0 = float3(cModelViewProj[0][0], cModelViewProj[1][0], cModelViewProj[2][0]);
	float3 r1 = float3(cModelViewProj[0][1], cModelViewProj[1][1], cModelViewProj[2][1]);
	float3 r2 = float3(cModelViewProj[0][3], cModelViewProj[1][3], cModelViewProj[2][3]);
	float3 d = -float3(cModelViewProj[3][0], cModelViewProj[3][1], cModelViewProj[3][3]);
	float3 c12 = cross(r1, r2);

	return (d.x * c12 + d.y * cross(r2, r0) + d.z * cross(r0, r1)) / dot(r0, c12);
}

VS_OUTPUT main(VS_INPUT i)
{
	VS_OUTPUT o;
	float3 ofs = i.pos.xyz - EyePosition();
	float2 side = float2(-ofs.y, ofs.x);
	side *= rsqrt(max(dot(side, side), 1e-12));
	float3 world = i.pos.xyz + float3(side * i.corner.x, i.corner.y);

	o.projPos = mul(float4(world, 1.0), cModelViewProj);
	o.spos    = o.projPos;
	o.uv      = i.uv;
	o.color   = float4(dot(ofs, ofs), 0.0, 0.0, 0.0);
	o.wpos    = world;

	return o;
}
