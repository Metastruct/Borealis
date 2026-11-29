shaderpack = shaderpack or {}
borealis = shaderpack -- just an alias

require("shader_to_gma")

local function le16(v)
	return string.char(v % 256, math.floor(v / 256) % 256)
end

local function le32(v)
	return le16(v % 65536) .. le16(math.floor(v / 65536))
end

function shaderpack.Season()
	if tod and tod.loaded_season then return tod.loaded_season end
	if tod and tod.GetSeason then return tod.GetSeason() end

	local month = tonumber(os.date("%m")) or 0
	if month >= 12 or month <= 2 then return "winter" end
	if month == 10 or month == 11 then return "autumn" end

	return "summer"
end

function shaderpack.VTFHeader(w, h, format, flags)
	local header = "VTF\0" .. le32(7) .. le32(2) .. le32(80) .. le16(w) .. le16(h) .. le32(flags) .. le16(1) .. le16(0) .. le32(0)
		.. "\0\0\0\63\0\0\0\63\0\0\0\63" .. le32(0) .. "\0\0\128\63" .. le32(format) .. string.char(1) .. "\255\255\255\255" .. string.char(0, 0) .. le16(1)

	return header .. string.rep("\0", 80 - #header)
end

if SERVER then
	function shaderpack.AddResources(shaders, textures)
		for _, name in ipairs(shaders) do
			resource.AddShader(name)
		end

		for _, tex in ipairs(textures or {}) do
			resource.AddFile("materials/" .. tex .. ".vtf")
		end
	end

	shaderpack.readyCallbacks = shaderpack.readyCallbacks or {}

	function shaderpack.OnPlayerReady(id, fn)
		shaderpack.readyCallbacks[id] = fn
	end

	local justSpawned = {}
	hook.Add("PlayerInitialSpawn", "shaderpack_ready", function(ply)
		justSpawned[ply] = true
	end)

	hook.Add("PlayerDisconnected", "shaderpack_ready", function(ply)
		justSpawned[ply] = nil
	end)

	hook.Add("SetupMove", "shaderpack_ready", function(ply, _, ucmd)
		if justSpawned[ply] and not ucmd:IsForced() then
			justSpawned[ply] = nil
			for _, fn in pairs(shaderpack.readyCallbacks) do
				fn(ply)
			end
		end
	end)

	return
end

local DX_LEVEL = render.GetDXLevel()

function shaderpack.Supported()
	return DX_LEVEL >= 90 and DX_LEVEL < 100
end

local mountedShaders = {}
local presentTextures, missingTextures = {}, {}

function shaderpack.Available(shaders, textures)
	if not shaderpack.Supported() then return false end

	for _, name in ipairs(shaders) do
		if not mountedShaders[name] then
			if not ShaderExists(name) then return false end
			mountedShaders[name] = true
		end
	end

	for _, tex in ipairs(textures or {}) do
		if not presentTextures[tex] then
			if not file.Exists("materials/" .. tex .. ".vtf", "GAME") then
				if not missingTextures[tex] then
					missingTextures[tex] = true
					MsgN("shaderpack: materials/" .. tex .. ".vtf is missing, check cl_downloadfilter")
				end

				return false
			end
			presentTextures[tex] = true
		end
	end

	return true
end

function shaderpack.WhenMounted(id, shaders, start, textures)
	hook.Remove("ShaderMounted", id)
	if not shaderpack.Supported() then return false end

	if shaderpack.Available(shaders, textures) then
		start()
		return true
	end

	if not SHADER_MOUNTED then
		hook.Add("ShaderMounted", id, function()
			hook.Remove("ShaderMounted", id)
			if shaderpack.Available(shaders, textures) then
				start()
			end
		end)
	end

	return false
end

local MASTER = CreateClientConVar("borealis_enabled", "1", true, false, "draw the shaderpack effects, overrides every borealis_* convar when off")

shaderpack.toggles = shaderpack.toggles or { order = {}, apply = {} }
shaderpack.toggles.tod = shaderpack.toggles.tod or {}

function shaderpack.TodEnabled()
	return not (tod and tod.Enabled) or tod.Enabled()
end

function shaderpack.Enabled()
	return shaderpack.Supported() and MASTER:GetBool()
end

local RENAMED_CONVARS = { {
	cl_shaderpack = "borealis_enabled",
	cl_draw_procsky = "borealis_procsky",
	cl_draw_clouds = "borealis_clouds",
	cl_draw_vclouds = "borealis_vclouds",
	cl_draw_sunshafts = "borealis_sunshafts",
	cl_draw_auroras = "borealis_auroras",
	cl_draw_fog = "borealis_fog",
	cl_draw_precipitations = "borealis_precipitations",
	cl_draw_wetness = "borealis_wetness",
	cl_draw_snowcover = "borealis_snow",
	cl_draw_water = "borealis_water",
	cl_draw_lava = "borealis_lava",
	cl_draw_grass = "borealis_grass",
	cl_draw_grass_distance = "borealis_grass_distance",
	cl_draw_seagrass = "borealis_seagrass",
	cl_draw_kelp = "borealis_kelp",
	cl_draw_leaves = "borealis_leaves",
	cl_draw_grade = "borealis_grade",
	cl_draw_sharpen = "borealis_sharpen",
	cl_sharpen = "borealis_sharpen_strength",
	cl_draw_ssao = "borealis_ssao",
	cl_ssao_radius = "borealis_ssao_radius",
	cl_ssao_intensity = "borealis_ssao_intensity",
	cl_ssao_strength = "borealis_ssao_strength",
	cl_ssao_ambient = "borealis_ssao_ambient",
	cl_ssao_halfres = "borealis_ssao_halfres",
}, {
	cl_rain_volume = "borealis_rain_volume",
	cl_rain_mute_losefocus = "borealis_rain_mute_losefocus",
} }

function shaderpack.MigrateConVars()
	local done = cookie.GetNumber("borealis_convars_renamed", 0)
	if done >= #RENAMED_CONVARS then return end
	cookie.Set("borealis_convars_renamed", #RENAMED_CONVARS)

	for version = done + 1, #RENAMED_CONVARS do
		for old, new in pairs(RENAMED_CONVARS[version]) do
			local value = CreateClientConVar(old, "", true, false):GetString()
			local convar = GetConVar(new)
			if value ~= "" and convar then
				convar:SetString(value)
			end
		end
	end
end

function shaderpack.PostProcess(name, entry)
	local convar = entry.convar and GetConVar(entry.convar)
	if convar then
		entry.func = function(panel)
			local icon = spawnmenu.CreateContentIcon("postprocess", panel, { name = name, icon = entry.icon })
			icon.checkbox.Think = function(box)
				local on = shaderpack.Enabled()
				box:SetEnabled(on)
				box:SetChecked(on and convar:GetBool())
			end

			return icon
		end
	end

	list.Set("PostProcess", name, entry)
end

function shaderpack.Toggle(id, convar, shaders, start, stop, textures, needsTod)
	local toggles = shaderpack.toggles
	toggles.tod[id] = needsTod or nil

	local function apply()
		if not toggles.apply[id] then
			toggles.order[#toggles.order + 1] = id
		end
		toggles.apply[id] = apply

		if not MASTER:GetBool() or (convar and not convar:GetBool()) or (needsTod and not shaderpack.TodEnabled()) then
			hook.Remove("ShaderMounted", id)
			stop()
			return
		end

		shaderpack.WhenMounted(id, shaders, start, textures)
	end

	if convar then
		cvars.RemoveChangeCallback(convar:GetName(), id)
		cvars.AddChangeCallback(convar:GetName(), apply, id)
	end

	return apply
end

local pendingToggles = {}

local function applyNextToggle()
	local id = table.remove(pendingToggles, 1)
	if not id then
		hook.Remove("Think", "shaderpack_toggles")
		return
	end

	local ok, err = pcall(shaderpack.toggles.apply[id])
	if not ok then
		ErrorNoHalt("shaderpack: " .. id .. ": " .. tostring(err) .. "\n")
	end
end

cvars.RemoveChangeCallback("borealis_enabled", "shaderpack")
cvars.AddChangeCallback("borealis_enabled", function()
	pendingToggles = table.Add({}, shaderpack.toggles.order)
	hook.Add("Think", "shaderpack_toggles", applyNextToggle)
end, "shaderpack")

cvars.RemoveChangeCallback("sv_tod_enabled", "shaderpack")
cvars.AddChangeCallback("sv_tod_enabled", function()
	for _, id in ipairs(shaderpack.toggles.order) do
		if shaderpack.toggles.tod[id] and not table.HasValue(pendingToggles, id) then
			pendingToggles[#pendingToggles + 1] = id
		end
	end
	hook.Add("Think", "shaderpack_toggles", applyNextToggle)
end, "shaderpack")

function shaderpack.AfterWorld(id, fn)
	if LocalPlayer and IsValid(LocalPlayer()) then
		fn()
		return
	end

	hook.Add("InitPostEntity", id, function()
		hook.Remove("InitPostEntity", id)
		fn()
	end)
end

function shaderpack.UsableRT(t, w, h)
	if t == nil or t:IsError() then return false end
	if w then return t:Width() == w and (h == nil or t:Height() == h) end

	return t:Width() > 64
end

local sizedTargets = {}

function shaderpack.SizedRT(name, w, h, sizeMode, depth, flags, format)
	local byName = sizedTargets[name]
	if not byName then
		byName = {}
		sizedTargets[name] = byName
	end

	local key = w * 65536 + h
	local rt = byName[key]
	if rt then return rt end

	rt = GetRenderTargetEx(name .. "_" .. w .. "x" .. h, w, h, sizeMode, depth, flags, 0, format)
	if not shaderpack.UsableRT(rt, w, h) then return nil end
	byName[key] = rt

	return rt
end

local SECONDARY_VIEWS = CreateClientConVar("borealis_secondary_views", "1", true, false, "draw the effects in scopes, mirrors and other views that addons render into a texture")
local ENGINE_TARGETS = { _rt_waterreflection = true, _rt_waterrefraction = true, _rt_camera = true }
local secondaryFrame, secondaryName = -1, nil

function shaderpack.ViewAllowed()
	local rt = render.GetRenderTarget()
	if rt == nil then return true end
	if not SECONDARY_VIEWS:GetBool() then return false end

	local name = rt:GetName()
	if ENGINE_TARGETS[name] then return false end

	local frame = FrameNumber()
	if frame == secondaryFrame then return name == secondaryName end

	local vs = render.GetViewSetup(true)
	if vs.x < 0 or vs.y < 0 or vs.x + vs.width > rt:Width() or vs.y + vs.height > rt:Height() then return false end
	secondaryFrame, secondaryName = frame, name

	return true
end

function shaderpack.ViewKey()
	return FrameNumber() * 2 + (render.GetRenderTarget() and 1 or 0)
end

function shaderpack.ViewRect()
	if render.GetRenderTarget() == nil then return 0, 0, ScrW(), ScrH() end

	local vs = render.GetViewSetup(true)

	return vs.x, vs.y, vs.width, vs.height
end

function shaderpack.ViewSize()
	local _, _, w, h = shaderpack.ViewRect()

	return w, h
end

function shaderpack.TargetSize()
	local rt = render.GetRenderTarget()
	if rt == nil then return ScrW(), ScrH() end

	return rt:Width(), rt:Height()
end

function shaderpack.ViewFillsTarget()
	local x, y, w, h = shaderpack.ViewRect()
	local tw, th = shaderpack.TargetSize()

	return x == 0 and y == 0 and w == tw and h == th
end

function shaderpack.PackColor(r, g, b)
	return math.floor(math.Clamp(r, 0, 1) * 255) * 65536 + math.floor(math.Clamp(g, 0, 1) * 255) * 256 + math.floor(math.Clamp(b, 0, 1) * 255)
end

function shaderpack.ToLinear(c)
	c = c / 255

	return c <= 0.04045 and c / 12.92 or ((c + 0.055) / 1.055) ^ 2.4
end

function shaderpack.SunDir()
	local procsky = shaderpack.procsky
	if procsky and procsky.GetLights then
		return procsky.GetLights()
	elseif tod and tod.CurrentParams and isangle(tod.CurrentParams.sun_angles) then
		return -tod.CurrentParams.sun_angles:Forward()
	end

	return Vector(0, 0, 1)
end

function shaderpack.Elevation(dir)
	return math.deg(math.asin(math.Clamp(dir.z, -1, 1)))
end

function shaderpack.Overcast()
	local procsky = shaderpack.procsky

	return procsky and procsky.GetOvercast and procsky.GetOvercast() or 0
end

function shaderpack.ToneMapScale()
	return tod and tod.ToneMapScale and tod.ToneMapScale() or render.GetToneMappingScaleLinear().x
end

function shaderpack.ViewTan()
	local vs = render.GetViewSetup(true)
	local halfW = math.tan(math.rad(vs.fov) * 0.5)

	return halfW, halfW / vs.aspect, vs
end

function shaderpack.ScreenQuadRays()
	local ang = EyeAngles()
	local fwd, right = ang:Forward(), ang:Right()
	local halfW, halfH = shaderpack.ViewTan()
	local x, y, w, h = shaderpack.ViewRect()
	local tw, th = shaderpack.TargetSize()
	if x ~= 0 or w ~= tw then
		fwd:Add(right * (halfW * (tw - 2 * x - w) / w))
		halfW = halfW * tw / w
	end
	if y ~= 0 or h ~= th then
		halfH = halfH * th / h
	end

	return fwd, right, halfW, halfH
end

local render_DrawScreenQuad, render_EnableClipping = render.DrawScreenQuad, render.EnableClipping

function shaderpack.DrawScreenQuad(...)
	local clipping = render_EnableClipping(false)
	render_DrawScreenQuad(...)
	render_EnableClipping(clipping)
end

local KEYS = {}
for i = 0, 3 do
	local reg = "$c" .. i
	KEYS[reg] = { reg .. "_x", reg .. "_y", reg .. "_z", reg .. "_w" }
end

function shaderpack.SetConstant(mat, reg, x, y, z, w)
	local keys = KEYS[reg]
	if x then mat:SetFloat(keys[1], x) end
	if y then mat:SetFloat(keys[2], y) end
	if z then mat:SetFloat(keys[3], z) end
	if w then mat:SetFloat(keys[4], w) end
end

local cubeModel
function shaderpack.SetVertexConstants(rows)
	if not IsValid(cubeModel) then
		cubeModel = ClientsideModel("models/shadertest/vertexlit.mdl")
		cubeModel:SetNoDraw(true)
		cubeModel:SetModelScale(0)
	end

	render.SuppressEngineLighting(true)
	for i = 0, 5 do
		local r = rows[i + 1]
		if r then
			render.SetModelLighting(i, r[1], r[2], r[3])
		else
			render.SetModelLighting(i, 0, 0, 0)
		end
	end

	cubeModel:DrawModel()
	render.SuppressEngineLighting(false)
end
