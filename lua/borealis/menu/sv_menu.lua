local TAG = "borealis_menu"

util.AddNetworkString(TAG)

shaderpack.AddResources({ "borealis_menu_ps30" })
resource.AddFile("resource/fonts/ninecircles.ttf")
resource.AddFile("resource/fonts/audiowide.ttf")
resource.AddFile("resource/fonts/vt323.ttf")
resource.AddFile("materials/shaderpack/menu/icon64.png")
resource.AddFile("materials/shaderpack/menu/metastruct.png")
resource.AddFile("materials/shaderpack/menu/facepunch.png")
resource.AddFile("sound/borealis/menu/click.wav")
resource.AddFile("sound/borealis/menu/power_on.wav")
resource.AddFile("sound/borealis/menu/power_on_short.wav")
resource.AddFile("sound/borealis/menu/power_off.wav")
resource.AddFile("sound/borealis/menu/tab.wav")
resource.AddFile("sound/borealis/menu/detent.wav")
resource.AddFile("sound/borealis/menu/release.wav")

local SEASONS = { [""] = true, summer = true, autumn = true, winter = true }
local SERVER_TOGGLES = { sv_tod_enabled = true, sv_borealis_wind_push = true, sv_borealis_ice = true, sv_borealis_ice_slippery = true, sv_borealis_ice_breakable = true }

local ACTIONS = {
	time = function(arg, reason)
		local hour = tonumber(arg)
		if hour then
			if hour < 0 or hour > 24 then return end
		elseif arg ~= "realtime" and arg ~= "demo" then
			return
		end

		tod.SetTime(arg, reason)
	end,
	daylength = function(arg, reason)
		local hours = tonumber(arg)
		if hours then tod.SetDayLength(hours, reason) end
	end,
	toggle = function(arg, reason)
		local name, value = arg:match("^(%S+) ([01])$")
		local convar = SERVER_TOGGLES[name] and GetConVar(name)
		if not convar then return end

		print(string.format("%s %s: %s", name, value, reason))
		convar:SetBool(value == "1")
	end,
	refreeze = function(arg, reason)
		local seconds = tonumber(arg)
		local convar = GetConVar("sv_borealis_ice_refreeze")
		if not seconds or not convar then return end

		seconds = math.Clamp(math.Round(seconds), 0, 86400)
		print(string.format("sv_borealis_ice_refreeze %d: %s", seconds, reason))
		convar:SetInt(seconds)
	end,
	breakrate = function(arg, reason)
		local rate = tonumber(arg)
		local convar = GetConVar("sv_borealis_ice_break_rate")
		if not rate or not convar then return end

		rate = math.Clamp(math.Round(rate), 0, 1000)
		print(string.format("sv_borealis_ice_break_rate %d: %s", rate, reason))
		convar:SetInt(rate)
	end,
	weather = function(arg, reason)
		local name, intensity = arg:match("^(%S*)%s*(%S*)$")
		if not name then return end

		tod.ForceWeather(name, reason, tonumber(intensity))
	end,
	season = function(arg)
		if SEASONS[arg] then tod.ForceSeason(arg) end
	end,
	season_reload = function(arg, reason)
		if not SEASONS[arg] or not tod.ForceSeason(arg) then return end

		local season = tod.GetSeason()
		if season == tod.loaded_season then return end

		local map = game.GetMap()
		print(string.format("season %s -> %s, reloading %s: %s", tod.loaded_season, season, map, reason))
		timer.Simple(1, function()
			RunConsoleCommand("changelevel", map)
		end)
	end,
}

net.Receive(TAG, function(_, ply)
	if not IsValid(ply) then return end

	local name, arg = net.ReadString(), net.ReadString()
	if name == "open" then
		ply.BorealisMenuOpen = arg ~= "" or nil
		return
	end

	local action = ACTIONS[name]
	if not action or not ply:IsAdmin() or not tod then return end

	action(arg, string.format("borealis menu by %s (%s)", ply:Nick(), ply:SteamID()))
end)
