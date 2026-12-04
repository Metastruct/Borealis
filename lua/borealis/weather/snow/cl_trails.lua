local snow = shaderpack.snow
local shared = shaderpack.trails
local trails = snow.trails or {}
snow.trails = trails

local REFILL_TIME, SNOWFALL_TIME = 1200, 120
local MELT_REFILL_TIME = 90
local SKY_CELL = 16

local cellKey = snow.CellKey

local function reachesSky(x, y, z, rays)
	local key = cellKey(x, y, z, SKY_CELL)
	local open = rays[key]
	if open == nil then
		local solid
		open, solid = snow.SeesSky(x, y, z)
		if solid then return false end

		rays[key] = open
	end

	return open
end

local function snowfall()
	return (tod and tod.snow and tod.snow.amount or 0) / SNOWFALL_TIME
end

local user = {
	channel = 1,
	slices = { snow.DEPTH },
	recover = function()
		return 1 / REFILL_TIME + snowfall()
	end,
	accept = function(_, x, y, ground, cache)
		return reachesSky(x, y, ground + snow.RAY_HEIGHT, cache)
	end,
}

local meltUser = {
	channel = 3,
	slices = { snow.DEPTH },
	recover = function()
		return 1 / MELT_REFILL_TIME + snowfall()
	end,
	accept = function() return false end,
}

function trails.Texture()
	return shared.Texture()
end

function trails.Centre()
	return shared.Centre()
end

function trails.Start()
	return shared.Use("snow", user) and shared.Use("snowmelt", meltUser)
end

function trails.Stamp(x, y, radius, depth, shape)
	shared.Stamp("snow", x, y, radius, depth, shape)
end

function trails.Melt(x, y, radius, amount, shape)
	shared.Stamp("snowmelt", x, y, radius, amount, shape)
end

function trails.Shape()
	return shared.Shape()
end

function trails.Stop()
	shared.Use("snowmelt", nil)
	shared.Use("snow", nil)
end
