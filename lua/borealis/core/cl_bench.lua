local procsky = shaderpack.procsky
local TAG = "borealis_shaderpack_bench"
local VIEWS = { { "horizon", 0 }, { "up", -30 } }
local PHASES = { { "settle", 30 }, { "frame", 30 }, { "effects", 31 } }
local BLOCK_FRAMES = 91
local GENERAL = { "borealis_procsky", "borealis_clouds", "cl_draw_skyterrain", "borealis_sunshafts", "borealis_water", "borealis_grass", "borealis_seagrass", "borealis_kelp", "borealis_vclouds", "borealis_ssao", "borealis_leaves", "borealis_lava", "borealis_grade" }
local LISTS = {
	GENERAL,
	{ "borealis_precipitations", "borealis_fog", "borealis_wetness" },
	{ "borealis_snow" },
	{ "borealis_nightsky", "borealis_auroras" },
}
local SERVER_SETTINGS = { "sv_tod_day_length", "sv_borealis_wind_push", "sv_borealis_ice", "sv_borealis_ice_slippery" }
local VIDEO = { "mat_picmip", "r_rootlod", "mat_forceaniso", "r_waterforceexpensive", "r_3dsky" }
local WORKSHOP_ID = "3844712248"

local EVENTS = {
	Think = false,
	Tick = false,
	SetupWorldFog = false,
	SetupSkyboxFog = false,
	PreRender = true,
	PostRender = true,
	RenderScene = true,
	PreDrawSkyBox = true,
	PostDraw2DSkyBox = true,
	PreDrawOpaqueRenderables = true,
	PostDrawOpaqueRenderables = true,
	PreDrawTranslucentRenderables = true,
	PostDrawTranslucentRenderables = true,
	PreDrawViewModels = true,
	PreDrawViewModel = true,
	RenderScreenspaceEffects = true,
	PostDrawEffects = true,
}

local FILES = {
	["borealis/sky/sh_sky"] = "borealis_procsky",
	["borealis/sky/sh_cheap_clouds"] = "borealis_clouds",
	["borealis/sky/sh_vclouds"] = "borealis_vclouds",
	["borealis/sky/sh_vcloud_shadows"] = "shadows",
	["borealis/sky/sh_aurora"] = "borealis_auroras",
	["borealis/sky/sh_sunshafts"] = "borealis_sunshafts",
	["borealis/liquids/sh_water"] = "borealis_water",
	["borealis/liquids/sh_wakes"] = "borealis_water",
	["borealis/liquids/sh_lava"] = "borealis_lava",
	["borealis/liquids/sh_lava_splash"] = "borealis_lava",
	["borealis/liquids/sh_ice"] = "ice",
	["borealis/liquids/sh_ice_breaks"] = "ice",
	["borealis/foliage/sh_grass"] = "borealis_grass",
	["borealis/foliage/sh_seagrass"] = "borealis_seagrass",
	["borealis/foliage/sh_kelp"] = "borealis_kelp",
	["borealis/foliage/sh_leaves"] = "borealis_leaves",
	["borealis/weather/sh_precipitations"] = "borealis_precipitations",
	["borealis/weather/sh_fog"] = "borealis_fog",
	["borealis/weather/sh_wetness"] = "borealis_wetness",
	["borealis/weather/sh_drips"] = "borealis_drips",
	["borealis/weather/snow/cl_icicles"] = "borealis_icicles",
	["borealis/weather/snow/cl_powder"] = "borealis_snow_powder",
	["borealis/weather/snow/cl_breath"] = "borealis_breath",
	["borealis/lighting/sh_ssao"] = "borealis_ssao",
	["borealis/lighting/sh_grade"] = "grade",
	["borealis/core/sh_depthslices"] = "slices",
	["borealis/core/cl_depth_hacks"] = "depth",
	["borealis/core/sh_skybox3d"] = "borealis_skybox3d",
}

local NAMES = {
	shadows = "Cloud shadows",
	ice = "Ice",
	grade = "Grading and sharpening",
	slices = "Depth slices",
	depth = "Depth fixes",
	shared = "Shared work",
	tod = "Day and night cycle",
}

local bench = shaderpack.bench or {}
shaderpack.bench = bench
bench.VIEWS = VIEWS

local function publish(state, message)
	bench.state = state
	bench.message = message
	hook.Run("BorealisBench", state)
end

local function labels()
	return shaderpack.menu and shaderpack.menu.labels or {}
end

local function rowName(key)
	return NAMES[key] or labels()[key] or key
end

local function rowKey(fn, name)
	local src = debug.getinfo(fn, "S").source
	local path = src:match("lua/(borealis/[%w_/]+)%.lua$") or src:match("lua/(tod/[%w_]+)%.lua$") or src:match("lua/(autorun/tod)%.lua$")
	if not path or path == "borealis/core/cl_bench" or path:find("^borealis/menu/") then return end

	if path == "borealis/sky/sh_aurora" and isstring(name) and name:find("nightsky", 1, true) then return "borealis_nightsky" end
	if FILES[path] then return FILES[path] end
	if isstring(name) and labels()[name] then return name end
	if path:find("^borealis/weather/snow/") then return "borealis_snow" end
	if path:find("tod", 1, true) and not path:find("^borealis/") then return "tod" end

	return "shared"
end

local syncRT
local function sync()
	render.PushRenderTarget(syncRT)
	render.CapturePixels()
	render.ReadPixel(0, 0)
	render.PopRenderTarget()
end

local timing, depth, calib = false, 0, 0
local children, rows, errored = {}, {}, {}
local wrappers = setmetatable({}, { __mode = "k" })
local restores = {}

local function leave(key, synced, t0, ok, ...)
	if synced then sync() end
	local window = SysTime() - t0
	local overhead = synced and calib or 0
	rows[key] = (rows[key] or 0) + window - children[depth] - overhead
	depth = depth - 1
	if depth > 0 then children[depth] = children[depth] + window + overhead end

	if not ok then
		if not errored[key] then
			errored[key] = true
			ErrorNoHalt(TAG .. ": " .. tostring((...)) .. "\n")
		end
		return
	end

	return ...
end

local function timed(key, synced, fn, ...)
	if synced then sync() end
	depth = depth + 1
	children[depth] = 0

	return leave(key, synced, SysTime(), pcall(fn, ...))
end

local function wrap(key, synced, fn)
	local function wrapper(...)
		if not timing then return fn(...) end

		return timed(key, synced, fn, ...)
	end
	wrappers[wrapper] = fn

	return wrapper
end

local function wrapHooks()
	local all = hook.GetTable()
	for event, synced in pairs(EVENTS) do
		local pending = {}
		for name, fn in pairs(all[event] or {}) do
			if isstring(name) and not wrappers[fn] then
				local key = rowKey(fn, name)
				if key then pending[name] = wrap(key, synced, fn) end
			end
		end

		for name, wrapper in pairs(pending) do
			local original = wrappers[wrapper]
			hook.Add(event, name, wrapper)
			restores[#restores + 1] = function()
				local now = hook.GetTable()[event]
				if now and now[name] == wrapper then hook.Add(event, name, original) end
			end
		end
	end
end

local function wrapField(t, field, key)
	local fn = t[field]
	if not isfunction(fn) or wrappers[fn] then return end

	key = key or rowKey(fn)
	if not key then return end

	local wrapper = wrap(key, true, fn)
	t[field] = wrapper
	restores[#restores + 1] = function()
		if t[field] == wrapper then t[field] = fn end
	end
end

local function wrapComposite(depthslices)
	local composite = depthslices.Composite
	if not composite or wrappers[composite] then return end

	local function wrapper(...)
		if timing then depthslices.Capture() end

		return composite(...)
	end
	wrappers[wrapper] = composite
	depthslices.Composite = wrapper
	restores[#restores + 1] = function()
		if depthslices.Composite == wrapper then depthslices.Composite = composite end
	end
end

local function wrapAll()
	wrapHooks()

	if skyboxer and skyboxer.hooks then
		for _, entry in ipairs(skyboxer.hooks) do
			local fn = entry[1]
			if isfunction(fn) and not wrappers[fn] then
				local key = rowKey(fn, entry[2])
				if key then wrapField(entry, 1, key) end
			end
		end
	end

	local depthslices = shaderpack.depthslices
	if depthslices then
		for _, effect in ipairs(depthslices.effects) do
			if isfunction(effect.draw) and not wrappers[effect.draw] then
				local key = rowKey(effect.draw, effect.name)
				if key then wrapField(effect, "draw", key) end
			end
		end

		wrapField(depthslices, "Capture", "slices")
		wrapComposite(depthslices)
	end

	if GAMEMODE then wrapField(GAMEMODE, "RenderScreenspaceEffects") end
end

local function unwrapAll()
	timing = false
	depth = 0
	for i = #restores, 1, -1 do
		restores[i]()
	end
	restores = {}
end

local function median(t)
	table.sort(t)

	return t[math.ceil(#t / 2)] or 0
end

local function calibrate()
	local samples = {}
	sync()
	for i = 1, 15 do
		local t0 = SysTime()
		sync()
		samples[i] = SysTime() - t0
	end

	return median(samples)
end

local function conditions()
	if not tod or not tod.Enabled() then
		return { { name = "as is" } }
	end

	local falls = {}
	if tod.weathers.rain then falls[#falls + 1] = "rain" end
	if tod.weathers.snow then falls[#falls + 1] = "snow" end

	local list = { { name = "day", weather = "clear", cycle = 0.5 } }
	for _, fall in ipairs(falls) do
		list[#list + 1] = { name = "day " .. fall, weather = fall, cycle = 0.5 }
	end
	list[#list + 1] = { name = "night", weather = "clear", cycle = 0 }
	for _, fall in ipairs(falls) do
		list[#list + 1] = { name = "night " .. fall, weather = fall, cycle = 0 }
	end

	return list
end

local function short(name)
	return (name:gsub("^borealis_", ""):gsub("^cl_draw_", ""))
end

local function changed(name)
	local cv = GetConVar(name)
	if not cv then return end

	local value, default = cv:GetString(), cv:GetDefault()
	local a, b = tonumber(value), tonumber(default)
	if value == default or a and b and math.abs(a - b) < 1e-6 then return end

	return a and string.format("%g", a) or value
end

local function versionLine()
	for _, addon in ipairs(engine.GetAddons()) do
		if addon.wsid == WORKSHOP_ID and addon.mounted then
			return "borealis: workshop, updated " .. os.date("!%Y-%m-%d %H:%M UTC", addon.updated)
		end
	end

	return "borealis: local copy"
end

local function cycleLine()
	local season = "season " .. shaderpack.Season()
	if not tod then return season .. ", tod not loaded" end
	if not tod.Enabled() then return season .. ", day/night cycle off (only the current look is measured)" end

	local modes = { [0] = "fixed time", [1] = "realtime", [2] = "demo" }

	return string.format("%s, day/night cycle on, %s, %gh days", season, modes[tod.GetMode()] or "unknown", tod.GetDayLength() / 3600)
end

local function header()
	local aa = GetConVar("mat_antialias")
	local on, off, seen = {}, {}, {}
	for _, list in ipairs(LISTS) do
		for _, name in ipairs(list) do
			local cv = not seen[name] and GetConVar(name)
			seen[name] = true
			if cv and cv:GetBool() then on[#on + 1] = short(name) elseif cv then off[#off + 1] = short(name) end
		end
	end

	local names = {}
	for name in pairs(labels()) do
		if not seen[name] then names[#names + 1] = name end
	end
	table.sort(names)
	table.Add(names, SERVER_SETTINGS)

	local diffs = {}
	for _, name in ipairs(names) do
		local value = changed(name)
		if value then diffs[#diffs + 1] = short(name) .. " " .. value end
	end

	local video = {}
	for _, name in ipairs(VIDEO) do
		local cv = GetConVar(name)
		video[#video + 1] = name .. " " .. (cv and cv:GetString() or "?")
	end

	local platform = system.IsLinux() and "linux" or system.IsOSX() and "osx" or "windows"

	return {
		string.format("shaderpack bench  %s  %dx%d  msaa %d  hdr %s  dxlevel %d", game.GetMap(), ScrW(), ScrH(), aa and aa:GetInt() or 0, tostring(render.GetHDREnabled()), render.GetDXLevel()),
		string.format("gmod %s (%s)  branch %s  %s %s  mat_queue_mode %s", VERSIONSTR, VERSION, BRANCH, platform, jit.arch, GetConVar("mat_queue_mode"):GetString()),
		versionLine(),
		cycleLine(),
		"video: " .. table.concat(video, ", "),
		"on:  " .. (#on > 0 and table.concat(on, ", ") or "-"),
		"off: " .. (#off > 0 and table.concat(off, ", ") or "-"),
		"changed: " .. (#diffs > 0 and table.concat(diffs, ", ") or "-"),
		"ms per frame (median): frame is the whole frame, each row one effect alone (CPU and GPU), engine depth pass not counted",
	}
end

local function addonLines()
	local mounted = {}
	for _, addon in ipairs(engine.GetAddons()) do
		if addon.mounted then mounted[#mounted + 1] = addon end
	end
	table.sort(mounted, function(a, b) return (tonumber(a.wsid) or 0) < (tonumber(b.wsid) or 0) end)

	local lines = { "", string.format("mounted workshop addons (%d)", #mounted) }
	for _, addon in ipairs(mounted) do
		lines[#lines + 1] = string.format("  %-11s %s", addon.wsid, addon.title)
	end

	return lines
end

local function row(name, values, fmt)
	local s = string.format("  %-24s", name)
	for _, v in ipairs(values) do
		s = s .. string.format(fmt or "%9.2f", v)
	end

	return s
end

local function conditionResult(c, data)
	local frame, total, keys = {}, {}, {}
	for vi in ipairs(VIEWS) do
		frame[vi] = data[vi].frame or 0
		total[vi] = 0
		for key, ms in pairs(data[vi].rows or {}) do
			keys[key] = true
			total[vi] = total[vi] + ms
		end
	end

	local list = {}
	for key in pairs(keys) do
		local values, worst = {}, 0
		for vi in ipairs(VIEWS) do
			values[vi] = data[vi].rows and data[vi].rows[key] or 0
			worst = math.max(worst, values[vi])
		end

		list[#list + 1] = { key = key, name = rowName(key), values = values, worst = worst }
	end

	table.sort(list, function(a, b)
		if a.worst ~= b.worst then return a.worst > b.worst end

		return a.name < b.name
	end)

	return { name = c.name, sun = c.sun or 0, rain = c.rain or 0, snow = c.snow or 0, overcast = c.overcast or 0, frame = frame, total = total, rows = list }
end

local function conditionLines(r)
	local names = {}
	for vi, v in ipairs(VIEWS) do
		names[vi] = v[1]
	end

	local lines = {
		"",
		row(r.name, names, "%9s"),
		string.format("  sun %.0f, rain %.2f, snow %.2f, overcast %.2f", r.sun, r.rain, r.snow, r.overcast),
		row("frame", r.frame),
		row("borealis total", r.total),
	}
	for _, x in ipairs(r.rows) do
		lines[#lines + 1] = row(x.name:lower(), x.values)
	end

	return lines
end

local function start()
	syncRT = syncRT or GetRenderTargetEx("borealis_bench_sync", 4, 4, RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_NONE, 0, 0, IMAGE_FORMAT_RGBA8888)

	local conds = conditions()
	local blocks = {}
	for ci in ipairs(conds) do
		for vi = 1, #VIEWS do
			blocks[#blocks + 1] = { cond = ci, view = vi }
		end
	end

	local prevWeather = tod and tod.force_weather
	local prevIntensity = tod and tod.force_intensity
	local prevCycle = tod and tod.current_cycle
	local prevMode = tod and tod.mode
	local results = {}
	for ci = 1, #conds do
		results[ci] = {}
		for vi = 1, #VIEWS do
			results[ci][vi] = { frames = {} }
		end
	end

	local bi, pi, frame, last = 1, 1, 0, nil
	local plainSpent, plainCount = 0, 0
	local durations, phaseStart = {}, SysTime()
	local samples, timedFrames = {}, 0
	local progress = { step = 1, total = #blocks, phase = PHASES[1][1] }
	bench.progress = progress
	bench.results = nil
	bench.text = nil
	errored = {}

	local function framesIntoBlock()
		local n = frame
		for p = 1, pi - 1 do
			n = n + PHASES[p][2]
		end

		return n
	end

	function progress.Done()
		return ((bi - 1) * BLOCK_FRAMES + framesIntoBlock()) / (#blocks * BLOCK_FRAMES)
	end

	local function phaseKey(i, p)
		local name = PHASES[p][1]
		if name ~= "settle" then return name end

		return (i == 1 or blocks[i].cond ~= blocks[i - 1].cond) and "settle condition" or "settle view"
	end

	function progress.Remaining()
		if not durations.effects or plainCount == 0 then return end

		local total = 0
		for i = bi, #blocks do
			for p = i == bi and pi or 1, #PHASES do
				local d = durations[phaseKey(i, p)]
				local estimate = d and d[1] / d[2] or PHASES[p][2] * plainSpent / plainCount
				if i == bi and p == pi then estimate = math.max(0, estimate - (SysTime() - phaseStart)) end
				total = total + estimate
			end
		end

		return total
	end

	local function apply()
		local b = blocks[bi]
		local c = conds[b.cond]
		progress.step, progress.cond, progress.view = bi, c.name, VIEWS[b.view][1]
		if tod then
			tod.force_weather = c.weather or prevWeather
			tod.force_intensity = c.weather and 1 or prevIntensity
			tod.current_cycle = c.cycle or prevCycle
			tod.mode = c.cycle and 0 or prevMode
		end
	end

	local function startTiming()
		calib = calibrate()
		samples, timedFrames = {}, 0
		rows = {}
		depth = 0
		wrapAll()
		timing = true
	end

	local function stopTiming(store)
		unwrapAll()
		local out = {}
		for key, list in pairs(samples) do
			for i = 1, timedFrames do
				list[i] = list[i] or 0
			end

			out[key] = math.max(0, median(list))
		end
		store.rows = out
	end

	local function collect()
		timedFrames = timedFrames + 1
		for key, s in pairs(rows) do
			local list = samples[key] or {}
			samples[key] = list
			list[timedFrames] = s * 1000
			rows[key] = 0
		end
	end

	local function finish(abortReason)
		unwrapAll()
		hook.Remove("CalcView", TAG)
		hook.Remove("PostRender", TAG)
		if tod then
			tod.force_weather = prevWeather
			tod.force_intensity = prevIntensity
			tod.current_cycle = prevCycle
			tod.mode = prevMode
		end

		if abortReason then
			print(TAG .. ": " .. abortReason .. ", everything restored")
			publish("aborted", { "Benchmark stopped", abortReason })
			return
		end

		local list = {}
		for ci, c in ipairs(conds) do
			list[ci] = conditionResult(c, results[ci])
		end

		local aa = GetConVar("mat_antialias")
		local lines = header()
		for _, r in ipairs(list) do
			for _, l in ipairs(conditionLines(r)) do
				lines[#lines + 1] = l
			end
		end

		for _, l in ipairs(addonLines()) do
			lines[#lines + 1] = l
		end

		for _, l in ipairs(lines) do
			print(l)
		end

		bench.results = { conditions = list, map = game.GetMap(), width = ScrW(), height = ScrH(), msaa = aa and aa:GetInt() or 0, hdr = render.GetHDREnabled() }
		bench.text = "```\n" .. table.concat(lines, "\n") .. "\n```"
		publish("done")
	end

	publish("running")

	hook.Add("CalcView", TAG, function(_, pos, ang, fov)
		return { origin = pos, angles = Angle(VIEWS[blocks[bi].view][2], ang.y, 0), fov = fov }
	end)

	local function step()
		if not system.HasFocus() then
			finish("The game window lost focus")
			return
		end

		local now = SysTime()
		local dt = last and now - last
		last = now
		if not dt then
			apply()
			phaseStart = now
			return
		end

		local b = blocks[bi]
		local store = results[b.cond][b.view]
		local phase = PHASES[pi][1]
		frame = frame + 1

		if phase == "effects" then
			if frame > 1 then collect() else rows = {} end
			wrapAll()
		else
			plainSpent, plainCount = plainSpent + dt, plainCount + 1
		end

		if phase == "frame" then
			store.frames[#store.frames + 1] = dt * 1000
			if frame == 1 and b.view == 1 then
				local c = conds[b.cond]
				c.sun = procsky and procsky.GetLights and select(3, procsky.GetLights()) or 0
				c.rain = tod and tod.rain and tod.rain.amount or 0
				c.snow = tod and tod.snow and tod.snow.amount or 0
				c.overcast = shaderpack.Overcast()
			end
		end

		if frame < PHASES[pi][2] then return end

		if phase == "frame" then store.frame = median(store.frames) end
		if phase == "effects" then stopTiming(store) end

		local key = phaseKey(bi, pi)
		local d = durations[key] or { 0, 0 }
		durations[key] = d
		d[1], d[2] = d[1] + SysTime() - phaseStart, d[2] + 1
		phaseStart = SysTime()

		frame = 0
		pi = pi + 1
		if pi > #PHASES then
			pi = 1
			bi = bi + 1
			if not blocks[bi] then
				finish()
				return
			end

			print(string.format("%s: %s / %s", TAG, conds[blocks[bi].cond].name, VIEWS[blocks[bi].view][1]))
			apply()
		end

		progress.phase = PHASES[pi][1]
		if progress.phase == "effects" then startTiming() end
	end

	hook.Add("PostRender", TAG, function()
		local ok, err = pcall(step)
		if not ok then
			ErrorNoHalt(TAG .. ": " .. tostring(err) .. "\n")
			finish("An error stopped it")
		end
	end)
end

local function refuse(title, detail)
	MsgC(Color(255, 80, 80), TAG .. ": " .. title .. ", " .. detail .. "\n")
	publish("refused", { title, detail })
end

concommand.Add(TAG, function()
	if bench.state == "running" then return end

	local fpsMax = GetConVar("fps_max")
	if fpsMax and fpsMax:GetFloat() ~= 0 then
		refuse("Frame rate capped at " .. fpsMax:GetString(), "Set fps_max 0 in the console, then try again")
		return
	end

	local vsync = GetConVar("mat_vsync")
	if vsync and vsync:GetBool() then
		refuse("VSync is on", "Turn off VSync in the video settings, then try again")
		return
	end

	start()
end)
