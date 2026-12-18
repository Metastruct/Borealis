local wakes = shaderpack.wakes or {}
shaderpack.wakes = wakes

local SIM_PS = "borealis_wakesim_ps30"
wakes.SIM_PS = SIM_PS

local BULLET_NET = "borealis_wakes_bullet"
local BULLET_MAX_PER_TICK = 24
local SPLASH_MIN, SPLASH_MAX, SPLASH_BITS = 4, 8, 6
local WATER_CONTENTS = bit.bor(CONTENTS_WATER, CONTENTS_SLIME)
local ENTRY_DEPTH = Vector(0, 0, 0.1)

local entryRes = {}
local entryTrace = { mask = MASK_WATER, output = entryRes }

local function splashSize(ammoType)
	local id = isstring(ammoType) and game.GetAmmoID(ammoType) or -1
	local data = id >= 0 and game.GetAmmoData(id)
	local lo, hi = data and data.minsplash or 0, data and data.maxsplash or 0
	if hi <= 0 then lo, hi = SPLASH_MIN, SPLASH_MAX end

	return math.Rand(lo, hi)
end

local function waterEntry(tr)
	if not tr or not tr.StartPos or not tr.HitPos then return end
	if bit.band(util.PointContents(tr.StartPos), WATER_CONTENTS) ~= 0 then return end

	entryTrace.start, entryTrace.endpos = tr.StartPos, tr.HitPos
	util.TraceLine(entryTrace)
	if not entryRes.Hit then return end

	local pos = entryRes.HitPos
	if bit.band(util.PointContents(pos - ENTRY_DEPTH), WATER_CONTENTS) == 0 then return end

	return pos
end

if SERVER then
	util.AddNetworkString(BULLET_NET)

	local tick, sent = -1, 0
	hook.Add("PostEntityFireBullets", "borealis_wakes", function(ent, data)
		local now = engine.TickCount()
		if now ~= tick then tick, sent = now, 0 end
		if sent >= BULLET_MAX_PER_TICK then return end

		local pos = waterEntry(data.Trace)
		if not pos then return end

		local filter = RecipientFilter()
		filter:AddPVS(pos)
		if IsValid(ent) and ent:IsPlayer() and not game.SinglePlayer() then filter:RemovePlayer(ent) end
		if filter:GetCount() == 0 then return end

		sent = sent + 1
		net.Start(BULLET_NET, true)
		net.WriteVector(pos)
		net.WriteUInt(math.Clamp(math.floor(splashSize(data.AmmoType) + 0.5), 0, 2 ^ SPLASH_BITS - 1), SPLASH_BITS)
		net.Send(filter)
	end)

	return
end

local LEVELS, LEVEL, TEXEL = 4, 512, 4
local STRIDE = LEVEL + 2
local ATLAS = STRIDE * 2
local NEAR_HALF = LEVEL * TEXEL
local FAR_HALF = LEVEL * TEXEL * 2 ^ (LEVELS - 1) / 2
local RECENTRE_STEP = 32
local SWEEP_BATCH = 64
local SPRAY_RANGE = 3000
local RATE = 30
local MAX_STEPS = 3
local SLEEP = 30
local CANDIDATE_INTERVAL = 0.25
local SUBMERGED = 8
local SURFACE_CELL = 64
local SURFACE_BAND = 512
local CAPTURE_LIFT = 64
local SWEEP_STEPS = 8
local SWEEP_MAX = 512
local HULL_MARGIN = 16
local HULL_LIFT = 4
local SKIM_SOUNDS = { "vehicles/airboat/pontoon_fast_water_loop1.wav", "vehicles/airboat/pontoon_fast_water_loop2.wav" }
local SOUND_MAX = 4
local SOUND_LEVEL = 75
local SOUND_FADE = 3
local SPRAY_MAT = "effects/splash4"
local SPRAY_REF_SIZE = 24
local SPRAY_MAX_PER_FRAME = 16
local SPRAY_GRAVITY = Vector(0, 0, -900)
local SPRAY_ALBEDO = 0.45
local SPRAY_NEUTRAL = 0.6
local SPRAY_AMBIENT_FILL = 0.5
local SPRAY_UP = Vector(0, 0, 1)
local SPRAY_CENTRELINE = 8

local CONFIG = {
	speed = 0.4,
	damping = 0.985,
	depth = 1,
	foamDecay = 0.985,
	splash = 8,
	splashMin = 150,
	splashSpeed = 800,
	skimMin = 120,
	skimFull = 800,
	skimRate = 120,
	skimLift = 0.35,
	skimThrow = 0.3,
	skimCarry = 0.6,
	skimFoam = 0.8,
	bulletRadius = 1,
	bulletDig = 0.05,
}

local setConstant = shaderpack.SetConstant

local levelTexel, levelX, levelY = {}, {}, {}
for i = 1, LEVELS do
	levelTexel[i] = TEXEL * 2 ^ (i - 1)
	levelX[i] = (i - 1) % 2 * STRIDE + 1
	levelY[i] = math.floor((i - 1) / 2) * STRIDE + 1
end

local stateRTs, forceRT, simMats = {}, nil, nil
local cur, winX, winY = 1, {}, {}
local eyeX, eyeY
local viewEye = Vector()
local simTime, lastActive, tick = 0, -math.huge, 0
local candidates, nextCandidates = {}, 0
local farList, farNext, sweepList, sweepIndex = {}, {}, nil, 1
local tracked, pending, surfaces, impacts = {}, {}, {}, {}
local probe = Vector()
local emitter, stampMat
local capturing = false
local sounds = {}

local function floats(e)
	if not IsValid(e) or e:IsDormant() then return false end
	if e:IsPlayer() then return e:Alive() and not e:InVehicle() end
	if e:IsWeapon() or IsValid(e:GetParent()) then return false end

	local model = e:GetModel()
	if not model or model:sub(-4):lower() ~= ".mdl" then return false end

	local class = e:GetClass()

	return class ~= "viewmodel" and class ~= "predicted_viewmodel"
end

local scanCorner = Vector(NEAR_HALF, NEAR_HALF, NEAR_HALF)

local function findCandidates(eye)
	local now = RealTime()
	if now < nextCandidates then return end
	nextCandidates = now + CANDIDATE_INTERVAL

	candidates = {}
	for _, e in ipairs(ents.FindInBox(eye - scanCorner, eye + scanCorner)) do
		if floats(e) then candidates[#candidates + 1] = e end
	end
end

local surfaceAt

local function sweepFar(eye)
	if not sweepList then
		local _, list = ents.Iterator()
		sweepList, sweepIndex, farNext = list, 1, {}
	end

	local last = math.min(sweepIndex + SWEEP_BATCH - 1, #sweepList)
	for i = sweepIndex, last do
		local e = sweepList[i]
		if IsValid(e) and e:EntIndex() > 0 then
			local p = e:GetPos()
			if math.abs(p.x - eye.x) < FAR_HALF and math.abs(p.y - eye.y) < FAR_HALF and floats(e) then
				local mins, maxs = e:WorldSpaceAABB()
				if surfaceAt((mins.x + maxs.x) * 0.5, (mins.y + maxs.y) * 0.5, mins.z, maxs.z) then farNext[#farNext + 1] = e end
			end
		end
	end

	sweepIndex = last + 1
	if sweepIndex > #sweepList then farList, sweepList = farNext, nil end
end

function surfaceAt(x, y, bottom, top)
	local water = shaderpack.surfacewater
	probe:SetUnpacked(x, y, bottom + 1)
	if not water.IsUnderwater(probe) then return end

	local key = math.floor(x / SURFACE_CELL) .. ":" .. math.floor(y / SURFACE_CELL) .. ":" .. math.floor(bottom / SURFACE_BAND)
	local z = surfaces[key]
	if not z then
		z = water.SurfaceZ(probe)
		surfaces[key] = z
	end
	if top < z - SUBMERGED then return end

	return z
end


local function toGamma(c)
	c = math.max(c, 0)

	return math.min(math.floor((c <= 0.0031308 and c * 12.92 or 1.055 * c ^ (1 / 2.4) - 0.055) * 255 + 0.5), 255)
end

local function sprayColor(pos)
	local foliage = shaderpack.foliage
	local scale = foliage and foliage.WorldLightScale and foliage.WorldLightScale() or 1
	local tonemap = shaderpack.ToneMapScale()
	local l, d = render.ComputeLighting(pos, SPRAY_UP), render.ComputeDynamicLighting(pos, SPRAY_UP)
	local amb = render.GetAmbientLightColor()

	local r, g, b = toGamma(((l.x - d.x) * scale + amb.x * SPRAY_AMBIENT_FILL) * tonemap * SPRAY_ALBEDO),
		toGamma(((l.y - d.y) * scale + amb.y * SPRAY_AMBIENT_FILL) * tonemap * SPRAY_ALBEDO),
		toGamma(((l.z - d.z) * scale + amb.z * SPRAY_AMBIENT_FILL) * tonemap * SPRAY_ALBEDO)
	local luma = 0.2126 * r + 0.7152 * g + 0.0722 * b

	return Lerp(SPRAY_NEUTRAL, r, luma), Lerp(SPRAY_NEUTRAL, g, luma), Lerp(SPRAY_NEUTRAL, b, luma)
end

local function sprayEmitter(x, y, z)
	local pos = Vector(x, y, z + 8)
	if not IsValid(emitter) then emitter = ParticleEmitter(pos) end
	if not emitter then return end
	emitter:SetPos(pos)

	return pos
end

local function sprite(px, py, pz, vx, vy, vz, size, alpha, r, g, b)
	local p = emitter:Add(SPRAY_MAT, Vector(px, py, pz))
	if not p then return end

	p:SetVelocity(Vector(vx, vy, vz))
	p:SetGravity(SPRAY_GRAVITY)
	p:SetAirResistance(150)
	p:SetDieTime(0.35 + math.random() * 0.25)
	p:SetStartAlpha(alpha)
	p:SetEndAlpha(0)
	p:SetStartSize(size * 0.2)
	p:SetEndSize(size)
	p:SetRoll(math.random() * 360)
	p:SetRollDelta((math.random() - 0.5) * 2)
	p:SetColor(r, g, b)
end

local function hullExtents(e, dx, dy)
	local mins, maxs = e:OBBMins(), e:OBBMaxs()
	local ex, ey = (maxs.x - mins.x) * 0.5, (maxs.y - mins.y) * 0.5
	local f, r = e:GetForward(), e:GetRight()
	local along = ex * math.abs(f.x * dx + f.y * dy) + ey * math.abs(r.x * dx + r.y * dy)
	local across = ex * math.abs(f.x * dy - f.y * dx) + ey * math.abs(r.x * dy - r.y * dx)

	return e:LocalToWorld(e:OBBCenter()), along, across
end

local hullRes = {}
local hullTrace = { start = Vector(), endpos = Vector(), mask = MASK_ALL, ignoreworld = true, output = hullRes, whitelist = true }

local function hullPoint(e, cx, cy, sx, sy, across, z)
	if e:GetSolid() == SOLID_NONE then return cx + sx * across, cy + sy * across end

	local reach = across + HULL_MARGIN
	hullTrace.start:SetUnpacked(cx + sx * reach, cy + sy * reach, z + HULL_LIFT)
	hullTrace.endpos:SetUnpacked(cx, cy, z + HULL_LIFT)
	util.TraceLine(hullTrace)
	if not hullRes.Hit or hullRes.Entity ~= e or hullRes.StartSolid then return end

	return hullRes.HitPos.x, hullRes.HitPos.y
end

local function skim(e, track, nextTrack, pos, now, z, eye, surface, size, points)
	local dt = now - track.time
	if dt <= 0 then return end

	local vx, vy, vz = (pos.x - track.pos.x) / dt, (pos.y - track.pos.y) / dt, (pos.z - track.pos.z) / dt
	local speed = math.sqrt(vx * vx + vy * vy)
	local energy = math.Clamp((speed - CONFIG.skimMin) / (CONFIG.skimFull - CONFIG.skimMin), 0, 1)
	nextTrack.foam = energy * CONFIG.skimFoam
	if energy <= 0 then return end

	local dx, dy = vx / speed, vy / speed
	local centre, along, across = hullExtents(e, dx, dy)
	local scale = math.Clamp(across / SPRAY_REF_SIZE, 0.5, 3)
	nextTrack.energy, nextTrack.scale = energy, scale
	local due = (track.due or 0) + CONFIG.skimRate * energy * scale * dt
	local count = math.floor(due)
	nextTrack.due = due - count
	if count == 0 or pos:DistToSqr(eye) > SPRAY_RANGE * SPRAY_RANGE then return end

	local origin = sprayEmitter(centre.x, centre.y, z)
	if not origin then return end

	local r, g, b = sprayColor(origin)
	local carry = CONFIG.skimCarry
	hullTrace.filter = e
	for _ = 1, math.min(count, SPRAY_MAX_PER_FRAME) do
		local side, hx, hy
		if points then
			local p = points[math.random(#points)]
			hx, hy = p.x, p.y
			local offset = (hx - centre.x) * dy - (hy - centre.y) * dx
			if math.abs(offset) < SPRAY_CENTRELINE then
				side = math.random() < 0.5 and -1 or 1
			else
				side = offset > 0 and 1 or -1
			end
		else
			side = math.random() < 0.5 and -1 or 1
		end

		local sx, sy = dy * side, -dx * side
		if not points then
			local at = along * (math.sqrt(math.random()) * 1.1 - 0.2)
			hx, hy = hullPoint(e, centre.x + dx * at, centre.y + dy * at, sx, sy, across, z)
			if not hx then continue end
		end

		local hz = z
		if surface then
			hz = surface(hx, hy)
			if not hz then continue end
		end

		local out = speed * CONFIG.skimThrow * (0.5 + math.random()) * (size or 1)
		local up = speed * CONFIG.skimLift * (0.5 + math.random()) * (size or 1)
		sprite(hx, hy, hz + 1,
			vx * carry + sx * out, vy * carry + sy * out, vz * carry + up,
			(20 + math.random() * 20) * scale * (size or 1), 60 + 140 * energy, r, g, b)
	end
end

local function queueSplash(e, track, pos, now, z)
	local dt = now - track.time
	if dt <= 0 then return end

	local fall = (track.pos.z - pos.z) / dt
	if fall < CONFIG.splashMin then return end

	pending[e] = { v = math.min(fall / CONFIG.splashSpeed, 1), z = z, seen = {}, left = LEVELS }
	lastActive = now
end

local function trackList(list, seen, now)
	for _, e in ipairs(list) do
		if not seen[e] and IsValid(e) and floats(e) then
			seen[e] = true
			local track = tracked[e]
			local pos, ang = e:GetPos(), e:GetAngles()
			if not track or track.pos ~= pos or track.ang ~= ang then
				local mins, maxs = e:WorldSpaceAABB()
				local wet = surfaceAt((mins.x + maxs.x) * 0.5, (mins.y + maxs.y) * 0.5, mins.z, maxs.z)
				local nextTrack = { pos = pos, ang = ang, time = now, wet = wet }
				if wet and track then
					if track.wet then
						skim(e, track, nextTrack, pos, now, wet, viewEye)
					else
						queueSplash(e, track, pos, now, wet)
					end
				end
				tracked[e] = nextTrack
				if wet or (track and track.wet) then lastActive = now end
			else
				track.foam, track.energy = nil, nil
			end
		end
	end
end

local trackedSeen = {}

local function updateTracked()
	local now = RealTime()
	local seen = trackedSeen
	for e in pairs(seen) do seen[e] = nil end
	trackList(candidates, seen, now)
	trackList(farList, seen, now)

	for e, track in pairs(tracked) do
		if not seen[e] then
			if track.wet then lastActive = now end
			tracked[e] = nil
		end
	end
end

local function inWindow(i, minX, minY, maxX, maxY)
	return maxX >= winX[i] and minX < winX[i] + LEVEL and maxY >= winY[i] and minY < winY[i] + LEVEL
end

local function eachRect(i, X0, Y0, w, h, fn)
	local ox, oy = levelX[i], levelY[i]
	local px, py = X0 % LEVEL, Y0 % LEVEL
	local w1, h1 = math.min(w, LEVEL - px), math.min(h, LEVEL - py)
	fn(ox + px, oy + py, w1, h1, 0, 0)
	if w1 < w then fn(ox, oy + py, w - w1, h1, w1, 0) end
	if h1 < h then fn(ox + px, oy, w1, h - h1, 0, h1) end
	if w1 < w and h1 < h then fn(ox, oy, w - w1, h - h1, w1, h1) end
end

local captureView = { type = "3D", origin = Vector(), angles = Angle(90, 90, 0), znear = 1, zfar = 1, ortho = {} }
local clipNormal = Vector(0, 0, -1)
local shot = {}
local stamped = {}
for i = 1, LEVELS do
	stamped[i] = {}
end

local function captureRect(px, py, w, h, ox, oy)
	local texel = shot.texel
	local hw, hh = w * texel * 0.5, h * texel * 0.5
	captureView.x, captureView.y, captureView.w, captureView.h = px, py, w, h
	local cx, cy, cz = (shot.X0 + ox) * texel + hw, -((shot.Y0 + oy) * texel + hh), shot.top + CAPTURE_LIFT
	local ortho = captureView.ortho
	ortho.left, ortho.right, ortho.top, ortho.bottom = -hw, hw, -hh, hh
	local e, foam = shot.e, shot.foam

	render.SetColorModulation(0, foam, 0)
	for k = 1, shot.sweeps do
		local back = 1 - k / (shot.sweeps + 1)
		captureView.origin:SetUnpacked(cx + shot.dx * back, cy + shot.dy * back, cz)
		cam.Start(captureView)
		e:DrawModel()
		cam.End()
	end

	render.SetColorModulation(1, foam, shot.splash)
	captureView.origin:SetUnpacked(cx, cy, cz)
	cam.Start(captureView)
	e:DrawModel()
	cam.End()
end

local function renderBox(e)
	local lo, hi = e:GetRenderBounds()
	local m11, m12, m13, m14, m21, m22, m23, m24, m31, m32, m33, m34 = e:GetWorldTransformMatrix():Unpack()
	local cx, cy, cz = (lo.x + hi.x) * 0.5, (lo.y + hi.y) * 0.5, (lo.z + hi.z) * 0.5
	local hx, hy, hz = (hi.x - lo.x) * 0.5, (hi.y - lo.y) * 0.5, (hi.z - lo.z) * 0.5
	local wx = m11 * cx + m12 * cy + m13 * cz + m14
	local wy = m21 * cx + m22 * cy + m23 * cz + m24
	local wz = m31 * cx + m32 * cy + m33 * cz + m34
	local ex = math.abs(m11) * hx + math.abs(m12) * hy + math.abs(m13) * hz
	local ey = math.abs(m21) * hx + math.abs(m22) * hy + math.abs(m23) * hz
	local ez = math.abs(m31) * hx + math.abs(m32) * hy + math.abs(m33) * hz

	return wx - ex, wy - ey, wz - ez, wx + ex, wy + ey, wz + ez
end

local function stamp(e, i, foam, splash, minX, minY, minZ, maxX, maxY, maxZ)
	local texel = levelTexel[i]
	local last = stamped[i]
	if i > 1 and math.max(maxX - minX, maxY - minY) < texel then
		last[e] = nil

		return
	end

	local pos = e:GetPos()
	local from = last[e]
	last[e] = pos

	shot.sweeps = 0
	if foam > 0 and from then
		local ox, oy = from.x - pos.x, from.y - pos.y
		local step = math.max(math.min(maxX - minX, maxY - minY) * 0.5, texel * 2)
		local dist = math.sqrt(ox * ox + oy * oy)
		if dist > step and dist < SWEEP_MAX * 2 ^ (i - 1) then
			shot.sweeps = math.min(math.ceil(dist / step) - 1, SWEEP_STEPS)
			shot.dx, shot.dy = -ox, -oy
			minX, maxX = math.min(minX, minX + ox), math.max(maxX, maxX + ox)
			minY, maxY = math.min(minY, minY + oy), math.max(maxY, maxY + oy)
		end
	end

	local X0, Y0 = math.floor(minX / texel) - 1, math.floor(-maxY / texel) - 1
	local w = math.min(math.ceil(maxX / texel) + 1 - X0, LEVEL)
	local h = math.min(math.ceil(-minY / texel) + 1 - Y0, LEVEL)
	if not inWindow(i, X0, Y0, X0 + w, Y0 + h) then return end

	shot.e, shot.foam, shot.splash, shot.X0, shot.Y0, shot.top, shot.texel = e, foam, splash, X0, Y0, maxZ, texel
	captureView.zfar = maxZ - minZ + CAPTURE_LIFT * 2
	eachRect(i, X0, Y0, w, h, captureRect)
end

local due = {}

local function stampAll(e, z, wet, foam, splash)
	local minX, minY, minZ, maxX, maxY, maxZ = renderBox(e)
	render.PushCustomClipPlane(clipNormal, -z)
	for i = 1, LEVELS do
		if due[i] then
			local dig = 0
			if splash and not splash.seen[i] then
				splash.seen[i] = true
				splash.left = splash.left - 1
				dig = splash.v
			end

			if wet or dig > 0 then
				stamp(e, i, foam, dig, minX, minY, minZ, maxX, maxY, maxZ)
			else
				stamped[i][e] = nil
			end
		end
	end
	render.PopCustomClipPlane()
end

local function clearRect(px, py, w, h)
	render.SetViewPort(px, py, w, h)
	render.Clear(0, 0, 0, 0)
end

local digByte = 0

local function digRect(px, py, w, h)
	render.SetViewPort(px, py, w, h)
	render.Clear(1, 0, digByte, 0)
end

local function stampDisc(i, s)
	local texel = levelTexel[i]
	local r = s.r / texel
	local X, Y = math.floor(s.x / texel), math.floor(-s.y / texel)
	digByte = math.floor(s.dig * 255 + 0.5)
	for dy = -math.floor(r), math.floor(r) do
		local half = math.floor(math.sqrt(r * r - dy * dy))
		local x0, y0, w = X - half, Y + dy, 2 * half + 1
		if inWindow(i, x0, y0, x0 + w, y0 + 1) then eachRect(i, x0, y0, w, 1, digRect) end
	end
end

local function stampImpacts()
	for n = #impacts, 1, -1 do
		local s = impacts[n]
		for i = 1, LEVELS do
			if due[i] and not s.seen[i] then
				s.seen[i] = true
				s.left = s.left - 1
				if i == 1 or s.r * 2 >= levelTexel[i] then stampDisc(i, s) end
			end
		end
		if s.left <= 0 then table.remove(impacts, n) end
	end
end

local function drawFootprints()
	tick = tick + 1
	render.PushRenderTarget(forceRT)
	for i = 1, LEVELS do
		due[i] = tick % 2 ^ (i - 1) == 0
		if due[i] then clearRect(levelX[i] - 1, levelY[i] - 1, STRIDE, STRIDE) end
	end
	stampImpacts()
	render.SetViewPort(0, 0, ATLAS, ATLAS)
	render.MaterialOverride(stampMat)
	render.SuppressEngineLighting(true)
	render.OverrideBlend(true, BLEND_ONE, BLEND_ONE, BLENDFUNC_MAX, BLEND_ONE, BLEND_ONE, BLENDFUNC_MAX)
	local clipping = render.EnableClipping(true)
	local ply = LocalPlayer()
	local firstPerson = not ply:ShouldDrawLocalPlayer()
	capturing = true
	for e, track in pairs(tracked) do
		local splash = pending[e]
		local z = track.wet or splash and splash.z
		if z and IsValid(e) then
			local override = e.RenderOverride
			e.RenderOverride = nil
			local ok, err = pcall(stampAll, e, z, track.wet ~= nil, track.foam or 0, splash)
			e.RenderOverride = override
			if not ok then ErrorNoHalt("[wakes] capture: " .. tostring(err) .. "\n") end
		else
			for i = 1, LEVELS do
				stamped[i][e] = nil
			end
		end
	end
	for i = 1, LEVELS do
		for e in pairs(stamped[i]) do
			if not tracked[e] then stamped[i][e] = nil end
		end
	end
	for e, splash in pairs(pending) do
		if splash.left <= 0 or not tracked[e] then pending[e] = nil end
	end
	capturing = false
	for e in pairs(tracked) do
		if IsValid(e) then e:InvalidateBoneCache() end
	end
	if firstPerson then
		cam.Start3D()
		ply:DrawModel()
		cam.End3D()
	end
	render.EnableClipping(clipping)
	render.OverrideBlend(false)
	render.SetColorModulation(1, 1, 1)
	render.SuppressEngineLighting(false)
	render.MaterialOverride()
	render.PopRenderTarget()
end

local function recentreLevel(i, eye)
	local texel, half = levelTexel[i], LEVEL / 2
	local cx = math.floor(eye.x / texel / RECENTRE_STEP + 0.5) * RECENTRE_STEP - half
	local cy = math.floor(-eye.y / texel / RECENTRE_STEP + 0.5) * RECENTRE_STEP - half
	local wx, wy = winX[i], winY[i]
	if cx == wx and cy == wy then return false end

	for _, rt in ipairs({ stateRTs[1], stateRTs[2], forceRT }) do
		render.PushRenderTarget(rt)
		render.OverrideAlphaWriteEnable(true, true)
		if not wx or math.abs(cx - wx) >= LEVEL or math.abs(cy - wy) >= LEVEL then
			clearRect(levelX[i] - 1, levelY[i] - 1, STRIDE, STRIDE)
		else
			local dx, dy = cx - wx, cy - wy
			if dx > 0 then
				eachRect(i, wx + LEVEL, cy, dx, LEVEL, clearRect)
			elseif dx < 0 then
				eachRect(i, cx, cy, -dx, LEVEL, clearRect)
			end
			if dy > 0 then
				eachRect(i, cx, wy + LEVEL, LEVEL, dy, clearRect)
			elseif dy < 0 then
				eachRect(i, cx, cy, LEVEL, -dy, clearRect)
			end
		end
		render.SetViewPort(0, 0, ATLAS, ATLAS)
		render.OverrideAlphaWriteEnable(false)
		render.PopRenderTarget()
	end
	winX[i], winY[i] = cx, cy

	return true
end

local function recentre(eye)
	eyeX, eyeY = eye.x, eye.y
	viewEye:Set(eye)
	if recentreLevel(1, eye) then surfaces = {} end
	for i = 2, LEVELS do
		recentreLevel(i, eye)
	end
end

local function step()
	local now = RealTime()
	if now - lastActive > SLEEP then
		simTime = now

		return
	end

	local steps = math.floor((now - simTime) * RATE)
	if steps <= 0 then return end

	if steps >= MAX_STEPS then
		steps = MAX_STEPS
		simTime = now
	else
		simTime = simTime + steps / RATE
	end

	drawFootprints()
	for _, mat in ipairs(simMats) do
		setConstant(mat, "$c0", winX[1], winY[1], winX[2], winY[2])
		setConstant(mat, "$c1", winX[3], winY[3], winX[4], winY[4])
		setConstant(mat, "$c2", CONFIG.speed, CONFIG.damping, CONFIG.depth, CONFIG.foamDecay)
		setConstant(mat, "$c3", CONFIG.splash, 0, 0, 0)
	end
	for _ = 1, steps do
		local src = cur
		cur = 3 - cur
		render.PushRenderTarget(stateRTs[cur])
		render.OverrideAlphaWriteEnable(true, true)
		render.OverrideBlend(true, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD)
		render.SetMaterial(simMats[src])
		shaderpack.DrawScreenQuad()
		render.OverrideBlend(false)
		render.OverrideAlphaWriteEnable(false)
		render.PopRenderTarget()
	end
end

local loudest, targets = {}, {}

local function updateSounds(eye, tracks, sounds, gain)
	for i = #loudest, 1, -1 do
		loudest[i] = nil
	end
	for e, track in pairs(tracks) do
		if track.energy then loudest[#loudest + 1] = e end
	end
	if #loudest > SOUND_MAX then
		table.sort(loudest, function(a, b) return a:GetPos():DistToSqr(eye) < b:GetPos():DistToSqr(eye) end)
	end

	table.Empty(targets)
	for i = 1, math.min(#loudest, SOUND_MAX) do
		local track = tracks[loudest[i]]
		targets[loudest[i]] = track.energy * math.Clamp(track.scale, 0.4, 1) * (gain or 1)
	end

	local fade = SOUND_FADE * RealFrameTime()
	for e, target in pairs(targets) do
		if not sounds[e] then
			local patch = CreateSound(e, SKIM_SOUNDS[e:EntIndex() % #SKIM_SOUNDS + 1])
			patch:SetSoundLevel(SOUND_LEVEL)
			patch:PlayEx(0, 100)
			sounds[e] = { patch = patch, volume = 0 }
		end
	end

	for e, s in pairs(sounds) do
		local target = IsValid(e) and targets[e] or 0
		s.volume = math.Approach(s.volume, target, fade)
		if s.volume <= 0 and target <= 0 then
			s.patch:Stop()
			sounds[e] = nil
		else
			local track = tracks[e]
			local energy = track and track.energy or 0
			local scale = track and track.scale or 1
			s.patch:ChangeVolume(s.volume)
			s.patch:ChangePitch(math.Clamp(90 + 30 * energy - 12 * (scale - 1), 70, 130))
		end
	end
end

local function stopSounds(sounds)
	for e, s in pairs(sounds) do
		s.patch:Stop()
		sounds[e] = nil
	end
end

local function update()
	local eye = EyePos()
	recentre(eye)
	findCandidates(eye)
	sweepFar(eye)
	updateTracked()
	updateSounds(eye, tracked, sounds)
	step()
end

function wakes.Start()
	if simMats then return true end

	for i = 1, 2 do
		local rt = GetRenderTargetEx("borealis_wakes" .. i .. "_" .. ATLAS, ATLAS, ATLAS, RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_NONE, 0, 0, IMAGE_FORMAT_RGBA16161616F)
		if not shaderpack.UsableRT(rt, ATLAS) then
			stateRTs = {}

			return false
		end
		stateRTs[i] = rt
	end

	forceRT = GetRenderTargetEx("borealis_wakes_force_" .. ATLAS, ATLAS, ATLAS, RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_NONE, 0, 0, IMAGE_FORMAT_RGBA8888)
	if not shaderpack.UsableRT(forceRT, ATLAS) then
		stateRTs, forceRT = {}, nil

		return false
	end

	for _, rt in ipairs({ stateRTs[1], stateRTs[2], forceRT }) do
		render.PushRenderTarget(rt)
		render.OverrideAlphaWriteEnable(true, true)
		render.Clear(0, 0, 0, 0)
		render.OverrideAlphaWriteEnable(false)
		render.PopRenderTarget()
	end

	stampMat = CreateMaterial("borealis_wakes_stamp_" .. os.time(), "UnlitGeneric", {
		["$basetexture"] = "color/white",
		["$model"] = 1,
		["$nocull"] = 1,
		["$ignorez"] = 1,
	})

	simMats = {}
	for i, rt in ipairs(stateRTs) do
		simMats[i] = CreateShaderMaterial("borealis_wakes_sim" .. i .. "_" .. os.time(), {
			["$pixshader"] = SIM_PS,
			["$vertexshader"] = "borealis_passthrough_vs30",
			["$basetexture"] = rt:GetName(),
			["$texture1"] = forceRT:GetName(),
			["$linearread_basetexture"] = 1,
			["$linearread_texture1"] = 1,
			["$linearwrite"] = 1,
			["$alpha_blend"] = 0,
			["$c0_x"] = 0, ["$c0_y"] = 0, ["$c0_z"] = 0, ["$c0_w"] = 0,
			["$c1_x"] = 0, ["$c1_y"] = 0, ["$c1_z"] = 0, ["$c1_w"] = 0,
			["$c2_x"] = 0, ["$c2_y"] = 0, ["$c2_z"] = 0, ["$c2_w"] = 0,
			["$c3_x"] = 0, ["$c3_y"] = 0, ["$c3_z"] = 0, ["$c3_w"] = 0,
		})
		simMats[i]:SetTexture("$basetexture", rt)
		simMats[i]:SetTexture("$texture1", forceRT)
	end

	cur, winX, winY, eyeX, eyeY, nextCandidates, tick = 1, {}, {}, nil, nil, 0, 0
	simTime, lastActive = RealTime(), -math.huge
	tracked, pending, surfaces, candidates, impacts = {}, {}, {}, {}, {}
	farList, farNext, sweepList = {}, {}, nil
	hook.Add("OnEntityCreated", "borealis_wakes", function() nextCandidates = 0 end)
	hook.Add("PreRender", "borealis_wakes", update)
	hook.Add("ShouldDrawLocalPlayer", "borealis_wakes", function()
		if capturing then return true end
	end)

	return true
end

function wakes.Stop()
	hook.Remove("PreRender", "borealis_wakes")
	hook.Remove("ShouldDrawLocalPlayer", "borealis_wakes")
	hook.Remove("OnEntityCreated", "borealis_wakes")
	if IsValid(emitter) then emitter:Finish() end
	stateRTs, forceRT, simMats, winX, winY, eyeX, eyeY, emitter = {}, nil, nil, {}, {}, nil, nil, nil
	stopSounds(sounds)
	tracked, pending, surfaces, candidates, impacts = {}, {}, {}, {}, {}
	farList, farNext, sweepList = {}, {}, nil
	for i = 1, LEVELS do
		table.Empty(stamped[i])
	end
end

function wakes.Impact(pos, size)
	if not simMats or size <= 0 then return end

	impacts[#impacts + 1] = { x = pos.x, y = pos.y, r = size * CONFIG.bulletRadius, dig = math.min(size * CONFIG.bulletDig, 1), left = LEVELS, seen = {} }
	lastActive = RealTime()
end

net.Receive(BULLET_NET, function()
	wakes.Impact(net.ReadVector(), net.ReadUInt(SPLASH_BITS))
end)

hook.Add("PostEntityFireBullets", "borealis_wakes", function(ent, data)
	if ent ~= LocalPlayer() or not IsFirstTimePredicted() then return end

	local pos = waterEntry(data.Trace)
	if pos then wakes.Impact(pos, splashSize(data.AmmoType)) end
end)

wakes.Floats = floats
wakes.Skim = skim
wakes.SkimMin = CONFIG.skimMin
wakes.SkimSounds = updateSounds
wakes.StopSkimSounds = stopSounds

function wakes.Texture()
	if not simMats or not eyeX then return end

	return stateRTs[cur], eyeX, eyeY
end
