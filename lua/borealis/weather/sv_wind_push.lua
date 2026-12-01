local wind = shaderpack.wind
local ENABLED = CreateConVar("sv_borealis_wind_push", "1", bit.bor(FCVAR_REPLICATED, FCVAR_ARCHIVE, FCVAR_NOTIFY), "0 stops storm wind from pushing unfrozen props and vehicles outside")

local CALM, FULL = 0.9, 1.5
local WIND_SPEED = 25
local AIR = 0.6
local METRE = 0.01905
local GUST_SWING = 0.35
local GUST_PERIOD_A, GUST_PERIOD_B = 5.3, 3.1
local SHELTER_RANGE = 512
local SKY_RANGE = 32768
local SWEEP_PER_TICK = 16
local PUSH_PER_TICK = 16
local MAX_DT = 0.5
local REST_ACCEL = 480
local MOVING = 20
local TAU = math.pi * 2

local push = {}
shaderpack.windpush = push

function push.Force()
	if not ENABLED:GetBool() then return 0 end

	local s = wind.Strength()
	if s <= CALM then return 0 end

	local t = CurTime()
	local gust = 1 + GUST_SWING * (math.sin(t / GUST_PERIOD_A * TAU) + math.sin(t / GUST_PERIOD_B * TAU)) * 0.5

	return math.min((s * s - CALM * CALM) / (FULL * FULL - CALM * CALM), 1) * gust
end

local shelterTrace = { mask = MASK_SOLID_BRUSHONLY, start = Vector(), endpos = Vector(), output = {} }

local function open(x, y, z)
	shelterTrace.endpos:SetUnpacked(x, y, z)
	util.TraceLine(shelterTrace)
	local hit = shelterTrace.output

	return not hit.StartSolid and (not hit.Hit or hit.HitSky)
end

function push.Outside(pos)
	shelterTrace.start:Set(pos)

	return open(pos.x, pos.y, pos.z + SKY_RANGE) and open(pos.x - wind.X * SHELTER_RANGE, pos.y - wind.Y * SHELTER_RANGE, pos.z)
end

local tracked, order, active, pending = {}, {}, {}, {}
local sweepAt, pushAt = 1, 1
local across = Vector(-wind.Y, wind.X, 0)
local up = Vector(0, 0, 1)
local direction = Vector(wind.X, wind.Y, 0)

local function consider(ent)
	if tracked[ent] or not IsValid(ent) or ent:IsPlayer() or ent:IsRagdoll() or ent:GetMoveType() ~= MOVETYPE_VPHYSICS then return end

	tracked[ent] = { last = CurTime() }
	order[#order + 1] = ent
end

local function extent(f, r, u, axis, hx, hy, hz)
	return math.abs(f:Dot(axis)) * hx + math.abs(r:Dot(axis)) * hy + math.abs(u:Dot(axis)) * hz
end

local function classify(ent, state)
	state.accel = nil
	if ent:GetMoveType() ~= MOVETYPE_VPHYSICS or IsValid(ent:GetParent()) or ent:GetPhysicsObjectCount() ~= 1 then return end

	local phys = ent:GetPhysicsObjectNum(0)
	if not IsValid(phys) or not phys:IsMotionEnabled() or not push.Outside(ent:WorldSpaceCenter()) then return end

	local mins, maxs = phys:GetAABB()
	if not mins then mins, maxs = ent:GetCollisionBounds() end
	local hx, hy, hz = (maxs.x - mins.x) * 0.5, (maxs.y - mins.y) * 0.5, (maxs.z - mins.z) * 0.5
	local ang = phys:GetAngles()
	local f, r, u = ang:Forward(), ang:Right(), ang:Up()
	local area = 4 * extent(f, r, u, across, hx, hy, hz) * extent(f, r, u, up, hx, hy, hz)
	state.accel = AIR * area * METRE * WIND_SPEED * WIND_SPEED / phys:GetMass()

	if not state.active then
		state.active = true
		state.last = CurTime()
		active[#active + 1] = ent
	end
end

local function pushEntity(ent, state, force, now)
	local dt = math.min(now - state.last, MAX_DT)
	state.last = now
	if dt <= 0 or ent:IsPlayerHolding() or ent:WaterLevel() > 0 or ent:GetPhysicsObjectCount() ~= 1 then return end

	local phys = ent:GetPhysicsObjectNum(0)
	local a = state.accel * force
	if a >= REST_ACCEL or phys:GetVelocity():LengthSqr() > MOVING * MOVING then
		phys:AddVelocity(direction * (a * dt))
	end
end

hook.Add("OnEntityCreated", "borealis_wind_push", function(ent)
	pending[#pending + 1] = ent
end)

hook.Add("Tick", "borealis_wind_push", function()
	for i = #pending, 1, -1 do
		consider(pending[i])
		pending[i] = nil
	end

	local force = push.Force()
	if force <= 0 then return end

	for _ = 1, math.min(SWEEP_PER_TICK, #order) do
		if sweepAt > #order then sweepAt = 1 end

		local ent = order[sweepAt]
		if IsValid(ent) then
			classify(ent, tracked[ent])
			sweepAt = sweepAt + 1
		else
			tracked[ent] = nil
			order[sweepAt] = order[#order]
			order[#order] = nil
		end
	end

	local now = CurTime()
	for _ = 1, math.min(PUSH_PER_TICK, #active) do
		if pushAt > #active then pushAt = 1 end

		local ent = active[pushAt]
		local state = tracked[ent]
		if IsValid(ent) and state and state.accel then
			pushEntity(ent, state, force, now)
			pushAt = pushAt + 1
		else
			if state then state.active = nil end
			active[pushAt] = active[#active]
			active[#active] = nil
		end
	end
end)

for _, ent in ents.Iterator() do
	consider(ent)
end
