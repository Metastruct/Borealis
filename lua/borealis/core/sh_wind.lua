local wind = shaderpack.wind or {}
shaderpack.wind = wind

local HEADING = math.rad(20)
local BREEZE_BASE, BREEZE_SWING = 0.3, 0.15
local BREEZE_PERIOD_A, BREEZE_PERIOD_B = 340, 530
local RAIN_STRENGTH = { 0.5, 1.5 }
local SNOW_STRENGTH = { 0.5, 1.5 }
local FOG_CALM = 0.7
local EASE = 0.2
local TAU = math.pi * 2

wind.HEADING = HEADING
wind.X, wind.Y = math.cos(HEADING), math.sin(HEADING)
wind.push_cvar = CreateConVar("sv_borealis_wind_push", "1", bit.bor(FCVAR_REPLICATED, FCVAR_ARCHIVE, FCVAR_NOTIFY), "0 stops storm wind from pushing unfrozen props and vehicles outside")

local function amount(name)
	return tod and tod.GetWeather and tod.GetWeather(name) or 0
end

local function pull(name, range)
	local strength = tod and tod.GetWeatherStrength and tod.GetWeatherStrength(name, tod.GetWeatherIntensity(name)) or 1

	return Lerp(strength, range[1], range[2])
end

local function target()
	local t = os.time()
	local s = BREEZE_BASE + BREEZE_SWING * (math.sin(t / BREEZE_PERIOD_A * TAU) + math.sin(t / BREEZE_PERIOD_B * TAU)) * 0.5
	s = Lerp(amount("rain"), s, pull("rain", RAIN_STRENGTH))
	s = Lerp(amount("snow"), s, pull("snow", SNOW_STRENGTH))

	return s * (1 - FOG_CALM * amount("fog"))
end

local strength

local function advance(dt)
	local goal = target()
	strength = strength and strength + (goal - strength) * math.min(1, dt * EASE) or goal
end

if CLIENT then
	local updatedFrame = -1

	function wind.Strength()
		local frame = FrameNumber()
		if frame ~= updatedFrame then
			updatedFrame = frame
			advance(RealFrameTime())
		end

		return strength
	end
else
	hook.Add("Tick", "borealis_wind", function()
		advance(engine.TickInterval())
	end)

	function wind.Strength()
		if not strength then advance(0) end

		return strength
	end
end
