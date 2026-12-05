local PS, VS = "borealis_wet_ps30", "borealis_fog_vs30"
local NOISE = "shaderpack/procsky/fognoise"

if SERVER then
	shaderpack.AddResources({ VS, PS }, { NOISE })

	return
end

local cover, depthslices, procsky, fog, bspdata = shaderpack.cover, shaderpack.depthslices, shaderpack.procsky, shaderpack.fog, bspdata
local ENABLED = CreateClientConVar("borealis_wetness", "1", true, false, "darken and gloss the surfaces the rain reaches")
local SPAN_ONLY = CreateClientConVar("borealis_wetness_world_only", "0", true, false, "take wetness cover from the baked span map instead of the trace grid")

local function spanOnly()
	return SPAN_ONLY:GetBool() and cover.Spans() ~= nil
end

local WET_RATE, DRY_RATE = 1 / 20, 1 / 60
local POOL_RATE, POOL_DRY_RATE = 1 / 40, 1 / 180
local ORDER = 0.5
local PUDDLE_LEVELS = {
	{ 0, 1.1 }, { 0.01, 0.81 }, { 0.05, 0.73 }, { 0.1, 0.68 }, { 0.25, 0.6 }, { 0.5, 0.5 },
	{ 0.75, 0.41 }, { 0.9, 0.33 }, { 0.95, 0.29 }, { 0.99, 0.21 }, { 1, -0.1 },
}

local function puddleLevel(share)
	for i = 2, #PUDDLE_LEVELS do
		local a, b = PUDDLE_LEVELS[i - 1], PUDDLE_LEVELS[i]
		if share <= b[1] then
			return Lerp((share - a[1]) / (b[1] - a[1]), a[2], b[2])
		end
	end

	return PUDDLE_LEVELS[#PUDDLE_LEVELS][2]
end

local toLinear, setConstant = shaderpack.ToLinear, shaderpack.SetConstant

local MAT
local materialSerial = 0

local function build()
	materialSerial = materialSerial + 1
	MAT = CreateShaderMaterial("borealis_wetness_" .. os.time() .. "_" .. materialSerial, {
		["$pixshader"] = PS,
		["$vertexshader"] = VS,
		["$texture3"] = NOISE,
		["$linearread_basetexture"] = 0,
		["$linearread_texture1"] = 1,
		["$linearread_texture2"] = 1,
		["$linearread_texture3"] = 1,
		["$linearread_texture4"] = 1,
		["$linearread_texture5"] = 1,
		["$linearread_texture6"] = 1,
		["$linearwrite"] = 0,
		["$additive"] = 0,
		["$alpha_blend"] = 0,
		["$nocull"] = 1,
		["$ignorez"] = 0,
		["$c0_x"] = 0, ["$c0_y"] = 0, ["$c0_z"] = 0, ["$c0_w"] = 0,
		["$c1_x"] = 0, ["$c1_y"] = 0, ["$c1_z"] = 0, ["$c1_w"] = 0,
		["$c2_x"] = 0, ["$c2_y"] = 0, ["$c2_z"] = 0, ["$c2_w"] = 0,
		["$c3_x"] = 0, ["$c3_y"] = 0, ["$c3_z"] = 0, ["$c3_w"] = 0,
	}, "screenspace_general_8tex")
end

local RAIN_MIN = 0.02
local PROPS_DRY_RATE, PROPS_WET_RATE = 1 / 5, 1
local POOL_LIGHT = 0.25
local RIPPLE_LIGHT = 0.3

local wet, pool, active, frozen = 0, 0, false, false
local propsDry = 1

local function rainStrength()
	local rain = tod and tod.rain

	return rain and rain.strength or 1
end

local function ease(value, target, rise, fall, dt)
	if target > value then
		return math.min(target, value + rise * dt)
	end

	return math.max(target, value - fall * dt)
end

local function think()
	local rain = not frozen and tod and tod.rain and tod.rain.amount or 0
	local dt = RealFrameTime()
	wet = ease(wet, rain, WET_RATE, DRY_RATE, dt)
	pool = ease(pool, rain * Lerp(rainStrength(), POOL_LIGHT, 1), POOL_RATE, POOL_DRY_RATE, dt)
	propsDry = ease(propsDry, rain > RAIN_MIN and 0 or 1, PROPS_DRY_RATE, PROPS_WET_RATE, dt)
	active = wet > 0.001 or pool > 0.001
end

local function groundOnly()
	if not cover.Spans() then return 0 end

	return SPAN_ONLY:GetBool() and 1 or propsDry
end

local FAR_COLUMN, FAR_COLUMNS = 128, 64
local FAR_TRACES_PER_FRAME = 32
local FAR_DEFAULT = 0.7
local FAR_TRACE_HEIGHT, FAR_TRACE_HEIGHT_LOW, FAR_TRACE_DEPTH = 1024, 128, 4096
local FAR_RETRACE_Z = 1024
local SHORE_DEPTH = 8
local Z_MIN, Z_RANGE = cover.Z_MIN, cover.Z_RANGE

local farRT, farX, farY, farZ
local farQueue, farTexelColumn = {}, {}
local farTrace = { mask = MASK_SOLID_BRUSHONLY, start = Vector(), endpos = Vector(), output = {} }
local farWater = { mask = MASK_WATER, start = Vector(), endpos = Vector(), output = {} }

local function farColumn(cx, cy, z)
	local x, y = (cx + 0.5) * FAR_COLUMN, (cy + 0.5) * FAR_COLUMN
	farTrace.start:SetUnpacked(x, y, z + FAR_TRACE_HEIGHT)
	farTrace.endpos:SetUnpacked(x, y, z - FAR_TRACE_DEPTH)
	local tr = bspdata.TraceLine(farTrace)
	if tr.StartSolid then
		farTrace.start:SetUnpacked(x, y, z + FAR_TRACE_HEIGHT_LOW)
		tr = bspdata.TraceLine(farTrace)
		if tr.StartSolid then return FAR_DEFAULT end
	end

	if not tr.Hit or tr.HitSky then return FAR_DEFAULT end

	farWater.start:Set(farTrace.start)
	farWater.endpos:SetUnpacked(x, y, tr.HitPos.z - SHORE_DEPTH)
	local water = bspdata.TraceLine(farWater)

	return cover.GLOSS[tr.MatType] or 1, water.Hit and not water.StartSolid and water.HitPos.z or nil
end

local function clearFar(z)
	render.PushRenderTarget(farRT)
	render.Clear(0, 0, math.floor(FAR_DEFAULT * 255 + 0.5), 255)
	render.PopRenderTarget()
	farQueue, farTexelColumn = {}, {}
	farX, farY, farZ = nil, nil, z
end

local function updateFar(eye)
	if not farRT then
		farRT = GetRenderTargetEx("borealis_wet_gloss_" .. FAR_COLUMNS, FAR_COLUMNS, FAR_COLUMNS, RT_SIZE_NO_CHANGE, MATERIAL_RT_DEPTH_NONE, 0, 0, IMAGE_FORMAT_RGBA8888)
		if not shaderpack.UsableRT(farRT, FAR_COLUMNS) then
			farRT = nil

			return
		end

		clearFar(eye.z)
	end

	local half = FAR_COLUMNS / 2
	local ex, ey = math.floor(eye.x / FAR_COLUMN), math.floor(eye.y / FAR_COLUMN)
	local x0, y0 = ex - half, ey - half
	if math.abs(eye.z - farZ) > FAR_RETRACE_Z or (farX and (math.abs(x0 - farX) >= FAR_COLUMNS or math.abs(y0 - farY) >= FAR_COLUMNS)) then
		clearFar(eye.z)
	end

	if x0 ~= farX or y0 ~= farY then
		farX, farY = x0, y0
		local pending = {}
		for cy = y0, y0 + FAR_COLUMNS - 1 do
			for cx = x0, x0 + FAR_COLUMNS - 1 do
				local key = cover.ColumnKey(cx, cy)
				if farTexelColumn[cx % FAR_COLUMNS * FAR_COLUMNS + cy % FAR_COLUMNS] ~= key then
					pending[#pending + 1] = { key, math.max(math.abs(cx - ex), math.abs(cy - ey)) }
				end
			end
		end

		table.sort(pending, function(a, b) return a[2] > b[2] end)
		farQueue = {}
		for i = 1, #pending do
			farQueue[i] = pending[i][1]
		end
	end

	if #farQueue == 0 then return end

	render.PushRenderTarget(farRT)
	for _ = 1, FAR_TRACES_PER_FRAME do
		local key = table.remove(farQueue)
		if not key then break end

		local cx, cy = cover.ColumnFromKey(key)
		if cx >= farX and cx < farX + FAR_COLUMNS and cy >= farY and cy < farY + FAR_COLUMNS then
			local gloss, level = farColumn(cx, cy, eye.z)
			local v = level and math.floor(math.Clamp((level - Z_MIN) / Z_RANGE, 0, 1) * 65535 + 0.5) or 0
			local hi = math.floor(v / 256)
			render.SetViewPort(cx % FAR_COLUMNS, cy % FAR_COLUMNS, 1, 1)
			render.Clear(hi, v - hi * 256, math.floor(gloss * 255 + 0.5), level and 0 or 255)
			farTexelColumn[cx % FAR_COLUMNS * FAR_COLUMNS + cy % FAR_COLUMNS] = key
		end
	end
	render.SetViewPort(0, 0, FAR_COLUMNS, FAR_COLUMNS)
	render.PopRenderTarget()
end

local function prepare()
	if active then
		local eye = EyePos()
		if not spanOnly() then cover.Update(eye) end
		updateFar(eye)
	end
end

local function skyColors()
	local tonemap = shaderpack.ToneMapScale()
	if procsky and procsky.GetSkyColors then
		local h, z = procsky.GetSkyColors()

		return h[1] * tonemap, h[2] * tonemap, h[3] * tonemap, z[1] * tonemap, z[2] * tonemap, z[3] * tonemap
	end

	local r, g, b = render.GetFogColor()
	r, g, b = toLinear(r) * tonemap, toLinear(g) * tonemap, toLinear(b) * tonemap

	return r, g, b, r, g, b
end

local FOG_DENSITY_MAX, FOG_FALLOFF_MAX = 0.001, 1000
local quadColor = Color(0, 0, 0, 255)
local wetConstants, spanConstants = Matrix(), Matrix()

local function draw()
	if not active then return end

	local spans = cover.Spans()
	local useSpans = spanOnly()
	local coverRT = cover.Texture()
	if not farRT or not (coverRT or useSpans) then return end

	if not MAT then build() end
	local bakedSun = bspdata.BakedSun()

	MAT:SetTexture("$texture2", coverRT or spans)
	MAT:SetTexture("$texture5", farRT)
	MAT:SetTexture("$texture6", spans or coverRT)
	local eye, ang = EyePos(), EyeAngles()
	local fwd, right = ang:Forward(), ang:Right()
	local halfW, halfH, vs = depthslices.ViewTan()
	local hr, hg, hb, zr, zg, zb = skyColors()
	setConstant(MAT, "$c0", eye.x, eye.y, eye.z, wet)
	setConstant(MAT, "$c1", fwd.x, fwd.y, fwd.z, halfW)
	setConstant(MAT, "$c2", hr, hg, hb, halfH)
	setConstant(MAT, "$c3", zr, zg, zb, vs.znear)

	local lut = procsky and procsky.GetLut and procsky.GetLut()
	local lutWeight, lutScale = 0, 0
	if lut then
		MAT:SetTexture("$texture4", lut)
		lutWeight = 1 - shaderpack.Overcast()
		lutScale = procsky.GetSkyScale() * shaderpack.ToneMapScale()
	end

	local rain = (tod and tod.rain and tod.rain.amount or 0) * Lerp(rainStrength(), RIPPLE_LIGHT, 1)
	local fogDensity, fogFalloff, fogBase = fog.Layer()
	wetConstants:SetUnpacked(
		CurTime() % 3600, rain, lutWeight, lutScale,
		right.x, right.y, right.z, puddleLevel(pool),
		bakedSun.x, bakedSun.y, bakedSun.z, pool,
		(farX + FAR_COLUMNS / 2) * FAR_COLUMN, (farY + FAR_COLUMNS / 2) * FAR_COLUMN, fogBase, spans and vs.zfar or -vs.zfar
	)
	MAT:SetMatrix("$viewprojmat", wetConstants)
	spanConstants:SetField(1, 1, useSpans and 1 or 0)
	spanConstants:SetField(1, 2, groundOnly())
	MAT:SetMatrix("$invviewprojmat", spanConstants)
	quadColor.r = math.floor(math.min(fogDensity / FOG_DENSITY_MAX, 1) * 255 + 0.5)
	quadColor.g = math.floor(math.Clamp(fogFalloff / FOG_FALLOFF_MAX, 1 / 255, 1) * 255 + 0.5)
	quadColor.b = depthslices.Samples()

	return depthslices.Composite(MAT, quadColor)
end

local NOISE_FILE = "materials/" .. NOISE .. ".vtf"
local NOISE_SIZE = 128
local NOISE_PLANE = NOISE_SIZE * NOISE_SIZE
local PATCH_SCALE, PATCH_SLICE = 1 / 900, 63
local DETAIL_SCALE, DETAIL_SLICE = 1 / 140, 31
local PATCH_DRY, ABSORB_LEVEL = 0.35, 0.3
local PUDDLE_EDGE, PUDDLE_DETAIL = 0.03, 0.08
local COVER_MARGIN, SLOPE_MARGIN, SLOPE_MARGIN_MAX, UNTRACED_MAX = 12, 34, 64, 8
local UP_MIN, UP_FULL = 0.2, 0.6
local STEP_SOUNDS = { "player/footsteps/slosh1.wav", "player/footsteps/slosh2.wav", "player/footsteps/slosh3.wav", "player/footsteps/slosh4.wav" }
local STEP_LEVEL, STEP_PITCH, STEP_PITCH_SPREAD = 70, 160, 5
local PUDDLE_VOLUME, DAMP_VOLUME, DAMP_MIN = 0.8, 0.28, 0.3

local patchNoise, detailNoise
local stepTrace = { mask = MASK_SOLID, start = Vector(), endpos = Vector(), output = {} }
local skyTrace = { mask = MASK_SOLID_BRUSHONLY, start = Vector(), endpos = Vector(), output = {} }

local function loadNoise()
	patchNoise = false
	local f = file.Open(NOISE_FILE, "rb", "GAME")
	if not f then return end

	f:Seek(12)
	local header = f:ReadULong()
	if f:Size() ~= header + NOISE_PLANE * NOISE_SIZE then
		f:Close()

		return
	end

	f:Seek(header + PATCH_SLICE * NOISE_PLANE)
	local patch = f:Read(NOISE_PLANE * 2)
	f:Seek(header + DETAIL_SLICE * NOISE_PLANE)
	detailNoise = f:Read(NOISE_PLANE * 2)
	f:Close()
	patchNoise = patch
end

local function noiseTexel(planes, x, y)
	local i = y % NOISE_SIZE * NOISE_SIZE + x % NOISE_SIZE + 1

	return string.byte(planes, i) + string.byte(planes, i + NOISE_PLANE)
end

local function noiseAt(planes, u, v)
	local x, y = u * NOISE_SIZE - 0.5, v * NOISE_SIZE - 0.5
	local x0, y0 = math.floor(x), math.floor(y)
	local fx, fy = x - x0, y - y0
	local a = Lerp(fx, noiseTexel(planes, x0, y0), noiseTexel(planes, x0 + 1, y0))
	local b = Lerp(fx, noiseTexel(planes, x0, y0 + 1), noiseTexel(planes, x0 + 1, y0 + 1))

	return Lerp(fy, a, b) / 510
end

local function smoothstep(a, b, x)
	local t = math.Clamp((x - a) / (b - a), 0, 1)

	return t * t * (3 - 2 * t)
end

local function exposed(p, nz)
	local top = not spanOnly() and cover.HeightAt(p.x, p.y)
	if top then
		local slope = math.min(SLOPE_MARGIN * math.sqrt(math.max(1 - nz * nz, 0)) / math.max(nz, 0.01), SLOPE_MARGIN_MAX)

		return top <= p.z + COVER_MARGIN + slope and p.z - top < UNTRACED_MAX
	end

	skyTrace.start:SetUnpacked(p.x, p.y, p.z + 4)
	skyTrace.endpos:SetUnpacked(p.x, p.y, p.z + Z_RANGE)
	util.TraceLine(skyTrace)

	return skyTrace.output.HitSky or not skyTrace.output.Hit
end

local function puddled(x, y, matType, upward)
	local patch = noiseAt(patchNoise, x * PATCH_SCALE, y * PATCH_SCALE)
	local threshold = puddleLevel(pool) + (1 - (cover.GLOSS[matType] or 1)) * ABSORB_LEVEL
	local level = patch
	if math.abs(patch - threshold) < PUDDLE_DETAIL then
		level = level + (noiseAt(detailNoise, x * DETAIL_SCALE, y * DETAIL_SCALE) - 0.5) * PUDDLE_DETAIL
	end

	return smoothstep(threshold, threshold + PUDDLE_EDGE, level) * upward > 0.5, patch
end

local SPRAY_SCAN, SPRAY_SCAN_INTERVAL = 1024, 0.25
local SPRAY_DROP, SPRAY_SIZE, SPRAY_HOLD, SPRAY_GLOSS = 24, 0.5, 0.3, 0.6
local spray = { candidates = {}, tracks = {}, sounds = {}, nextScan = 0, corner = Vector(SPRAY_SCAN, SPRAY_SCAN, SPRAY_SCAN) }

function spray.Filter(ent)
	return ent ~= spray.entity and ent:GetParent() ~= spray.entity and not ent:IsPlayer()
end

local groundTrace = { mask = MASK_SOLID, start = Vector(), endpos = Vector(), output = {}, filter = spray.Filter }

local function groundAt(x, y)
	groundTrace.start:SetUnpacked(x, y, spray.top)
	groundTrace.endpos:SetUnpacked(x, y, spray.bottom)
	util.TraceLine(groundTrace)
	local hit = groundTrace.output
	if not hit.Hit or hit.StartSolid or (not hit.HitWorld and groundOnly() > 0.5) then return end

	return hit
end

function spray.Surface(x, y)
	local hit = groundAt(x, y)
	if not hit or (cover.GLOSS[hit.MatType] or 1) < SPRAY_GLOSS then return end

	local nz = hit.HitNormal.z
	local upward = smoothstep(UP_MIN, UP_FULL, nz)
	if upward <= 0 or not exposed(hit.HitPos, nz) or not puddled(x, y, hit.MatType, upward) then return end

	spray.hit = true

	return hit.HitPos.z
end

spray.wheelIds, spray.wheelChildren, spray.wheelPoints = {}, {}, {}

function spray.Wheels(e)
	local model = e:GetModel()
	local ids = spray.wheelIds[model]
	if not ids then
		ids = {}
		for _, att in ipairs(e:GetAttachments() or {}) do
			if att.name:lower():sub(1, 5) == "wheel" then ids[#ids + 1] = att.id end
		end
		spray.wheelIds[model] = ids
	end

	local children = spray.wheelChildren[e]
	if not children then
		children = {}
		for _, child in ipairs(e:GetChildren()) do
			if IsValid(child) and child:GetClass():find("wheel", 1, true) then children[#children + 1] = child end
		end
		spray.wheelChildren[e] = children
	end

	local points = spray.wheelPoints
	table.Empty(points)
	for _, id in ipairs(ids) do
		local att = e:GetAttachment(id)
		if att then points[#points + 1] = att.Pos end
	end
	for _, child in ipairs(children) do
		if IsValid(child) then points[#points + 1] = child:GetPos() end
	end

	return #points > 0 and points or nil
end

function spray.Stop()
	table.Empty(spray.tracks)
	table.Empty(spray.wheelChildren)
	local wakes = shaderpack.wakes
	if wakes and wakes.StopSkimSounds then wakes.StopSkimSounds(spray.sounds) end
end

function spray.Update()
	local wakes = shaderpack.wakes
	if not patchNoise or puddleLevel(pool) >= 1 or not (wakes and wakes.Skim) then
		spray.Stop()

		return
	end

	local now = RealTime()
	local eye = EyePos()
	if now >= spray.nextScan then
		spray.nextScan = now + SPRAY_SCAN_INTERVAL
		spray.candidates = ents.FindInBox(eye - spray.corner, eye + spray.corner)
		table.Empty(spray.wheelChildren)
	end

	local tracks, seen = spray.tracks, {}
	for _, e in ipairs(spray.candidates) do
		if not wakes.Floats(e) or e:WaterLevel() > 0 then continue end

		seen[e] = true
		local track = tracks[e]
		local pos = e:GetPos()
		if track and track.pos == pos then
			track.energy = nil
			continue
		end

		local nextTrack = { pos = pos, time = now, wetUntil = track and track.wetUntil or 0 }
		local dt = track and now - track.time or 0
		if dt > 0 and math.Distance(pos.x, pos.y, track.pos.x, track.pos.y) > wakes.SkimMin * dt then
			local mins, maxs = e:WorldSpaceAABB()
			spray.top, spray.bottom, spray.entity, spray.hit = (mins.z + maxs.z) * 0.5, mins.z - SPRAY_DROP, e, false
			if groundAt((mins.x + maxs.x) * 0.5, (mins.y + maxs.y) * 0.5) then
				wakes.Skim(e, track, nextTrack, pos, now, mins.z, eye, spray.Surface, SPRAY_SIZE, spray.Wheels(e))
				if spray.hit then nextTrack.wetUntil = now + SPRAY_HOLD end
			end
		end
		if nextTrack.wetUntil < now then nextTrack.energy = nil end
		tracks[e] = nextTrack
	end

	for e in pairs(tracks) do
		if not seen[e] then tracks[e] = nil end
	end

	if wakes.SkimSounds then wakes.SkimSounds(eye, tracks, spray.sounds, SPRAY_SIZE) end
end

local function footstep(ply, pos, _, _, volume)
	if not active or not patchNoise then return end
	if ply:WaterLevel() > 0 then return end

	stepTrace.start:SetUnpacked(pos.x, pos.y, pos.z + 4)
	stepTrace.endpos:SetUnpacked(pos.x, pos.y, pos.z - 16)
	stepTrace.filter = ply
	util.TraceLine(stepTrace)
	local hit = stepTrace.output
	if not hit.Hit or (not hit.HitWorld and groundOnly() > 0.5) then return end

	local nz = hit.HitNormal.z
	local upward = smoothstep(UP_MIN, UP_FULL, nz)
	if upward <= 0 or not exposed(hit.HitPos, nz) then return end

	local puddle, patch = puddled(hit.HitPos.x, hit.HitPos.y, hit.MatType, upward)
	local gain
	if puddle then
		gain = PUDDLE_VOLUME
	else
		local damp = wet * upward * Lerp(smoothstep(0.3, 0.7, patch), 1 - PATCH_DRY, 1)
		if damp <= DAMP_MIN then return end

		gain = DAMP_VOLUME * damp
	end

	ply:EmitSound(STEP_SOUNDS[math.random(#STEP_SOUNDS)], STEP_LEVEL, math.random(STEP_PITCH - STEP_PITCH_SPREAD, STEP_PITCH + STEP_PITCH_SPREAD), math.min(volume * gain, 1))
end

local function stop()
	shaderpack.footsteps.Remove("borealis_wetness")
	hook.Remove("Think", "borealis_wetness")
	hook.Remove("Think", "borealis_wetness_spray")
	spray.Stop()
	hook.Remove("PreRender", "borealis_wetness")
	depthslices.RemoveEffect("borealis_wetness")
	active = false
end

local winterRemoved = false

local function freeze()
	frozen = not winterRemoved and shaderpack.ice ~= nil and shaderpack.ice.Active()
	if frozen then
		wet, pool = 0, 0
	end
end

local function start()
	stop()
	MAT = nil
	freeze()
	hook.Add("Think", "borealis_wetness", think)
	hook.Add("Think", "borealis_wetness_spray", function()
		if active then
			spray.Update()
		else
			spray.Stop()
		end
	end)
	hook.Add("PreRender", "borealis_wetness", prepare)
	if patchNoise == nil then loadNoise() end
	shaderpack.footsteps.Add("borealis_wetness", footstep)
	depthslices.AddEffect("borealis_wetness", ORDER, draw, false, function() return active end)
end

shaderpack.Toggle("borealis_wetness", ENABLED, { PS, VS }, start, stop, { NOISE })()
shaderpack.AfterWorld("borealis_wetness", freeze)
cvars.AddChangeCallback("sv_borealis_ice", freeze, "borealis_wetness")

hook.Add("TOD_WinterRemoved", "borealis_wetness", function()
	winterRemoved = true
	frozen = false
end)
