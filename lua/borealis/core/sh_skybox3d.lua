local VS, DEPTH_PS, COMPOSITE_PS, QUAD_VS = "borealis_water_vs30", "borealis_waterdepth_ps30", "borealis_skydepth_ps30", "borealis_passthrough_vs30"
local SPRITE_VS, SPRITE_PS = "borealis_detaildepth_vs30", "borealis_detaildepth_ps30"

if SERVER then
	shaderpack.AddResources({ VS, DEPTH_PS, COMPOSITE_PS, QUAD_VS, SPRITE_VS, SPRITE_PS })

	return
end

local skybox3d = shaderpack.skybox3d or {}
shaderpack.skybox3d = skybox3d

local bspdata, depthslices = bspdata, shaderpack.depthslices
local ENABLED = CreateClientConVar("borealis_skybox3d", "1", true, false, "introduces 3d skybox depth so effects can be drawn properly in it")
local SKY_3D = GetConVar("r_3dsky")
local DETAIL_DIST, DETAIL_FADE, DRAW_DETAIL = GetConVar("cl_detaildist"), GetConVar("cl_detailfade"), GetConVar("r_drawdetailprops")
local SPRITE_ALPHA_REF = 0.5
local MESH_QUADS = 10000
local SKIP_FLAGS = bit.bor(SURF_SKY2D, SURF_SKY, SURF_WARP, SURF_TRANS, SURF_NODRAW, SURF_HINT, SURF_SKIP)
local CUTOUT_FLAGS = 128 + 256 + 2097152
local ALPHATEST_FLAG = 256
local BEYOND_MARGIN = 1
local MESH_TRIS = 10000
local RT_FLAGS = 1 + 4 + 8
local R32F = 27
local IDENTITY = Matrix()

local meshes, skyClusters, buildCo, bounds
local cutouts, sprites = {}, {}
local spriteMat
local depthView = { type = "3D", x = 0, y = 0 }
local depthMat, compositeMat, skyRT, copyRT
local visibleCluster, visibleResult = -2, false

skybox3d.Camera = bspdata.SkyCamera

function skybox3d.ToWorldVector(v)
	return Vector(bspdata.SkyToWorld(v.x, v.y, v.z))
end

local function destroy()
	for _, m in ipairs(meshes or {}) do
		m:Destroy()
	end

	for _, c in ipairs(cutouts) do
		for _, m in ipairs(c.meshes) do
			m:Destroy()
		end
	end
	cutouts = {}

	for _, m in ipairs(sprites) do
		m:Destroy()
	end
	sprites = {}
	spriteMat = nil

	meshes = nil
end

local function boxPlanes()
	local cam, m = bspdata.SkyCamera(), BEYOND_MARGIN

	return {
		{ 1, 0, 0, cam.x0 + m }, { -1, 0, 0, m - cam.x1 },
		{ 0, 1, 0, cam.y0 + m }, { 0, -1, 0, m - cam.y1 },
		{ 0, 0, 1, cam.z0 + m }, { 0, 0, -1, m - cam.z1 },
	}
end

local function outsideParts(poly, planes, emit, stride)
	for _, p in ipairs(planes) do
		local inside, beyond = bspdata.SplitPolygon(poly, p[1], p[2], p[3], p[4], stride)
		if beyond then emit(beyond) end
		if not inside then return end
		poly = inside
	end

	bspdata.SolidParts(poly, emit, stride)
end

local function clipOutside(tris, stride, planes, yieldIfOverBudget)
	local toWorld = bspdata.SkyToWorld
	local kept, n = {}, 0
	local function emit(poly)
		for i = stride + 1, #poly - stride * 2 + 1, stride do
			for k = 0, stride - 1 do
				kept[n + 1 + k] = poly[1 + k]
				kept[n + stride + 1 + k] = poly[i + k]
				kept[n + stride * 2 + 1 + k] = poly[i + stride + k]
			end
			n = n + stride * 3
		end
	end
	for i = 1, #tris, stride * 3 do
		local poly = {}
		for v = 0, 2 do
			local o, at = i + v * stride, v * stride
			poly[at + 1], poly[at + 2], poly[at + 3] = toWorld(tris[o], tris[o + 1], tris[o + 2])
			for k = 3, stride - 1 do
				poly[at + 1 + k] = tris[o + k]
			end
		end
		outsideParts(poly, planes, emit, stride)
		yieldIfOverBudget()
	end

	return kept, n
end

local function buildMeshes(kept, n, stride)
	local out = {}
	local total = n / (stride * 3)
	local pos = Vector()
	for first = 0, total - 1, MESH_TRIS do
		local count = math.min(MESH_TRIS, total - first)
		local m = Mesh()
		mesh.Begin(m, MATERIAL_TRIANGLES, count)
		for v = first * 3, (first + count) * 3 - 1 do
			local o = v * stride
			pos:SetUnpacked(kept[o + 1], kept[o + 2], kept[o + 3])
			mesh.Position(pos)
			mesh.TexCoord(0, kept[o + 4] or 0, kept[o + 5] or 0)
			mesh.Color(255, 255, 255, 255)
			mesh.AdvanceVertex()
		end
		mesh.End()
		out[#out + 1] = m
		coroutine.yield()
	end

	return out
end

local function cutoutMaterial(name)
	local mat = Material(name)
	local params = { ["$color_depth"] = 1, ["$nocull"] = 1, ["$alphatest"] = 1 }
	local ref = mat:GetFloat("$alphatestreference")
	if ref and ref > 0 then
		params["$alphatestreference"] = ref
	end

	local depth = CreateMaterial("borealis_skybox3d_cutout/" .. name, "DepthWrite", params)
	depth:SetTexture("$basetexture", mat:GetTexture("$basetexture"))

	return depth
end

local function writeMeshes(tris, cutoutTris)
	local yieldIfOverBudget = bspdata.FrameBudget()
	local planes = boxPlanes()
	local kept, n = clipOutside(tris, 3, planes, yieldIfOverBudget)

	local x0, y0, z0, x1, y1, z1 = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
	for i = 1, n, 3 do
		local x, y, z = kept[i], kept[i + 1], kept[i + 2]
		if x < x0 then x0 = x end
		if x > x1 then x1 = x end
		if y < y0 then y0 = y end
		if y > y1 then y1 = y end
		if z < z0 then z0 = z end
		if z > z1 then z1 = z end
	end
	bounds = { x0, y0, z0, x1, y1, z1 }

	local built = {}
	for name, list in pairs(cutoutTris) do
		local cutKept, cutN = clipOutside(list, 5, planes, yieldIfOverBudget)
		if cutN > 0 then
			built[#built + 1] = { material = cutoutMaterial(name), meshes = buildMeshes(cutKept, cutN, 5) }
		end
	end

	cutouts = built
	meshes = buildMeshes(kept, n, 3)
end

local function materialKind(name)
	local mat = Material(name)
	if mat:IsError() then return nil end

	local flags = mat:GetInt("$flags")
	if bit.band(flags, ALPHATEST_FLAG) ~= 0 then
		local tex = mat:GetTexture("$basetexture")

		return tex and not tex:IsError() and "cutout" or nil
	end

	return bit.band(flags, CUTOUT_FLAGS) == 0 and "opaque" or nil
end

local function addStaticProps(out)
	local cutoutTris, kinds = {}, {}
	local meshesByModel = {}
	local m, scale = Matrix(), Vector()
	for _, prop in ipairs(bspdata.StaticProps()) do
		local o = prop.origin
		if prop.model and bspdata.InSkybox(o.x, o.y, o.z) then
			local parts = meshesByModel[prop.model]
			if parts == nil then
				parts = util.GetModelMeshes(prop.model, 0) or false
				meshesByModel[prop.model] = parts
			end

			m:Identity()
			m:SetTranslation(o)
			m:SetAngles(prop.angles)
			scale:SetUnpacked(prop.scale, prop.scale, prop.scale)
			m:Scale(scale)
			for _, part in ipairs(parts or {}) do
				local kind = kinds[part.material]
				if kind == nil then
					kind = materialKind(part.material) or false
					kinds[part.material] = kind
				end

				if kind == "opaque" then
					for _, v in ipairs(part.triangles) do
						local p = m * v.pos
						local n = #out
						out[n + 1], out[n + 2], out[n + 3] = p.x, p.y, p.z
					end
				elseif kind == "cutout" then
					local list = cutoutTris[part.material]
					if not list then
						list = {}
						cutoutTris[part.material] = list
					end

					for _, v in ipairs(part.triangles) do
						local p = m * v.pos
						local n = #list
						list[n + 1], list[n + 2], list[n + 3], list[n + 4], list[n + 5] = p.x, p.y, p.z, v.u, v.v
					end
				end
			end

			coroutine.yield()
		end
	end

	return out, cutoutTris
end

local function outsidePlayable(x, y, z)
	if not bspdata.InSkybox(x, y, z) then return false end

	local wx, wy, wz = bspdata.SkyToWorld(x, y, z)

	return bspdata.BeyondWorld(wx, wy, wz, BEYOND_MARGIN) or bspdata.ClusterAt(wx, wy, wz) < 0
end

local function buildSprites()
	local detail = bspdata.DetailSpriteQuads(outsidePlayable)
	if not detail or detail.count == 0 then return end

	local source = Material(detail.material)
	local tex = source:GetTexture("$basetexture")
	if source:IsError() or not tex or tex:IsError() then return end

	local ratio = source:Width() / math.max(source:Height(), 1)
	local vScale = ratio > 1 and ratio or 1
	local scale = bspdata.SkyCamera().scale
	local quads, built = detail.quads, {}
	local pos, offset = Vector(), Vector()
	local function corner(cx, cy, u, v)
		offset:SetUnpacked(cx * scale, cy * scale, 0)
		mesh.Position(pos)
		mesh.Normal(offset)
		mesh.TexCoord(0, u, v * vScale)
		mesh.Color(255, 255, 255, 255)
		mesh.AdvanceVertex()
	end

	for first = 0, detail.count - 1, MESH_QUADS do
		local count = math.min(MESH_QUADS, detail.count - first)
		local m = Mesh()
		mesh.Begin(m, MATERIAL_QUADS, count)
		for i = first, first + count - 1 do
			local o = i * 9
			pos:SetUnpacked(bspdata.SkyToWorld(quads[o + 1], quads[o + 2], quads[o + 3]))
			local hw, rise = quads[o + 4], quads[o + 5]
			local u0, v0, u1, v1 = quads[o + 6], quads[o + 7], quads[o + 8], quads[o + 9]
			corner(hw, 0, u1, v1)
			corner(hw, rise, u1, v0)
			corner(-hw, rise, u0, v0)
			corner(-hw, 0, u0, v1)
		end
		mesh.End()
		built[#built + 1] = m
		coroutine.yield()
	end

	spriteMat = CreateShaderMaterial("borealis_skybox3d_sprites_" .. os.time(), {
		["$pixshader"] = SPRITE_PS,
		["$vertexshader"] = SPRITE_VS,
		["$alpha_blend"] = 0,
		["$nocull"] = 1,
		["$ignorez"] = 0,
		["$depthtest"] = 1,
		["$c0_x"] = SPRITE_ALPHA_REF,
		["$c0_y"] = 0, ["$c0_z"] = 0, ["$c0_w"] = 0,
	})
	spriteMat:SetTexture("$basetexture", tex)
	spriteMat:SetFloat("$c0_w", 1 / (scale * scale))
	sprites = built
end

local function buildRoutine()
	if not bspdata.WaitVis() then return end

	local skybox = bspdata.SkyboxPVS()
	if not skybox then return end

	skyClusters = bspdata.SkyClusters(skybox)
	writeMeshes(addStaticProps(bspdata.SkyboxTriangles(SKIP_FLAGS)))
	buildSprites()
	hook.Run("Skybox3DReady")
end

local function stepBuild()
	if not buildCo then return end

	local ok, why = coroutine.resume(buildCo)
	if not ok then
		buildCo = nil
		hook.Remove("Think", "borealis_skybox3d_build")
		ErrorNoHalt("[skybox3d] " .. tostring(why) .. "\n")
	elseif coroutine.status(buildCo) == "dead" then
		buildCo = nil
		hook.Remove("Think", "borealis_skybox3d_build")
	end
end

function skybox3d.Ready()
	return meshes ~= nil and #meshes > 0
end

function skybox3d.Visible(eye)
	if not skybox3d.Ready() or not SKY_3D:GetBool() then return false end

	local cluster = bspdata.ClusterAt(eye.x, eye.y, eye.z)
	if cluster == visibleCluster then return visibleResult end
	visibleCluster = cluster

	if cluster < 0 then
		visibleResult = false

		return false
	end

	local pvs = bspdata.PVS(cluster)
	visibleResult = not pvs
	if pvs then
		for c in pairs(skyClusters) do
			if pvs[c] then
				visibleResult = true
				break
			end
		end
	end

	return visibleResult
end

local function drawMeshes()
	cam.PushModelMatrix(IDENTITY, false)
	for _, m in ipairs(meshes) do
		m:Draw()
	end
	cam.PopModelMatrix()
end

local function drawCutouts()
	cam.PushModelMatrix(IDENTITY, false)
	for _, c in ipairs(cutouts) do
		render.SetMaterial(c.material)
		for _, m in ipairs(c.meshes) do
			m:Draw()
		end
	end
	cam.PopModelMatrix()
end

local function drawSprites()
	if not spriteMat or #sprites == 0 or not DRAW_DETAIL:GetBool() then return end

	local dist = DETAIL_DIST:GetFloat()
	local fadeStart = math.max(dist - DETAIL_FADE:GetFloat(), 0)
	local maxSq = dist * dist
	local fadeSq = math.min(fadeStart * fadeStart, maxSq - 1)
	spriteMat:SetFloat("$c0_y", fadeSq)
	spriteMat:SetFloat("$c0_z", 1 / math.max(maxSq - fadeSq, 1))
	render.SetMaterial(spriteMat)
	cam.PushModelMatrix(IDENTITY, false)
	for _, m in ipairs(sprites) do
		m:Draw()
	end
	cam.PopModelMatrix()
end

local function ensureTargets()
	local w, h = shaderpack.ViewSize()
	skyRT = shaderpack.SizedRT("borealis_skybox3d_depth", w, h, RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_SEPARATE, RT_FLAGS, IMAGE_FORMAT_RGBA16161616F)
	copyRT = shaderpack.SizedRT("borealis_skybox3d_copy", w, h, RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_NONE, RT_FLAGS, R32F)
	if not skyRT or not copyRT then return false end

	return true, w, h
end

local function farthest(eye)
	local ex, ey, ez = eye:Unpack()
	local dx = math.max(math.abs(bounds[1] - ex), math.abs(bounds[4] - ex))
	local dy = math.max(math.abs(bounds[2] - ey), math.abs(bounds[5] - ey))
	local dz = math.max(math.abs(bounds[3] - ez), math.abs(bounds[6] - ez))

	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function writeDepthTexture(eye)
	if not depthslices.DepthPassFresh() then return end

	local ok, w, h = ensureTargets()
	if not ok then return end

	local depth = depthslices.Depth()
	if not depth then return end

	local vs = render.GetViewSetup(true)
	depthView.w, depthView.h = w, h
	depthView.origin, depthView.angles = vs.origin, vs.angles
	depthView.fov, depthView.aspect = vs.fov, vs.aspect
	depthView.znear, depthView.zfar = vs.znear, math.max(vs.zfar, farthest(eye))

	render.PushRenderTarget(skyRT)
	render.Clear(0, 0, 0, 0, true, true)
	cam.Start(depthView)
	render.SetMaterial(depthMat)
	render.OverrideDepthEnable(true, true)
	drawMeshes()
	drawSprites()
	render.OverrideDepthEnable(false, false)
	cam.End3D()
	render.PopRenderTarget()

	render.PushRenderTarget(depth)
	render.CopyRenderTargetToTexture(copyRT)
	compositeMat:SetTexture("$basetexture", copyRT)
	compositeMat:SetTexture("$texture1", skyRT)
	compositeMat:SetFloat("$c0_x", 1 / w)
	compositeMat:SetFloat("$c0_y", 1 / h)
	render.SetMaterial(compositeMat)
	shaderpack.DrawScreenQuad()
	render.PopRenderTarget()

	return true
end

local depthWritten = false

function skybox3d.DepthTexture()
	return depthWritten and skyRT or nil
end

local function writeHardwareDepth()
	render.SetMaterial(depthMat)
	render.OverrideColorWriteEnable(true, false)
	render.OverrideAlphaWriteEnable(true, false)
	render.OverrideDepthEnable(true, true)
	drawMeshes()
	drawCutouts()
	drawSprites()
	render.OverrideDepthEnable(false, false)
	render.OverrideAlphaWriteEnable(false, false)
	render.OverrideColorWriteEnable(false, false)
end

local function draw(bDepth, bSkybox, b3DSky)
	if bDepth or b3DSky or not shaderpack.ViewAllowed() then return end
	depthWritten = false
	local eye = EyePos()
	if not skybox3d.Visible(eye) then return end

	depthWritten = writeDepthTexture(eye) == true
	writeHardwareDepth()
end

local function stop()
	hook.Remove("PreDrawOpaqueRenderables", "borealis_skybox3d")
	hook.Remove("Think", "borealis_skybox3d_build")
	buildCo = nil
	destroy()
	depthWritten = false
	visibleCluster = -2
end

local function start()
	stop()

	depthMat = CreateShaderMaterial("borealis_skybox3d_depth_" .. os.time(), {
		["$pixshader"] = DEPTH_PS,
		["$vertexshader"] = VS,
		["$alpha_blend"] = 0,
		["$nocull"] = 1,
		["$ignorez"] = 0,
		["$depthtest"] = 1,
	})
	compositeMat = CreateShaderMaterial("borealis_skybox3d_composite_" .. os.time(), {
		["$pixshader"] = COMPOSITE_PS,
		["$vertexshader"] = QUAD_VS,
		["$alpha_blend"] = 0,
		["$linearread_basetexture"] = 1,
		["$linearread_texture1"] = 1,
		["$linearwrite"] = 1,
		["$ignorez"] = 1,
		["$c0_x"] = 0, ["$c0_y"] = 0, ["$c0_z"] = 0, ["$c0_w"] = 0,
	})

	shaderpack.AfterWorld("borealis_skybox3d", function()
		if not skybox3d.Camera() then return end

		buildCo = coroutine.create(buildRoutine)
		hook.Add("Think", "borealis_skybox3d_build", stepBuild)
		hook.Add("PreDrawOpaqueRenderables", "borealis_skybox3d", draw)
	end)
end

shaderpack.Toggle("borealis_skybox3d", ENABLED, { VS, DEPTH_PS, COMPOSITE_PS, QUAD_VS, SPRITE_VS, SPRITE_PS }, start, stop)()
