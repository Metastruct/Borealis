local snow = shaderpack.snow

local FIRE_SIZE = "borealis_fire_size"
local SCAN_INTERVAL = 1

if SERVER then
	local function size(fire)
		local heat = tonumber(fire:GetInternalVariable("m_flHeatLevel")) or 0
		local max = tonumber(fire:GetInternalVariable("m_flMaxHeat")) or 0
		if heat <= 0 or max <= 0 or not fire:GetInternalVariable("m_bEnabled") then return 0 end

		return (tonumber(fire:GetInternalVariable("m_flFireSize")) or 0) * math.min(heat / max, 1)
	end

	timer.Create("borealis_snow_fires", SCAN_INTERVAL, 0, function()
		if shaderpack.Season() ~= "winter" then return end

		for _, fire in ipairs(ents.FindByClass("env_fire")) do
			local s = math.floor(size(fire))
			if fire:GetNW2Float(FIRE_SIZE, 0) ~= s then
				fire:SetNW2Float(FIRE_SIZE, s)
			end
		end
	end)

	return
end

local fires = snow.fires or {}
snow.fires = fires

local GROW_TIME = 5
local START_SIZE = 0.35
local RADIUS_EASE = 1.5
local RADIUS_SETTLED = 1
local GROWING_INTERVAL, FULL_INTERVAL = 0.05, 1
local VFIRE_SCALE = 0.75
local BURNING_SCALE = 1.2
local FIRE_SIZE_SCALE = 0.75
local SHAPE_SPREAD = 1.3
local MIN_RADIUS = 8
local MAX_RADIUS = 400
local MIN_NZ = 0.5

local groundRes = {}
local groundTrace = { mask = MASK_SOLID_BRUSHONLY, start = Vector(), endpos = Vector(), output = groundRes }
local base = Vector()

local function heatOf(ent)
	if ent:GetClass() == "vfire" then
		base:Set(ent:GetPos())

		return (vFireBaseRadius and vFireBaseRadius(ent:GetFireState()) or MIN_RADIUS) * VFIRE_SCALE
	end

	local size = ent:GetNW2Float(FIRE_SIZE, 0)
	if size > 0 then
		base:Set(ent:GetPos())

		return size * FIRE_SIZE_SCALE
	end

	if vFireIsVFireEnt and vFireIsVFireEnt(ent) then return end

	if ent:IsOnFire() and not (vFireInstalled and next(vFireGetFires(ent))) then
		local mins, maxs = ent:WorldSpaceAABB()
		base:SetUnpacked((mins.x + maxs.x) * 0.5, (mins.y + maxs.y) * 0.5, mins.z)

		return ent:BoundingRadius() * BURNING_SCALE
	end
end

local function track(ent)
	if IsValid(ent) and not fires[ent] then
		fires[ent] = { heat = 0, last = RealTime(), next = 0, shape = snow.trails.Shape() }
	end
end

local function melt(radius, progress, shape)
	radius = math.min(radius * SHAPE_SPREAD, MAX_RADIUS) * (START_SIZE + (1 - START_SIZE) * progress)
	groundTrace.start:SetUnpacked(base.x, base.y, base.z + 8)
	groundTrace.endpos:SetUnpacked(base.x, base.y, base.z - radius)
	util.TraceLine(groundTrace)
	if not groundRes.Hit or groundRes.StartSolid or groundRes.HitNormal.z < MIN_NZ then return end

	local ground = groundRes.HitPos
	if not snow.footsteps.OnSnow(ground) then return end

	local r = radius * (1 - math.Clamp((base.z - ground.z) / radius, 0, 1))
	if r < MIN_RADIUS then return end

	snow.trails.Melt(ground.x, ground.y, r, progress, shape)
end

local function update(ent, state, now, running)
	local target = not ent:IsDormant() and heatOf(ent)
	if not target then
		fires[ent] = nil

		return
	end

	local dt = now - state.last
	state.heat = state.heat + dt
	state.last = now
	state.radius = state.radius and state.radius + (target - state.radius) * (1 - math.exp(-dt / RADIUS_EASE)) or target
	if not running or now < state.next then return end

	local t = math.min(state.heat / GROW_TIME, 1)
	local settled = math.abs(target - state.radius) < RADIUS_SETTLED
	state.next = now + ((t < 1 or not settled) and GROWING_INTERVAL or FULL_INTERVAL)
	melt(state.radius, t * t * (3 - 2 * t), state.shape)
end

local function scan()
	for _, ent in ents.Iterator() do
		if not fires[ent] and not ent:IsDormant() and heatOf(ent) then
			track(ent)
		end
	end
end

local nextScan = 0

hook.Add("Think", "borealis_snow_fires", function()
	local now = RealTime()
	if now >= nextScan then
		nextScan = now + SCAN_INTERVAL
		if shaderpack.Season() == "winter" then scan() end
	end

	if not next(fires) then return end

	local running = snow.Running()
	for ent, state in pairs(fires) do
		if IsValid(ent) then
			update(ent, state, now, running)
		else
			fires[ent] = nil
		end
	end
end)

hook.Add("vFireCreated", "borealis_snow_fires", track)

hook.Add("vFireRemoved", "borealis_snow_fires", function(fire)
	fires[fire] = nil
end)
