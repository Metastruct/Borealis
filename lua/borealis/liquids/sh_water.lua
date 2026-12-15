local NOISE = "shaderpack/procsky/fognoise"

if SERVER then
	shaderpack.AddResources({ "borealis_water_vs30", "borealis_water_ps30", "borealis_underwater_ps30", "borealis_water_skyfill_ps30", "borealis_water_sun_ps30", "borealis_waterdepth_ps30", "borealis_wakesim_ps30", "borealis_waterwall_ps30" }, { NOISE })

	return
end

local surfacewater = shaderpack.surfacewater or {}
shaderpack.surfacewater = surfacewater
surfacewater.above = surfacewater.above or {}
local procsky, bspdata, depthslices, cover = shaderpack.procsky, bspdata, shaderpack.depthslices, shaderpack.cover

require("skyboxer")

local MURK_REF_FOG_END, MURK_MIN, MURK_MAX = 1000, 0.25, 4
local WATER_ABSORB = Vector(4, 1.5, 0.9) * 0.001
local MATERIAL_TINT = 0.5
local DEFAULT_FOG = { absorb = WATER_ABSORB, tint = { 0, 0, 0, 0 }, reflect = Vector(1, 1, 1) }

local WATER_ENABLED = CreateClientConVar("borealis_water", "1", true, false, "draw the custom water surface and underwater effects")


local function bodyKey(name)
	name = name:lower():gsub("^maps/[^/]+/", "")

	return (name:gsub("_%-?%d+_%-?%d+_%-?%d+$", ""))
end

local SUN_DEFAULT_MATERIAL = "sprites/light_glow02_add_noz"
local function readSunMaterials()
	local f, lump = bspdata.OpenLumps()
	if not f then return {} end

	local entities = lump(0)
	f:Close()

	local names = {}
	for block in entities:gmatch("%b{}") do
		local kv = {}
		for k, v in block:gmatch("\"([^\"]+)\"%s+\"([^\"]*)\"") do
			kv[k:lower()] = v
		end

		if kv.classname == "env_sun" then
			for _, key in ipairs({"material", "overlaymaterial"}) do
				local name = (kv[key] and kv[key] ~= "" and kv[key] or SUN_DEFAULT_MATERIAL):lower():gsub("%.vmt$", "")
				names[name] = true
			end
		end
	end

	local mats = {}
	for name in pairs(names) do
		mats[#mats + 1] = Material(name)
	end

	return mats
end

local function readSurfaceWaterBrushes()
	local vis = bspdata.LoadVis()
	local function visibleClusters(pos)
		if not vis then return end

		return bspdata.PVS(bspdata.ClusterAt(pos.x, pos.y, pos.z))
	end

	local ice = shaderpack.ice
	local winter = ice and ice.Active()
	local skyboxPVS = vis and shaderpack.skybox3d and shaderpack.skybox3d.Camera() and bspdata.SkyboxPVS()
	local groups, walls = {}, {}
	for _, face in ipairs(bspdata.WaterFaces(true, true)) do
		local name = face.name
		local sky = false
		if skyboxPVS and face.model == 0 then
			for cluster in pairs(face.clusters) do
				if skyboxPVS[cluster] then
					sky = true
					break
				end
			end
		end

		if face.wall then
			face.sky = sky
			walls[#walls + 1] = face
			continue
		end

		local frozen = winter and ice.FaceFreezes(face) or false
		local key = string.format("%s|%.5f|%.5f|%.5f|%.5f|%d|%s|%s", bodyKey(name), face.su, face.ou, face.sv, face.ov, math.Round(face.dist), tostring(frozen), tostring(sky))
		local g = groups[key]
		if not g then
			g = { body = bodyKey(name), materials = {name}, model = face.model, su = face.su, ou = face.ou, sv = face.sv, ov = face.ov, verts = {}, clusters = {}, frozen = frozen, sky = sky }
			groups[key] = g
		else
			g.materials[#g.materials + 1] = name
		end

		for cluster in pairs(face.clusters) do
			g.clusters[cluster] = true
		end

		local t = g.verts
		for _, v in ipairs(face.tris) do
			t[#t + 1] = v
		end
	end

	return groups, visibleClusters, walls
end

local function getWaterBrushEntity(mi)
	if mi == 0 then return end

	local want = "*" .. mi
	for _, e in ents.Iterator() do
		if e:GetModel() == want then return e end
	end
end

surfacewater.originals = surfacewater.originals or {}

local function rememberOriginal(mat)
	local name = mat:GetName()
	local original = surfacewater.originals[name]
	if not original then
		original = {
			forcecheap = mat:GetInt("$forcecheap") or 0,
			forceexpensive = mat:GetInt("$forceexpensive") or 0,
			fogend = mat:GetFloat("$fogend"),
			alpha = mat:GetFloat("$alpha") or 1,
			flags = mat:GetInt("$flags") or 0,
			underwateroverlay = mat:GetString("$underwateroverlay"),
		}
		surfacewater.originals[name] = original
	end
	if original.fogcolor == nil then
		original.fogcolor = mat:GetVector("$fogcolor") or false
		original.reflecttint = mat:GetVector("$reflecttint") or false
	end

	return original
end

local function luma(v)
	return 0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z
end

local function fogAbsorb(color)
	local function density(c)
		return -math.log(math.Clamp(math.max(c, 0) ^ 2.2, 0.02, 0.98))
	end

	local d = Vector(density(color.x), density(color.y), density(color.z))
	local mean = (WATER_ABSORB.x + WATER_ABSORB.y + WATER_ABSORB.z) / (d.x + d.y + d.z)

	return LerpVector(MATERIAL_TINT, WATER_ABSORB, d * mean)
end

local function waterFog(original)
	if not original then return DEFAULT_FOG end

	local fogEnd = original.fogend
	local murk = fogEnd and fogEnd > 0 and fogEnd < 1e5 and math.Clamp(MURK_REF_FOG_END / fogEnd, MURK_MIN, MURK_MAX) or 1
	local color = original.fogcolor
	local brightness = color and luma(color) or 0
	local reflect = original.reflecttint

	return {
		absorb = (brightness > 0 and fogAbsorb(color) or WATER_ABSORB) * murk,
		tint = brightness > 0 and { color.x / brightness, color.y / brightness, color.z / brightness, MATERIAL_TINT } or DEFAULT_FOG.tint,
		reflect = reflect and LerpVector(MATERIAL_TINT, DEFAULT_FOG.reflect, reflect) or DEFAULT_FOG.reflect,
	}
end

local function restoreWaterMaterials()
	for name, original in pairs(surfacewater.originals) do
		local mat = Material(name)
		mat:SetInt("$forcecheap", original.forcecheap)
		mat:SetInt("$forceexpensive", original.forceexpensive)
		if original.fogend then mat:SetFloat("$fogend", original.fogend) end
		mat:SetFloat("$alpha", original.alpha)
		mat:SetInt("$flags", original.flags)
		if original.underwateroverlay then mat:SetString("$underwateroverlay", original.underwateroverlay) end
	end
end

local MATERIAL_VAR_TRANSLUCENT = 2097152
local function prepareWaterBodyMaterials(matNames)
	local above, below
	for _, surfaceMatName in ipairs(matNames) do
		local surfaceMat = Material(surfaceMatName)
		local original = rememberOriginal(surfaceMat)
		above = above or original
		surfaceMat:SetInt("$forcecheap", 1)
		surfaceMat:SetInt("$forceexpensive", 0)

		surfaceMat:SetInt("$fogend", 1e6)
		surfaceMat:SetFloat("$alpha", 0.99)
		surfaceMat:SetInt("$flags", bit.bor(surfaceMat:GetInt("$flags"), 4, MATERIAL_VAR_TRANSLUCENT))

		local underWaterMatName = surfaceMat:GetString("$bottommaterial")
		if not underWaterMatName or underWaterMatName == "" then continue end

		local underWaterMat = Material(underWaterMatName)
		local bottom = rememberOriginal(underWaterMat)
		if original == above then below = bottom end
		underWaterMat:SetInt("$fogend", 1e6)
		underWaterMat:SetString("$underwateroverlay", "")

		underWaterMat:SetInt("$forcecheap", 1)
		underWaterMat:SetInt("$forceexpensive", 0)

		underWaterMat:SetFloat("$alpha", 0.99)
		underWaterMat:SetInt("$flags", bit.bor(underWaterMat:GetInt("$flags"), 4, MATERIAL_VAR_TRANSLUCENT))
	end

	return above, below or above
end

local SURF_MAT, WALL_MAT, DEPTH_MAT
local surfaceMats = {}
local meshes, walls = {}, {}
local visibleClusters = function() end

local function removeMeshes()
	for _, t in ipairs({ meshes, walls }) do
		for k, m in pairs(t) do
			if m.mesh then m.mesh:Destroy() end
			if m.under then m.under:Destroy() end
			for _, d in pairs(m.damageMeshes or {}) do
				for _, field in ipairs({ "mark", "ice", "holes", "markUnder", "iceUnder" }) do
					for _, msh in ipairs(d[field] or {}) do
						msh:Destroy()
					end
				end
			end
			t[k] = nil
		end
	end
end

local OPENNESS_GRID = 6
local OPENNESS_HEIGHT = 4
local OPENNESS_LENGTH = 32768
local opennessTrace = { mask = MASK_SOLID_BRUSHONLY, start = Vector(), endpos = Vector(), output = {} }

local function bodyOpenness(g)
	local start, endpos = opennessTrace.start, opennessTrace.endpos
	local open, total = 0, 0
	for x = 0, OPENNESS_GRID - 1 do
		for y = 0, OPENNESS_GRID - 1 do
			start:SetUnpacked(
				g.minX + (x + 0.5) / OPENNESS_GRID * (g.maxX - g.minX),
				g.minY + (y + 0.5) / OPENNESS_GRID * (g.maxY - g.minY),
				g.surfaceZ + OPENNESS_HEIGHT
			)
			endpos:Set(start)
			endpos.z = endpos.z + OPENNESS_LENGTH
			local tr = util.TraceLine(opennessTrace)
			if not tr.StartSolid then
				total = total + 1
				if not tr.Hit or tr.HitSky then open = open + 1 end
			end
		end
	end

	return total > 0 and open / total or 1
end

local LIGHT_SAMPLES, LIGHT_LIFT = 16, 4
local LIGHT_UP = Vector(0, 0, 1)
local lightPos = Vector()

local function bodyLight(g, ent)
	local verts = g.verts
	local tris = #verts / 3
	local stride = math.max(1, math.floor(tris / LIGHT_SAMPLES))
	local r, gr, b, n = 0, 0, 0, 0
	for t = 0, tris - 1, stride do
		local a, bv, c = verts[t * 3 + 1], verts[t * 3 + 2], verts[t * 3 + 3]
		lightPos:SetUnpacked((a.x + bv.x + c.x) / 3, (a.y + bv.y + c.y) / 3, (a.z + bv.z + c.z) / 3 + LIGHT_LIFT)
		if ent then lightPos:Set(ent:LocalToWorld(lightPos)) end
		if bit.band(util.PointContents(lightPos), CONTENTS_SOLID) == 0 then
			local l, d = render.ComputeLighting(lightPos, LIGHT_UP), render.ComputeDynamicLighting(lightPos, LIGHT_UP)
			r, gr, b, n = r + l.x - d.x, gr + l.y - d.y, b + l.z - d.z, n + 1
		end
	end
	if n == 0 then return { 0, 0, 0 } end

	return {
		math.Clamp(math.floor(r / n * 127.5), 0, 255),
		math.Clamp(math.floor(gr / n * 127.5), 0, 255),
		math.Clamp(math.floor(b / n * 127.5), 0, 255),
	}
end

local function iceLift(g)
	local ice = shaderpack.ice

	return g.frozen and not g.sky and ice and ice.HEIGHT_OFFSET or 0
end

local function underLift()
	local ice = shaderpack.ice

	return ice and -ice.THICKNESS or 0
end

local underPosition = Vector()

local function fillUnderMesh(msh, g)
	local lift = underLift()
	local lights = g.lights
	mesh.Begin(msh, MATERIAL_TRIANGLES, #g.verts / 3)
	for i, v in ipairs(g.verts) do
		local light = lights[i]
		underPosition:SetUnpacked(v.x, v.y, v.z + lift)
		mesh.Position(underPosition)
		mesh.TexCoord(0, 0, 0)
		mesh.Color(0, light[1], light[2], light[3])
		mesh.AdvanceVertex()
	end
	mesh.End()
end

local function underMesh(g)
	if not g.frozen or g.sky or g.model ~= 0 or not g.lights then return g.mesh end

	if g.under == nil then
		local msh = Mesh(SURF_MAT)
		local ok, err = pcall(fillUnderMesh, msh, g)
		if ok then
			g.under = msh
		else
			pcall(mesh.End)
			msh:Destroy()
			g.under = false
			ErrorNoHalt("[borealis] ice underside mesh failed: " .. tostring(err) .. "\n")
		end
	end

	return g.under or g.mesh
end

local function writeBodyMesh(g, ent)
	if g.mesh then g.mesh:Destroy() end
	if g.under then g.under:Destroy() end
	g.under = nil

	local msh = Mesh(SURF_MAT)
	mesh.Begin(msh, MATERIAL_TRIANGLES, #g.verts / 3)
	local minX, minY, maxX, maxY, maxZ = math.huge, math.huge, -math.huge, -math.huge, -math.huge
	local lights = g.lights
	local flat = not lights and bodyLight(g, ent)
	local skybox3d = g.sky and shaderpack.skybox3d
	local lift = iceLift(g)
	local wx0, wy0, wz0, wx1, wy1, wz1 = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
	for i, v in ipairs(g.verts) do
		if ent then v = ent:LocalToWorld(v) end
		local light = flat or lights[i]
		if skybox3d then
			local w = skybox3d.ToWorldVector(v)
			mesh.Position(w)
			wx0, wy0, wz0 = math.min(wx0, w.x), math.min(wy0, w.y), math.min(wz0, w.z)
			wx1, wy1, wz1 = math.max(wx1, w.x), math.max(wy1, w.y), math.max(wz1, w.z)
		else
			mesh.Position(Vector(v.x, v.y, v.z + lift))
		end
		mesh.TexCoord(0, 0, 0)
		mesh.Color(0, light[1], light[2], light[3])
		mesh.AdvanceVertex()
		minX, minY = math.min(minX, v.x), math.min(minY, v.y)
		maxX, maxY, maxZ = math.max(maxX, v.x), math.max(maxY, v.y), math.max(maxZ, v.z)
	end

	mesh.End()
	g.mesh = msh
	g.minX, g.minY, g.maxX, g.maxY, g.surfaceZ = minX, minY, maxX, maxY, maxZ
	g.worldBox = skybox3d and { wx0, wy0, wz0, wx1, wy1, wz1 } or nil
	g.center = nil
	g.openness = bodyOpenness(g)
end

local function writeWallMesh(w, ent)
	if w.mesh then w.mesh:Destroy() end

	local msh = Mesh(SURF_MAT)
	mesh.Begin(msh, MATERIAL_TRIANGLES, #w.verts / 3)
	local light = bodyLight(w, ent)
	local skybox3d = w.sky and shaderpack.skybox3d
	local angles = ent and ent:GetAngles()
	local wx0, wy0, wz0, wx1, wy1, wz1 = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
	for i, v in ipairs(w.verts) do
		local n = w.normals[i]
		if ent then
			v = ent:LocalToWorld(v)
			n = Vector(n)
			n:Rotate(angles)
		end
		if skybox3d then
			v = skybox3d.ToWorldVector(v)
			wx0, wy0, wz0 = math.min(wx0, v.x), math.min(wy0, v.y), math.min(wz0, v.z)
			wx1, wy1, wz1 = math.max(wx1, v.x), math.max(wy1, v.y), math.max(wz1, v.z)
		end
		mesh.Position(v)
		mesh.TexCoord(0, math.atan2(n.y, n.x), n.z)
		mesh.Color(0, light[1], light[2], light[3])
		mesh.AdvanceVertex()
	end

	mesh.End()
	w.mesh = msh
	w.worldBox = skybox3d and { wx0, wy0, wz0, wx1, wy1, wz1 } or nil
end

local WATER_SURFACEPROPS = { water = true, slime = true, wade = true }

local function skySeamTriangles()
	local reach = 16
	local tris = {}
	for _, face in ipairs(bspdata.SkyPlaneFaces()) do
		local centre, top = Vector(), -math.huge
		for _, v in ipairs(face.poly) do
			centre:Add(v)
			top = math.max(top, v.z)
		end
		centre:Div(#face.poly)

		local surface
		for _, g in pairs(meshes) do
			if not g.sky and g.model == 0 and g.surfaceZ and top <= g.surfaceZ + 1
				and centre.x >= g.minX - reach and centre.x <= g.maxX + reach and centre.y >= g.minY - reach and centre.y <= g.maxY + reach then
				surface = g.surfaceZ
			end
		end

		local behind = centre - face.normal * reach
		local skyWater = false
		for _, g in pairs(surface and meshes or {}) do
			local b = g.worldBox
			if b and behind.x >= b[1] and behind.x <= b[4] and behind.y >= b[2] and behind.y <= b[5] and math.abs(b[6] - surface) <= reach then skyWater = true end
		end

		if skyWater then
			for n = 2, #face.poly - 1 do
				for _, v in ipairs({ face.poly[1], face.poly[n], face.poly[n + 1] }) do
					tris[#tris + 1] = v.x
					tris[#tris + 1] = v.y
					tris[#tris + 1] = v.z
				end
			end
		end
	end

	return tris
end

local function isWaterMaterial(name)
	local prop = Material(name):GetString("$surfaceprop")

	return not prop or WATER_SURFACEPROPS[prop:lower()] == true
end

local function buildMeshes()
	removeMeshes()

	if not SURF_MAT then return end

	local groups, visibility, wallFaces = readSurfaceWaterBrushes()
	visibleClusters = visibility or function() end

	local byMaterial = {}
	for key, g in pairs(groups) do
		if #g.verts >= 3 then
			local nonWater = not isWaterMaterial(g.materials[1])
			local above, below
			if not nonWater then above, below = prepareWaterBodyMaterials(g.materials) end
			local normalmap = Material(g.materials[1]):GetString("$normalmap") or "dev/water_normal"

			local body = {
				verts = g.verts, model = g.model, normalmap = normalmap, body = g.body, su = g.su, ou = g.ou, sv = g.sv, ov = g.ov,
				fogAbove = waterFog(above), fogBelow = waterFog(below), clusters = g.clusters, nonWater = nonWater,
				frozen = g.frozen, sky = g.sky,
			}
			if g.frozen then body.verts, body.lights = shaderpack.ice.Bake(g.verts) end
			if g.model == 0 then writeBodyMesh(body) end
			meshes[key] = body

			if not nonWater then
				for _, name in ipairs(g.materials) do
					byMaterial[name] = byMaterial[name] or {}
					table.insert(byMaterial[name], body)
				end
			end
		end
	end

	for _, face in ipairs(wallFaces or {}) do
		local top = -math.huge
		for _, v in ipairs(face.tris) do top = math.max(top, v.z) end

		local parent, gap = nil, math.huge
		for _, body in ipairs(byMaterial[face.name] or {}) do
			if body.model == face.model and body.sky == face.sky then
				local d = math.abs((body.surfaceZ or top) - top)
				if d < gap then parent, gap = body, d end
			end
		end

		if parent and #face.tris >= 3 then
			local w = walls[parent]
			if not w then
				w = { parent = parent, model = parent.model, sky = parent.sky, verts = {}, normals = {}, clusters = {} }
				walls[parent] = w
			end

			for cluster in pairs(face.clusters) do w.clusters[cluster] = true end
			for _, v in ipairs(face.tris) do
				w.verts[#w.verts + 1] = v
				w.normals[#w.normals + 1] = face.normal
			end
		end
	end

	for _, w in pairs(walls) do
		if w.model == 0 then writeWallMesh(w) end
	end

	shaderpack.skywall.SetExtra("water", skySeamTriangles())
end

local ENTITY_LOOKUP_INTERVAL = 1

local function updateEntityBody(g, write, now)
	if not IsValid(g.ent) and (not g.lookupAt or now - g.lookupAt > ENTITY_LOOKUP_INTERVAL) then
		g.lookupAt = now
		g.ent = getWaterBrushEntity(g.model)
	end

	local ent = g.ent
	g.hidden = not IsValid(ent) or ent:IsDormant()
	if g.hidden then return end

	local pos, ang = ent:GetPos(), ent:GetAngles()
	if not g.mesh or pos ~= g.pos or ang ~= g.ang then
		g.pos, g.ang = pos, ang
		write(g, ent)
	end
end

local function updateEntityBodies()
	local now = RealTime()
	for _, g in pairs(meshes) do
		if g.model ~= 0 then updateEntityBody(g, writeBodyMesh, now) end
	end
	for _, w in pairs(walls) do
		if w.model ~= 0 then updateEntityBody(w, writeWallMesh, now) end
	end
end

local function bodyDrawable(g, pvs, skyVisible)
	if not g.mesh or g.hidden or g.nonWater then return false end
	if g.sky then return skyVisible end
	if g.model ~= 0 or not pvs then return true end

	for cluster in pairs(g.clusters) do
		if pvs[cluster] then return true end
	end

	return false
end

local UNDER_MAT
local SKY_MAT
local SUN_MAT

local SHADERS = { "borealis_water_vs30", "borealis_water_ps30", "borealis_underwater_ps30", "borealis_water_skyfill_ps30", "borealis_water_sun_ps30", "borealis_wakesim_ps30", "borealis_passthrough_vs30", "borealis_waterwall_ps30" }
local materialSerial = 0

local function initialize()
	materialSerial = materialSerial + 1
	local suffix = os.time() .. "_" .. materialSerial
	local px, vs = "borealis_water_ps30", "borealis_water_vs30"
	UNDER_MAT = CreateShaderMaterial("water_underwater_" .. suffix, {
		["$pixshader"] = "borealis_underwater_ps30",
		["$vertexshader"] = vs,
		["$alpha_blend"] = 0,
		["$linearread_texture1"] = 1,
		["$linearread_texture2"] = 1,
		["$texture3"] = NOISE,
		["$linearread_texture3"] = 1,
		["$texture4"] = "vgui/black",
		["$linearread_texture4"] = 1,
		["$c0_x"] = 0, ["$c0_y"] = 0, ["$c0_z"] = 0, ["$c0_w"] = 0,
		["$c1_x"] = 0, ["$c1_y"] = 0, ["$c1_z"] = 0, ["$c1_w"] = 0,
		["$c2_x"] = 0, ["$c2_y"] = 0, ["$c2_z"] = 0, ["$c2_w"] = 0,
		["$c3_x"] = 0, ["$c3_y"] = 0, ["$c3_z"] = 0, ["$c3_w"] = 0,
	}, "screenspace_general_8tex")

	SKY_MAT = CreateShaderMaterial("water_skyfill_" .. suffix, {
		["$pixshader"] = "borealis_water_skyfill_ps30",
		["$vertexshader"] = vs,
		["$alpha_blend"] = 0,
		["$ignorez"] = 0,
	})

	SUN_MAT = CreateShaderMaterial("water_sun_" .. suffix, {
		["$pixshader"] = "borealis_water_sun_ps30",
		["$vertexshader"] = vs,
		["$texture1"] = NOISE,
		["$linearread_texture1"] = 1,
		["$alpha_blend"] = 0,
		["$additive"] = 1,
		["$ignorez"] = 0,
		["$c0_x"] = 0, ["$c0_y"] = 0, ["$c0_z"] = 0, ["$c0_w"] = 0,
		["$c1_x"] = 0, ["$c1_y"] = 0, ["$c1_z"] = 0, ["$c1_w"] = 0,
		["$c2_x"] = 0, ["$c2_y"] = 0, ["$c2_z"] = 0, ["$c2_w"] = 0,
	})

	SURF_MAT = CreateShaderMaterial("water_surface_" .. suffix, {
		["$pixshader"] = px,
		["$vertexshader"] = vs,
		["$alpha_blend"] = 0,
		["$writealpha"] = 1,
		["$linearread_texture1"] = 1,
		["$linearread_texture2"] = 1,
		["$texture3"] = NOISE,
		["$linearread_texture3"] = 1,
		["$linearread_texture4"] = 1,
		["$linearread_texture5"] = 1,
		["$linearread_texture6"] = 1,
		["$linearread_texture7"] = 1,
		["$c0_x"] = 0, ["$c0_y"] = 0, ["$c0_z"] = 0, ["$c0_w"] = 0,
		["$c1_x"] = 0, ["$c1_y"] = 0, ["$c1_z"] = 0, ["$c1_w"] = 0,
		["$c2_x"] = 0, ["$c2_y"] = 0, ["$c2_z"] = 0, ["$c2_w"] = 0,
		["$c3_x"] = 0, ["$c3_y"] = 0, ["$c3_z"] = 0, ["$c3_w"] = 0,
	}, "screenspace_general_8tex")

	WALL_MAT = CreateShaderMaterial("water_wall_" .. suffix, {
		["$pixshader"] = "borealis_waterwall_ps30",
		["$vertexshader"] = vs,
		["$alpha_blend"] = 0,
		["$writealpha"] = 1,
		["$linearread_texture1"] = 1,
		["$linearread_texture2"] = 1,
		["$linearread_texture4"] = 1,
		["$linearread_texture6"] = 1,
		["$c0_x"] = 0, ["$c0_y"] = 0, ["$c0_z"] = 0, ["$c0_w"] = 0,
		["$c1_x"] = 0, ["$c1_y"] = 0, ["$c1_z"] = 0, ["$c1_w"] = 0,
		["$c2_x"] = 0, ["$c2_y"] = 0, ["$c2_z"] = 0, ["$c2_w"] = 0,
		["$c3_x"] = 0, ["$c3_y"] = 0, ["$c3_z"] = 0, ["$c3_w"] = 0,
	}, "screenspace_general_8tex")
	surfaceMats = { SURF_MAT, WALL_MAT }

	DEPTH_MAT = shaderpack.Available({ "borealis_waterdepth_ps30" }) and CreateShaderMaterial("water_depth_" .. suffix, {
		["$pixshader"] = "borealis_waterdepth_ps30",
		["$vertexshader"] = vs,
		["$alpha_blend"] = 0,
		["$linearread_basetexture"] = 1,
		["$c0_x"] = 0, ["$c0_y"] = 0, ["$c0_z"] = 0, ["$c0_w"] = 0,
	}) or nil

	buildMeshes()
end

local toLinear, sunDir, setConstant, packColor = shaderpack.ToLinear, shaderpack.SunDir, shaderpack.SetConstant, shaderpack.PackColor

local SUN_TRACE_LENGTH = 32768
local SUN_TRACE_HEIGHT = 4
local SUN_TRACE_INTERVAL = 0.25
local sunTrace = { mask = MASK_SOLID_BRUSHONLY, output = {} }
local sunTraceEnd = Vector()
local eyeSurfacePoint = Vector()

local function sunReaches(pos, sun)
	sunTraceEnd:Set(sun)
	sunTraceEnd:Mul(SUN_TRACE_LENGTH)
	sunTraceEnd:Add(pos)
	sunTrace.start = pos
	sunTrace.endpos = sunTraceEnd
	local tr = util.TraceLine(sunTrace)

	return (not tr.Hit or tr.HitSky) and 1 or 0
end

local function bodySunlit(g, sun)
	local now = RealTime()
	if not g.sunlitAt or now - g.sunlitAt > SUN_TRACE_INTERVAL then
		g.sunlitAt = now
		g.center = g.center or Vector((g.minX + g.maxX) * 0.5, (g.minY + g.maxY) * 0.5, g.surfaceZ + SUN_TRACE_HEIGHT)
		g.sunlit = sunReaches(g.center, sun)
	end

	return g.sunlit
end

local AMBIENT_REFLECTANCE = 0.25
local ICE_AMBIENT_FILL = 0.5

local function bodyAmbient(g)
	local now = RealTime()
	if not g.ambientAt or now - g.ambientAt > SUN_TRACE_INTERVAL then
		g.ambientAt = now
		g.center = g.center or Vector((g.minX + g.maxX) * 0.5, (g.minY + g.maxY) * 0.5, g.surfaceZ + SUN_TRACE_HEIGHT)
		g.ambient = render.GetLightColor(g.center) * AMBIENT_REFLECTANCE
	end

	return g.ambient
end

local IDENTITY_MATRIX = Matrix()

local MATERIAL_VAR_NO_DRAW = 4
local sunMaterials = readSunMaterials()
local sunHidden

local function hideSun(hide)
	if hide == sunHidden then return end
	sunHidden = hide

	for _, m in ipairs(sunMaterials) do
		local flags = m:GetInt("$flags")
		m:SetInt("$flags", hide and bit.bor(flags, MATERIAL_VAR_NO_DRAW) or bit.band(flags, bit.bnot(MATERIAL_VAR_NO_DRAW)))
	end
end

hideSun(false)

local function isUnderwater(pos)
	return bit.band(util.PointContents(pos), CONTENTS_WATER) ~= 0
end

local SURFACE_SEARCH_MAX = 16384
local surfacePos = Vector()

local function waterSurfaceZ(pos)
	surfacePos:Set(pos)
	local lo, step = pos.z, 64
	local hi = lo + step
	surfacePos.z = hi
	while isUnderwater(surfacePos) do
		if hi - pos.z > SURFACE_SEARCH_MAX then return hi end
		lo, step = hi, step * 2
		hi = lo + step
		surfacePos.z = hi
	end

	for _ = 1, 12 do
		local mid = (lo + hi) * 0.5
		surfacePos.z = mid
		if isUnderwater(surfacePos) then lo = mid else hi = mid end
	end

	return (lo + hi) * 0.5
end

surfacewater.IsUnderwater = isUnderwater
surfacewater.SurfaceZ = waterSurfaceZ

local function skyColors()
	local tonemap = shaderpack.ToneMapScale()
	if procsky and procsky.GetSkyColors then
		local h, z = procsky.GetSkyColors()
		return h[1] * tonemap, h[2] * tonemap, h[3] * tonemap, z[1] * tonemap, z[2] * tonemap, z[3] * tonemap
	end

	local fr, fg, fb = render.GetFogColor()
	fr, fg, fb = toLinear(fr) * tonemap, toLinear(fg) * tonemap, toLinear(fb) * tonemap

	return fr, fg, fb, fr, fg, fb
end

local function bodySkyColors(g)
	local hr, hg, hb, zr, zg, zb = skyColors()
	if not g then return hr, hg, hb, zr, zg, zb end

	local open = g.openness
	if open >= 1 then return hr, hg, hb, zr, zg, zb end

	local tonemap = shaderpack.ToneMapScale()
	local amb = bodyAmbient(g)
	local ar, ag, ab = amb.x * tonemap, amb.y * tonemap, amb.z * tonemap

	return Lerp(open, ar, hr), Lerp(open, ag, hg), Lerp(open, ab, hb), Lerp(open, ar, zr), Lerp(open, ag, zg), Lerp(open, ab, zb)
end

local depthWanted = true
local rainConstants, fogConstants = Matrix(), Matrix()
local frameSun, frameLutWeight = Vector(0, 0, 1), 0

local skyFromBelowFog

local function setWaterFog(mat, g)
	local fromBelow = g.sky and skyFromBelowFog
	local fog = fromBelow or not g.sky and EyePos().z < g.surfaceZ and g.fogBelow or g.fogAbove
	local a, t, f = fog.absorb, fog.tint, fog.reflect
	fogConstants:SetUnpacked(a.x, a.y, a.z, 0, t[1], t[2], t[3], t[4], f.x, f.y, f.z, fromBelow and 1 or 0, 0, 0, 0, 0)
	mat:SetMatrix("$invviewprojmat", fogConstants)
end

local function drawBody(mat, g, msh, wall, wallInvW, wallInvH, frozenMode)
	rainConstants:SetField(1, 2, g.openness)
	rainConstants:SetField(2, 2, frozenMode or g.frozen and 1 or 0)
	rainConstants:SetField(2, 3, wallInvW)
	rainConstants:SetField(2, 4, wallInvH)
	mat:SetMatrix("$viewprojmat", rainConstants)
	mat:SetTexture("$texture2", g.normalmap)
	mat:SetTexture("$texture6", wall)
	local hr, hg, hb, zr, zg, zb = bodySkyColors(g)
	setConstant(mat, "$c2", hr, hg, hb, bodySunlit(g, frameSun))
	setConstant(mat, "$c0", nil, zr, zg, zb)
	mat:SetFloat("$c1_w", frameLutWeight * g.openness)
	setWaterFog(mat, g)
	render.SetMaterial(mat)
	msh:Draw()
end

local DAMAGED_MODE = 2

local function clipLerp(poly, axis, value, sign)
	local out = {}
	local n = #poly
	if n == 0 then return out end

	local prev = poly[n]
	local pin = sign * (prev[axis] - value) >= 0
	for i = 1, n do
		local cur = poly[i]
		local cin = sign * (cur[axis] - value) >= 0
		if cin ~= pin then
			local t = (value - prev[axis]) / (cur[axis] - prev[axis])
			local v = {}
			for k = 1, #cur do
				v[k] = prev[k] + (cur[k] - prev[k]) * t
			end
			out[#out + 1] = v
		end
		if cin then out[#out + 1] = cur end
		prev, pin = cur, cin
	end

	return out
end

local function clipHalf(poly, ax, ay, nx, ny)
	local out = {}
	local n = #poly
	if n == 0 then return out end

	local prev = poly[n]
	local pd = (prev[1] - ax) * nx + (prev[2] - ay) * ny
	for i = 1, n do
		local cur = poly[i]
		local cd = (cur[1] - ax) * nx + (cur[2] - ay) * ny
		if (cd >= 0) ~= (pd >= 0) then
			local t = pd / (pd - cd)
			local v = {}
			for k = 1, #cur do
				v[k] = prev[k] + (cur[k] - prev[k]) * t
			end
			out[#out + 1] = v
		end
		if cd >= 0 then out[#out + 1] = cur end
		prev, pd = cur, cd
	end

	return out
end

local function tilePolys(g, x0, y0, x1, y1)
	local verts, lights = g.verts, g.lights
	local polys = {}
	for i = 1, #verts, 3 do
		local a, b, c = verts[i], verts[i + 1], verts[i + 2]
		if math.max(a.x, b.x, c.x) > x0 and math.min(a.x, b.x, c.x) < x1 and math.max(a.y, b.y, c.y) > y0 and math.min(a.y, b.y, c.y) < y1 then
			local poly = {}
			for k = 0, 2 do
				local v, l = verts[i + k], lights[i + k]
				poly[k + 1] = { v.x, v.y, v.z, l[1], l[2], l[3] }
			end
			poly = clipLerp(clipLerp(clipLerp(clipLerp(poly, 1, x0, 1), 1, x1, -1), 2, y0, 1), 2, y1, -1)
			if #poly >= 3 then polys[#polys + 1] = poly end
		end
	end

	return polys
end

local MAX_POLY_TRIS, MAX_TILE_TRIS = 21000, 63000

local polyPosition = Vector()

local function fillPolys(msh, polys, first, last, tris, lift, uv)
	mesh.Begin(msh, MATERIAL_TRIANGLES, tris)
	for p = first, last do
		local poly = polys[p]
		for k = 2, #poly - 1 do
			for _, v in ipairs({ poly[1], poly[k], poly[k + 1] }) do
				polyPosition:SetUnpacked(v[1], v[2], v[3] + lift)
				mesh.Position(polyPosition)
				if uv then
					mesh.TexCoord(0, uv(v[1], v[2]))
				else
					mesh.TexCoord(0, 0, 0)
				end
				mesh.Color(0, math.floor(v[4] + 0.5), math.floor(v[5] + 0.5), math.floor(v[6] + 0.5))
				mesh.AdvanceVertex()
			end
		end
	end
	mesh.End()
end

local function writePolys(g, polys, lift, uv)
	local out = {}
	local first, total = 1, 0
	while first <= #polys do
		local tris, last = 0, first - 1
		while last < #polys do
			local add = math.max(#polys[last + 1] - 2, 0)
			if tris + add > MAX_POLY_TRIS or total + tris + add > MAX_TILE_TRIS then break end
			tris, last = tris + add, last + 1
		end
		if tris == 0 then break end

		local msh = Mesh(SURF_MAT)
		local ok, err = pcall(fillPolys, msh, polys, first, last, tris, lift, uv)
		if not ok then
			pcall(mesh.End)
			msh:Destroy()
			ErrorNoHalt("[borealis] ice tile mesh failed: " .. tostring(err) .. "\n")
			break
		end
		out[#out + 1] = msh
		total = total + tris
		first = last + 1
	end

	return out
end

local function destroyAll(list)
	for _, m in ipairs(list or {}) do
		m:Destroy()
	end
end

local function destroyDamage(d)
	destroyAll(d.mark)
	destroyAll(d.ice)
	destroyAll(d.holes)
	destroyAll(d.markUnder)
	destroyAll(d.iceUnder)
	d.mark, d.ice, d.holes, d.markUnder, d.iceUnder = nil, nil, nil, nil, nil
end

local function polyBounds(polys)
	local bounds = {}
	for i, poly in ipairs(polys) do
		local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
		for _, v in ipairs(poly) do
			x0, y0, x1, y1 = math.min(x0, v[1]), math.min(y0, v[2]), math.max(x1, v[1]), math.max(y1, v[2])
		end
		bounds[i] = { x0, y0, x1, y1 }
	end

	return bounds
end

local HOLE_LEVEL_TOLERANCE = 4

local function clipConvex(polys, bounds, p, z, out)
	local hx0, hy0, hx1, hy1 = math.huge, math.huge, -math.huge, -math.huge
	local area = 0
	for k = 1, #p - 1, 2 do
		local nk = k + 2 > #p and 1 or k + 2
		hx0, hy0, hx1, hy1 = math.min(hx0, p[k]), math.min(hy0, p[k + 1]), math.max(hx1, p[k]), math.max(hy1, p[k + 1])
		area = area + p[k] * p[nk + 1] - p[nk] * p[k + 1]
	end
	local turn = area >= 0 and 1 or -1

	for i, poly in ipairs(polys) do
		local b = bounds[i]
		if b[3] > hx0 and b[1] < hx1 and b[4] > hy0 and b[2] < hy1 and (not z or math.abs(poly[1][3] - z) < HOLE_LEVEL_TOLERANCE) then
			local piece = poly
			for k = 1, #p - 1, 2 do
				local nk = k + 2 > #p and 1 or k + 2
				local ex, ey = p[nk] - p[k], p[nk + 1] - p[k + 1]
				piece = clipHalf(piece, p[k], p[k + 1], -ey * turn, ex * turn)
				if #piece < 3 then break end
			end
			if #piece >= 3 then out[#out + 1] = piece end
		end
	end
end

local function levelSolids(geometry, z)
	for level, solids in pairs(geometry.solids) do
		if math.abs(level - z) < HOLE_LEVEL_TOLERANCE then return solids end
	end
end

local function buildIceMeshes(g, d, breaks, tx, ty, lift, slot)
	local pieces = d.polys
	if d.solids then
		pieces = {}
		for _, s in ipairs(d.solids) do
			clipConvex(d.polys, d.bounds, s, nil, pieces)
		end
	end

	return writePolys(g, pieces, lift, slot and function(x, y)
		return breaks.AtlasUV(slot, tx, ty, x, y)
	end)
end

local function buildHoleMeshes(g, d, geometry)
	local out = {}
	for _, h in ipairs(geometry.holes) do
		clipConvex(d.polys, d.bounds, h.pts, h.z, out)
	end

	return writePolys(g, out, 0)
end

local function damageMeshes(g, under)
	local ice = shaderpack.ice
	local breaks = ice and ice.breaks
	if not g.frozen or g.sky or not g.lights or not breaks or not breaks.VisualTiles then return end

	local tiles = breaks.VisualTiles()
	local cache = g.damageMeshes
	if not cache then
		if not next(tiles) then return end
		cache = {}
		g.damageMeshes = cache
	end

	for key, d in pairs(cache) do
		if not tiles[key] then
			destroyDamage(d)
			cache[key] = nil
		end
	end

	local out
	local tile = breaks.TILE
	local slots = breaks.AtlasSlots()
	local lift = iceLift(g)
	for key, vt in pairs(tiles) do
		local d = cache[key]
		if not d then
			d = {}
			local x0, y0 = vt.tx * tile, vt.ty * tile
			if x0 < g.maxX and x0 + tile > g.minX and y0 < g.maxY and y0 + tile > g.minY then
				d.polys = tilePolys(g, x0, y0, x0 + tile, y0 + tile)
				d.bounds = polyBounds(d.polys)
				if #d.polys > 0 then d.mark = writePolys(g, d.polys, lift) end
			end
			cache[key] = d
		end
		if d.mark then
			local geometry = breaks.TileGeometry(vt)
			local serial = geometry.holeSerial
			if d.serial ~= serial then
				destroyAll(d.holes)
				d.holes = buildHoleMeshes(g, d, geometry)
				d.solids = levelSolids(geometry, g.surfaceZ)
				d.serial, d.built, d.builtUnder = serial, false, false
			end

			local slot = slots[key]
			if under then
				if not d.markUnder then d.markUnder = writePolys(g, d.polys, underLift()) end
				if not d.builtUnder or d.slotUnder ~= slot then
					destroyAll(d.iceUnder)
					d.slotUnder = slot
					d.iceUnder = buildIceMeshes(g, d, breaks, vt.tx, vt.ty, underLift(), slot)
					d.builtUnder = true
				end
			elseif not d.built or d.slot ~= slot then
				destroyAll(d.ice)
				d.slot = slot
				d.ice = buildIceMeshes(g, d, breaks, vt.tx, vt.ty, lift, slot)
				d.built = true
			end

			out = out or {}
			out[#out + 1] = d
		end
	end

	return out
end

local MARK_BIT, UNDERSIDE_BIT = 1, 2

local function stencilWrite(writeMask, ref)
	render.SetStencilEnable(true)
	render.SetStencilWriteMask(writeMask)
	render.SetStencilTestMask(0)
	render.SetStencilReferenceValue(ref)
	render.SetStencilFailOperation(STENCIL_KEEP)
	render.SetStencilZFailOperation(STENCIL_KEEP)
	render.SetStencilPassOperation(STENCIL_REPLACE)
	render.SetStencilCompareFunction(STENCIL_ALWAYS)
end

local function markUnderside(on)
	if on then
		stencilWrite(UNDERSIDE_BIT, UNDERSIDE_BIT)
	else
		render.SetStencilEnable(false)
	end
end

local function drawMarks(damaged, markField, writeDepth)
	render.OverrideDepthEnable(false, false)
	render.OverrideDepthEnable(true, false)
	render.OverrideColorWriteEnable(true, false)
	render.OverrideAlphaWriteEnable(true, false)
	render.SetMaterial(DEPTH_MAT or SURF_MAT)
	for _, d in ipairs(damaged) do
		for _, m in ipairs(d[markField]) do
			m:Draw()
		end
	end
	render.OverrideAlphaWriteEnable(false, false)
	render.OverrideColorWriteEnable(false, false)
	render.OverrideDepthEnable(false, false)
	render.OverrideDepthEnable(true, writeDepth)
end

local function drawDamagedBody(g, damaged, wall, invW, invH, waveTex, writeDepth, under, markSolid)
	local atlas = shaderpack.ice.breaks.AtlasTexture()
	local markField, iceField, slotField = under and "markUnder" or "mark", under and "iceUnder" or "ice", under and "slotUnder" or "slot"

	if not markSolid then render.ClearStencil() end
	stencilWrite(MARK_BIT, MARK_BIT)
	drawMarks(damaged, markField, writeDepth)

	render.SetStencilTestMask(MARK_BIT)
	render.SetStencilCompareFunction(STENCIL_NOTEQUAL)
	if markSolid then
		render.SetStencilWriteMask(UNDERSIDE_BIT)
		render.SetStencilReferenceValue(MARK_BIT + UNDERSIDE_BIT)
	else
		render.SetStencilPassOperation(STENCIL_KEEP)
	end
	drawBody(SURF_MAT, g, under and underMesh(g) or g.mesh, wall, invW, invH)
	render.SetStencilEnable(false)

	if markSolid then markUnderside(true) end
	for _, d in ipairs(damaged) do
		if not (atlas and d[slotField]) then
			for _, m in ipairs(d[iceField]) do
				drawBody(SURF_MAT, g, m, wall, invW, invH)
			end
		end
	end

	if atlas then
		SURF_MAT:SetTexture("$texture7", atlas)
		for _, d in ipairs(damaged) do
			if d[slotField] then
				for _, m in ipairs(d[iceField]) do
					drawBody(SURF_MAT, g, m, wall, invW, invH, DAMAGED_MODE)
				end
			end
		end
		SURF_MAT:SetTexture("$texture7", waveTex)
	end

	if markSolid then
		stencilWrite(MARK_BIT, 0)
		drawMarks(damaged, markField, writeDepth)
		markUnderside(false)
	end

	for _, d in ipairs(damaged) do
		for _, m in ipairs(d.holes) do
			drawBody(SURF_MAT, g, m, wall, invW, invH, 0)
		end
	end
end

local function wallDrawable(w, pvs, skyVisible)
	return not w.parent.hidden and bodyDrawable(w, pvs, skyVisible)
end

local FAR_OVERLAP = 0.98
local farView = { type = "3D" }

local function farthestCorner(box, eye)
	local dx = math.max(math.abs(box[1] - eye.x), math.abs(box[4] - eye.x))
	local dy = math.max(math.abs(box[2] - eye.y), math.abs(box[5] - eye.y))
	local dz = math.max(math.abs(box[3] - eye.z), math.abs(box[6] - eye.z))

	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local SKY_DEPTH = 4000
local DEPTH_COPY_FLAGS, DEPTH_COPY_FORMAT = 1 + 4 + 8, 27
local flatBox = {}

local function bodyReach(g, eye)
	if g.worldBox then return farthestCorner(g.worldBox, eye) end
	if g.model ~= 0 then return math.huge end

	flatBox[1], flatBox[2], flatBox[3], flatBox[4], flatBox[5], flatBox[6] = g.minX, g.minY, g.surfaceZ, g.maxX, g.maxY, g.surfaceZ

	return farthestCorner(flatBox, eye)
end

local depthPvs, depthSkyVisible = nil, false

local function drawSurfaceDepth()
	for _, g in pairs(meshes) do
		if bodyDrawable(g, depthPvs, depthSkyVisible) then g.mesh:Draw() end
	end
	for _, w in pairs(walls) do
		if wallDrawable(w, depthPvs, depthSkyVisible) then w.mesh:Draw() end
	end
end

local function drawFarDepth()
	for _, g in pairs(meshes) do
		if g.worldBox and bodyDrawable(g, depthPvs, true) then g.mesh:Draw() end
	end
	for _, w in pairs(walls) do
		if w.worldBox and wallDrawable(w, depthPvs, true) then w.mesh:Draw() end
	end
end

local function surfaceReachesSky(eye)
	for _, g in pairs(meshes) do
		if bodyDrawable(g, depthPvs, depthSkyVisible) and bodyReach(g, eye) > SKY_DEPTH then return true end
	end
	for _, w in pairs(walls) do
		if wallDrawable(w, depthPvs, depthSkyVisible) and bodyReach(w.parent, eye) > SKY_DEPTH then return true end
	end

	return false
end

local function writeDepthOverSky(draw)
	local depth = depthslices.Depth()
	if not depth then return end

	local w, h = depth:Width(), depth:Height()
	local copy = shaderpack.SizedRT("borealis_water_depthcopy", w, h, RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_NONE, DEPTH_COPY_FLAGS, DEPTH_COPY_FORMAT)
	if not copy then return end

	render.PushRenderTarget(depth)
	render.CopyRenderTargetToTexture(copy)
	render.OverrideBlend(true, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD)
	DEPTH_MAT:SetTexture("$basetexture", copy)
	setConstant(DEPTH_MAT, "$c0", 1 / w, 1 / h, 1)
	render.SetMaterial(DEPTH_MAT)
	draw()
	setConstant(DEPTH_MAT, "$c0", 0, 0, 0)
	render.OverrideBlend(false)
	render.PopRenderTarget()
end

local function drawFarSky(eyePos, pvs, writeDepth)
	local skyDepth = shaderpack.skybox3d.DepthTexture()
	if not skyDepth then return end

	local vs = render.GetViewSetup(true)
	local far = 0
	for _, g in pairs(meshes) do
		if g.worldBox and bodyDrawable(g, pvs, true) then far = math.max(far, farthestCorner(g.worldBox, eyePos)) end
	end
	for _, w in pairs(walls) do
		if w.worldBox and wallDrawable(w, pvs, true) then far = math.max(far, farthestCorner(w.worldBox, eyePos)) end
	end
	if far <= vs.zfar then return end

	farView.origin, farView.angles, farView.fov, farView.aspect = vs.origin, vs.angles, vs.fov, vs.aspect
	farView.x, farView.y, farView.w, farView.h = vs.x, vs.y, vs.width, vs.height
	farView.znear, farView.zfar = vs.zfar * FAR_OVERLAP, far

	local w, h = shaderpack.ViewSize()
	cam.Start(farView)
	cam.PushModelMatrix(IDENTITY_MATRIX, false)
	render.DepthRange(1, 1)
	render.OverrideDepthEnable(true, false)
	for _, g in pairs(meshes) do
		if g.worldBox and bodyDrawable(g, pvs, true) then drawBody(SURF_MAT, g, g.mesh, skyDepth, 1 / w, 1 / h) end
	end
	for _, wb in pairs(walls) do
		if wb.worldBox and wallDrawable(wb, pvs, true) then drawBody(WALL_MAT, wb.parent, wb.mesh, skyDepth, 1 / w, 1 / h) end
	end
	render.OverrideDepthEnable(false, false)

	if writeDepth and DEPTH_MAT and depthslices.BeginDepthWrite() then
		depthPvs = pvs
		render.DepthRange(1, 1)
		render.SetMaterial(DEPTH_MAT)
		drawFarDepth()
		depthslices.EndDepthWrite()
		writeDepthOverSky(drawFarDepth)
	end
	render.DepthRange(0, 1)
	cam.PopModelMatrix()
	cam.End3D()
end

local function drawIceWalls(writeDepth)
	local breaks = shaderpack.ice and shaderpack.ice.breaks
	if not breaks or not breaks.DrawWalls then return end

	breaks.DrawWalls()
	if writeDepth and DEPTH_MAT and depthslices.BeginDepthWrite() then
		cam.PushModelMatrix(IDENTITY_MATRIX, false)
		breaks.DrawWallDepth(DEPTH_MAT)
		cam.PopModelMatrix()
		depthslices.EndDepthWrite()
	end
end

local function drawSurface(eyePos, eyeUnderwater, writeDepth, belowFog)
	skyFromBelowFog = belowFog
	local pvs = visibleClusters(eyePos)
	local skybox3d = shaderpack.skybox3d
	local skyVisible = skybox3d ~= nil and skybox3d.Visible(eyePos)
	local skyWalls = skyVisible and not eyeUnderwater
	local anyDrawable = false
	for _, g in pairs(meshes) do
		if bodyDrawable(g, pvs, skyVisible) then
			anyDrawable = true
			break
		end
	end
	if not anyDrawable then
		for _, w in pairs(walls) do
			if wallDrawable(w, pvs, skyWalls) then
				anyDrawable = true
				break
			end
		end
	end
	if not anyDrawable then return false end

	if not eyeUnderwater then
		drawIceWalls(true)
		depthslices.Capture()
	end
	local sun = sunDir()
	local lut = procsky and procsky.GetLut and procsky.GetLut()
	local lutWeight = lut and 1 - shaderpack.Overcast() or 0
	for _, mat in ipairs(surfaceMats) do
		mat:SetTexture("$basetexture", depthslices.Frame())
		mat:SetTexture("$texture1", depthslices.Depth())
		mat:SetFloat("$c0_x", CurTime() % 3600)
		setConstant(mat, "$c1", eyePos.x, eyePos.y, eyePos.z)
		if lut then mat:SetTexture("$texture4", lut) end
		setConstant(mat, "$c3", sun.x, sun.y, sun.z, lut and procsky.GetSkyScale() * shaderpack.ToneMapScale() or 0)
	end

	local coverRT = cover.Texture()
	local rain = coverRT and tod and tod.rain and tod.rain.amount or 0
	if coverRT then SURF_MAT:SetTexture("$texture5", coverRT) end
	local fog = shaderpack.fog
	local fogDensity, fogFalloff, fogBase = 0, 1, 0
	if fog and fog.Layer then fogDensity, fogFalloff, fogBase = fog.Layer() end

	local bakedSun = bspdata.BakedSun()
	local foliage = shaderpack.foliage
	local lightScale = foliage and foliage.WorldLightScale() or 1
	local amb = render.GetAmbientLightColor()
	local fill = packColor(amb.x * ICE_AMBIENT_FILL, amb.y * ICE_AMBIENT_FILL, amb.z * ICE_AMBIENT_FILL)
	local tonemap = shaderpack.ToneMapScale()
	local wallTex = shaderpack.skywall.Texture()
	local invW, invH = shaderpack.skywall.InvSize()
	local waveRT, waveX, waveY = shaderpack.wakes.Texture()
	SURF_MAT:SetTexture("$texture7", waveRT or "vgui/black")
	waveX, waveY = waveX or -1e7, waveY or -1e7

	rainConstants:SetUnpacked(rain, 0, fogDensity, fogFalloff, fogBase, 0, 0, 0, bakedSun.x, bakedSun.y, bakedSun.z, lightScale, fill, tonemap, waveX, waveY)
	frameSun, frameLutWeight = sun, lutWeight

	render.OverrideDepthEnable(true, writeDepth)
	cam.PushModelMatrix(IDENTITY_MATRIX, false)
	if eyeUnderwater then render.ClearStencil() end
	for _, g in pairs(meshes) do
		if bodyDrawable(g, pvs, skyVisible) then
			local skyBelow = g.sky and eyeUnderwater
			local wall = g.sky and not skyBelow and "vgui/black" or wallTex
			local damaged = damageMeshes(g, eyeUnderwater)
			local solidBelow = eyeUnderwater and g.frozen and not g.sky
			if skyBelow then render.DepthRange(0, 0) end
			if damaged then
				drawDamagedBody(g, damaged, wall, invW, invH, waveRT or "vgui/black", writeDepth, eyeUnderwater, solidBelow)
			else
				if solidBelow then markUnderside(true) end
				drawBody(SURF_MAT, g, eyeUnderwater and underMesh(g) or g.mesh, wall, invW, invH)
				if solidBelow then markUnderside(false) end
			end
			if skyBelow then render.DepthRange(0, 1) end
		end
	end
	for _, w in pairs(walls) do
		if wallDrawable(w, pvs, skyWalls) then drawBody(WALL_MAT, w.parent, w.mesh, w.sky and "vgui/black" or wallTex, invW, invH) end
	end
	render.OverrideDepthEnable(false, false)

	if writeDepth and DEPTH_MAT and depthslices.BeginDepthWrite() then
		depthPvs, depthSkyVisible = pvs, skyVisible
		render.SetMaterial(DEPTH_MAT)
		drawSurfaceDepth()
		depthslices.EndDepthWrite()
		if surfaceReachesSky(eyePos) then writeDepthOverSky(drawSurfaceDepth) end
	end
	cam.PopModelMatrix()

	if skyWalls then drawFarSky(eyePos, pvs, writeDepth) end

	return true
end

local QUAD_NEAR = 12
local QUAD_OVERSIZE = 4
local QUAD_COLOR = Color(255, 255, 255, 255)

local function drawScreenQuad(mat, eyePos, distance)
	local fwd = EyeAngles():Forward()
	local halfW, halfH, vs = shaderpack.ViewTan()
	distance = distance or math.max(QUAD_NEAR, vs.znear * 1.5)
	local size = distance * QUAD_OVERSIZE
	render.SetMaterial(mat)
	cam.PushModelMatrix(IDENTITY_MATRIX, false)
	render.DrawQuadEasy(eyePos + fwd * distance, -fwd, halfW * size, halfH * size, QUAD_COLOR, 0)
	cam.PopModelMatrix()
end

local SKY_FILL_FAR = 0.98
local SUN_FAR = 0.97

local usableRT = shaderpack.UsableRT

local function targetsReady()
	return usableRT(render.GetScreenEffectTexture()) and usableRT(depthslices.Depth())
end

local skyTargets = {}
local function renderSkyTarget()
	local w, h = shaderpack.ViewSize()
	local key = w * 65536 + h
	local skyTarget = skyTargets[key]
	if not skyTarget then
		skyTarget = GetRenderTarget("borealis_water_sky_" .. w .. "x" .. h, w, h)
		if not usableRT(skyTarget, w, h) then return end
		skyTargets[key] = skyTarget
	end

	render.PushRenderTarget(skyTarget)
	render.Clear(0, 0, 0, 255, false, false)
	render.OverrideDepthEnable(true, false)
	local hooks = skyboxer.hooks or {}
	for n = 1, #hooks do
		ProtectedCall(hooks[n][1])
	end
	render.OverrideDepthEnable(false, false)
	render.PopRenderTarget()

	return skyTarget
end

local function fillSky(eyePos)
	local sky = renderSkyTarget()
	if not sky then return end

	SKY_MAT:SetTexture("$basetexture", sky)
	local far = (render.GetViewSetup(true).zfar or 30000) * SKY_FILL_FAR
	render.OverrideDepthEnable(true, true)
	drawScreenQuad(SKY_MAT, eyePos, far)
	render.OverrideDepthEnable(false, false)
end

local function bodyAt(pos, surfaceZ)
	local best, bestGap = nil, math.huge
	for _, g in pairs(meshes) do
		if g.mesh and not g.hidden and not g.sky and pos.x >= g.minX and pos.x <= g.maxX and pos.y >= g.minY and pos.y <= g.maxY then
			local gap = math.abs(g.surfaceZ - surfaceZ)
			if gap < bestGap then best, bestGap = g, gap end
		end
	end

	return best
end

function surfacewater.CausticSource(pos, surfaceZ)
	local body = bodyAt(pos, surfaceZ)
	if not body or body.nonWater then return nil end

	local sun = sunDir()

	return body.normalmap, sun, bodySunlit(body, sun)
end

local function inNonWaterLiquid(pos)
	local body = bodyAt(pos, waterSurfaceZ(pos))

	return body ~= nil and body.nonWater
end

local function drawOpaque(bDepth, bSkybox, bSkybox3D)
	if not SURF_MAT then return end
	if bDepth or bSkybox3D then return end
	if not shaderpack.ViewAllowed() then return end
	if not targetsReady() then return end

	updateEntityBodies()

	local eyePos = EyePos()
	local eyeUnderwater = isUnderwater(eyePos)
	if eyeUnderwater and inNonWaterLiquid(eyePos) then
		hideSun(false)
		depthWanted = false
		return
	end

	hideSun(eyeUnderwater)
	if eyeUnderwater then
		fillSky(eyePos)
		depthWanted = true
	end
end

local SURFACE_ORDER = 1

local function drawSurfaceAbove()
	if not SURF_MAT then return end
	if not targetsReady() then return end

	local eyePos = EyePos()
	if isUnderwater(eyePos) then return end

	depthWanted = drawSurface(eyePos, false, true)
end

local WATERLINE_BAND = 16
local waterlinePos = Vector()

local function drawTranslucent(bDepth, bSkybox, bSkybox3D)
	if not UNDER_MAT then return end
	if bDepth or bSkybox3D or bSkybox then return end
	if not shaderpack.ViewAllowed() then return end
	if not targetsReady() then return end

	local eyePos = EyePos()
	local eyeUnderwater = isUnderwater(eyePos)
	local waterPos = eyePos
	if not eyeUnderwater then
		waterlinePos:Set(eyePos)
		waterlinePos.z = waterlinePos.z - WATERLINE_BAND
		if not isUnderwater(waterlinePos) then return end
		waterPos = waterlinePos
	end

	local surfaceZ = waterSurfaceZ(waterPos)
	local body = bodyAt(waterPos, surfaceZ)
	if body and body.nonWater then return end

	depthWanted = true
	depthslices.SkipRefog()

	if eyeUnderwater then
		for _, drawAbove in pairs(surfacewater.above) do
			ProtectedCall(drawAbove)
		end

		local drawn = drawSurface(eyePos, true, false, body and body.fogBelow or DEFAULT_FOG)
		render.SetStencilEnable(drawn)
		render.SetStencilWriteMask(0)
		render.SetStencilTestMask(UNDERSIDE_BIT)
		render.SetStencilReferenceValue(0)
		render.SetStencilFailOperation(STENCIL_KEEP)
		render.SetStencilZFailOperation(STENCIL_KEEP)
		render.SetStencilPassOperation(STENCIL_KEEP)
		render.SetStencilCompareFunction(STENCIL_EQUAL)
		drawIceWalls(false)
		render.SetStencilEnable(false)
	end

	depthslices.Invalidate()
	depthslices.Capture()
	UNDER_MAT:SetTexture("$basetexture", depthslices.Frame())
	UNDER_MAT:SetTexture("$texture1", depthslices.Depth())
	UNDER_MAT:SetTexture("$texture4", shaderpack.skywall.Texture())

	local fwd = EyeAngles():Forward()
	UNDER_MAT:SetTexture("$texture2", body and body.normalmap or "dev/water_normal")
	setConstant(UNDER_MAT, "$c0", eyePos.x, eyePos.y, eyePos.z, surfaceZ)
	setConstant(UNDER_MAT, "$c1", fwd.x, fwd.y, fwd.z, CurTime() % 3600)

	local _, _, _, zr, zg, zb = bodySkyColors(body)
	setConstant(UNDER_MAT, "$c2", zr, zg, zb)
	local fog = body and body.fogBelow or DEFAULT_FOG
	local a, t = fog.absorb, fog.tint
	fogConstants:SetUnpacked(a.x, a.y, a.z, 0, t[1], t[2], t[3], t[4], 0, 0, 0, 0, 0, 0, 0, 0)
	UNDER_MAT:SetMatrix("$viewprojmat", fogConstants)

	local sun = sunDir()
	eyeSurfacePoint:SetUnpacked(eyePos.x, eyePos.y, surfaceZ + SUN_TRACE_HEIGHT)
	local sunlit = sunReaches(eyeSurfacePoint, sun)
	setConstant(UNDER_MAT, "$c3", sun.x, sun.y, sun.z, sunlit)

	drawScreenQuad(UNDER_MAT, eyePos)

	if not eyeUnderwater then return end

	SUN_MAT:SetTexture("$basetexture", body and body.normalmap or "dev/water_normal")
	setConstant(SUN_MAT, "$c0", eyePos.x, eyePos.y, eyePos.z, surfaceZ)
	setConstant(SUN_MAT, "$c1", sun.x, sun.y, sun.z, CurTime() % 3600)
	setConstant(SUN_MAT, "$c2", a.x, a.y, a.z, sunlit)
	render.OverrideDepthEnable(true, true)
	drawScreenQuad(SUN_MAT, eyePos, (render.GetViewSetup(true).zfar or 30000) * SUN_FAR)
	render.OverrideDepthEnable(false, false)
end

local startRainSound, stopRainSound
do
	local COLUMN = cover.COLUMN
	local COVERED = cover.Z_MIN + cover.Z_RANGE
	local BELOW_SURFACE = 2
	local NEAR_WATER, NEAR_WATER_Z = 900, 600
	local UPDATE_INTERVAL = 0.25
	local SCAN_PER_FRAME = 512
	local PRUNE_RANGE = 1200

	local RAIN_SOUNDS = { "ambient/weather/rumble_rain_nowind.wav", "ambient/weather/crucial_rumble_rain_nowind.wav" }
	local RAIN_PITCHES = { 100, 93 }
	local RAIN_LEVEL, RAIN_GAIN, RAIN_FADE = 80, 2.5, 0.5
	local RAIN_REACH, RAIN_RANGE, RAIN_FULL = 400, 900, 60
	local RAIN_LIFT = 8
	local SOUND_MODEL = "models/props_junk/popcan01a.mdl"

	local columnKey, columnFromKey = cover.ColumnKey, cover.ColumnFromKey
	local samplePos = Vector()

	local water = {}
	local scanList, scanAt
	local near = false
	local nextUpdate = 0
	local rainEnt, rainPatches = nil, {}
	local function soundVolume()
		local precipitations = shaderpack.precipitations

		return precipitations and precipitations.RainVolume() or 0
	end

	local function nearWater(eye)
		for _, g in pairs(meshes) do
			if g.mesh and not g.sky and not g.nonWater and not g.frozen
				and eye.x > g.minX - NEAR_WATER and eye.x < g.maxX + NEAR_WATER
				and eye.y > g.minY - NEAR_WATER and eye.y < g.maxY + NEAR_WATER
				and math.abs(eye.z - g.surfaceZ) < NEAR_WATER_Z then
				return true
			end
		end

		return false
	end

	local function checkColumn(cx, cy)
		local key = columnKey(cx, cy)
		local x, y = (cx + 0.5) * COLUMN, (cy + 0.5) * COLUMN
		local z = cover.HeightAt(x, y)
		water[key] = nil
		if not z or z >= COVERED then return end

		samplePos:SetUnpacked(x, y, z - BELOW_SURFACE)
		local contents = util.PointContents(samplePos)
		if bit.band(contents, CONTENTS_WATER) ~= 0 and bit.band(contents, CONTENTS_SLIME) == 0 then
			water[key] = z
		end
	end

	local function onColumn(cx, cy, coverChanged)
		if coverChanged and near then checkColumn(cx, cy) end
	end

	local function reset()
		water = {}
		scanList, scanAt = nil, nil
	end

	local function scanStep()
		if not scanList then
			local winX, winY = cover.Window()
			if not winX then return end

			scanList, scanAt = {}, 1
			for cx = winX, winX + cover.COLUMNS - 1 do
				for cy = winY, winY + cover.COLUMNS - 1 do
					scanList[#scanList + 1] = columnKey(cx, cy)
				end
			end
		end

		local last = math.min(scanAt + SCAN_PER_FRAME - 1, #scanList)
		for i = scanAt, last do
			checkColumn(columnFromKey(scanList[i]))
		end

		if last >= #scanList then
			scanList, scanAt = false, nil
		else
			scanAt = last + 1
		end
	end

	local function stopRain()
		for _, p in pairs(rainPatches) do
			p:Stop()
		end

		rainPatches = {}
	end

	local function setRain(volume, x, y, z)
		if volume <= 0.001 then return stopRain() end

		if not IsValid(rainEnt) then
			rainEnt = ClientsideModel(SOUND_MODEL)
			rainEnt:SetNoDraw(true)
			rainPatches = {}
		end

		samplePos:SetUnpacked(x, y, z + RAIN_LIFT)
		rainEnt:SetPos(samplePos)
		for i, path in ipairs(RAIN_SOUNDS) do
			local p = rainPatches[i]
			if not p then
				p = CreateSound(rainEnt, path)
				p:SetSoundLevel(RAIN_LEVEL)
				rainPatches[i] = p
			end

			if p:IsPlaying() then
				p:ChangeVolume(volume, RAIN_FADE)
			else
				p:PlayEx(volume, RAIN_PITCHES[i])
			end
		end
	end

	local function updateRainSound(eye)
		local rain = tod and tod.rain and tod.rain.amount or 0
		local rain2, prune2, reach2 = RAIN_RANGE * RAIN_RANGE, PRUNE_RANGE * PRUNE_RANGE, RAIN_REACH * RAIN_REACH
		local sum, nearest, nx, ny, nz = 0, rain2, 0, 0, 0
		for key, z in pairs(water) do
			local cx, cy = columnFromKey(key)
			local x, y = (cx + 0.5) * COLUMN, (cy + 0.5) * COLUMN
			local dx, dy, dz = x - eye.x, y - eye.y, z - eye.z
			local d2 = dx * dx + dy * dy + dz * dz
			if d2 > prune2 then
				water[key] = nil
			elseif rain > 0 and d2 < rain2 then
				sum = sum + 1 / (1 + d2 / reach2)
				if d2 < nearest then nearest, nx, ny, nz = d2, x, y, z end
			end
		end

		if sum > 0 then
			setRain(math.min(rain * soundVolume() * math.min(sum / RAIN_FULL, 1) * RAIN_GAIN, 1), nx, ny, nz)
		else
			stopRain()
		end
	end

	local function think()
		local now = RealTime()
		local eye = EyePos()
		local due = now >= nextUpdate
		if due then
			nextUpdate = now + UPDATE_INTERVAL

			local wasNear = near
			near = nearWater(eye) and not isUnderwater(eye)
			if not near then
				if wasNear then
					stopRain()
					reset()
				end
				return
			end
		end

		if not near or not cover.Update(eye) then return end

		if scanList ~= false then return scanStep() end
		if due then updateRainSound(eye) end
	end

	function stopRainSound()
		cover.Unlisten("borealis_water_rain")
		hook.Remove("Think", "borealis_water_rain")
		stopRain()
		if IsValid(rainEnt) then rainEnt:Remove() end
		rainEnt, near = nil, false
		reset()
	end

	function startRainSound()
		stopRainSound()
		cover.Listen("borealis_water_rain", onColumn, reset)
		hook.Add("Think", "borealis_water_rain", think)
	end
end

local function stop()
	surfacewater.active = nil
	stopRainSound()
	hook.Remove("PostDrawOpaqueRenderables", "borealis_water")
	hook.Remove("PostDrawTranslucentRenderables", "borealis_water_underwater")
	depthslices.RemoveEffect("borealis_water")
	shaderpack.wakes.Stop()
	hideSun(false)
	removeMeshes()
	shaderpack.skywall.SetExtra("water", nil)
	restoreWaterMaterials()
end

local function start()
	stop()
	initialize()
	hook.Add("PostDrawOpaqueRenderables", "borealis_water", drawOpaque)
	hook.Add("PostDrawTranslucentRenderables", "borealis_water_underwater", drawTranslucent)
	depthWanted = true
	depthslices.AddEffect("borealis_water", SURFACE_ORDER, drawSurfaceAbove, false, function() return depthWanted end)
	startRainSound()
	shaderpack.wakes.Start()
	surfacewater.active = true
end

local applyWater = shaderpack.Toggle("borealis_water", WATER_ENABLED, SHADERS, start, stop, { NOISE })
shaderpack.AfterWorld("borealis_water", applyWater)
cvars.AddChangeCallback("sv_borealis_ice", applyWater, "borealis_water")
