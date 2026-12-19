local ice = shaderpack.ice
local breaks = ice.breaks or {}
ice.breaks = breaks

local CLASS = "borealis_ice"
local NET = "borealis_ice_breaks"
local MSG_ADD, MSG_UPDATE, MSG_REMOVE, MSG_RESET = 0, 1, 2, 3
local BULLET, MELEE, BLAST = 0, 1, 2
local CELL, TILE = 8, 256
local Z_REACH = 48
local ENERGY_UNIT = 1024
local MAX_RECORDS = 1024
local CHUNK = 64
local REBUILD_INTERVAL = 0.1
local REFREEZE_INTERVAL = 1
local BULLET_MERGE, BLAST_MERGE = 4, 16
local AIM_REACH = 16384
local BLAST_RADIUS_MIN, BLAST_RADIUS_MAX = 32, 400
local SPIKE_COS = 0.85
local MIN_HULL_AREA = 1
local MAX_BODY_HULLS, MAX_BODY_VERTS, MAX_HULL_SCALE = 2048, 24576, 4096
local WAKE_HEIGHT = 96
local SWIM_DEPTH = 4096
local BREAK_SOUNDS = { "physics/glass/glass_largesheet_break1.wav", "physics/glass/glass_largesheet_break2.wav", "physics/glass/glass_largesheet_break3.wav" }

local KINDS = {
	[BULLET] = { energy = 0.005, reference = 5, radius = 24, plateau = 0.4, spike = 0.8, rays = { 3, 5 }, along = 0.8 },
	[MELEE] = { energy = 0.009, reference = 10, radius = 40, plateau = 0.5, spike = 0.5, rays = { 5, 7 }, along = 0 },
	[BLAST] = { energy = 0.01, reference = 125, radius = 100, plateau = 0.4, spike = 0.4, rays = { 8, 14 }, along = 0 },
}
breaks.BULLET, breaks.MELEE, breaks.BLAST, breaks.KINDS = BULLET, MELEE, BLAST, KINDS
breaks.CELL = CELL

local ROTATIONS = {
	[3] = { -0.5, 0.8660254037844387 },
	[4] = { 0, 1 },
	[5] = { 0.30901699437494745, 0.9510565162951535 },
	[6] = { 0.5, 0.8660254037844386 },
	[7] = { 0.6234898018587336, 0.7818314824680298 },
	[8] = { 0.7071067811865476, 0.7071067811865475 },
	[9] = { 0.766044443118978, 0.6427876096865393 },
	[10] = { 0.8090169943749475, 0.5877852522924731 },
	[11] = { 0.8412535328311812, 0.5406408174555976 },
	[12] = { 0.8660254037844387, 0.5 },
	[13] = { 0.8854560256532099, 0.4647231720437685 },
	[14] = { 0.9009688679024191, 0.4338837391175581 },
	[15] = { 0.9135454576426009, 0.40673664307580015 },
	[16] = { 0.9238795325112867, 0.3826834323650898 },
}

local REFREEZE = CreateConVar("sv_borealis_ice_refreeze", "300", bit.bor(FCVAR_REPLICATED, FCVAR_ARCHIVE, FCVAR_NOTIFY), "Seconds before broken ice freezes over again, 0 keeps it broken")
breaks.refreeze_cvar = REFREEZE

breaks.breakable_cvar = CreateConVar("sv_borealis_ice_breakable", "1", bit.bor(FCVAR_REPLICATED, FCVAR_ARCHIVE, FCVAR_NOTIFY), "0 makes ice unbreakable")
breaks.rate_cvar = CreateConVar("sv_borealis_ice_break_rate", "30", bit.bor(FCVAR_REPLICATED, FCVAR_ARCHIVE, FCVAR_NOTIFY), "Most changes to the ice per second, 0 for no limit")

local floor, sqrt, abs, min, max = math.floor, math.sqrt, math.abs, math.min, math.max

function breaks.Random(seed)
	local s = bit.bor(seed * 2654435761 % 4294967296, 1)

	return function(n)
		s = bit.bxor(s, bit.lshift(s, 13))
		s = bit.bxor(s, bit.rshift(s, 17))
		s = bit.bxor(s, bit.lshift(s, 5))

		return bit.band(s, 0x7fffffff) % n
	end
end

local function buildRays(r, kind)
	local rand = breaks.Random(r.seed)
	local n = kind.rays[1] + rand(kind.rays[2] - kind.rays[1] + 1)
	local ux, uy = rand(2049) - 1024, rand(2049) - 1024
	if ux == 0 and uy == 0 then ux = 1 end

	local len = sqrt(ux * ux + uy * uy)
	ux, uy = ux / len, uy / len
	local c, s = ROTATIONS[n][1], ROTATIONS[n][2]
	local slant = sqrt(r.dx * r.dx + r.dy * r.dy)
	local fx, fy = slant > 0 and r.dx / slant or 0, slant > 0 and r.dy / slant or 0
	local along = kind.along * slant / 127

	local rays = {}
	for _ = 1, n do
		local jitter = (rand(1025) - 512) / 2048
		local x, y = ux - uy * jitter, uy + ux * jitter
		if along > 0 then
			local side = x * fx + y * fy >= 0 and along or -along
			x, y = x + fx * side, y + fy * side
		end

		local l = sqrt(x * x + y * y)
		if l > 0 then rays[#rays + 1] = { x / l, y / l, (500 + rand(501)) / 1000 } end
		ux, uy = ux * c - uy * s, ux * s + uy * c
	end

	return rays
end

local function prepare(r)
	local kind = KINDS[r.kind]
	r.energy = r.q / ENERGY_UNIT
	r.plateau, r.spike = kind.plateau, kind.spike
	r.rays = r.rays or buildRays(r, kind)
	r.reach = r.radius * (1 + kind.spike)
	r.reach2 = r.reach * r.reach
	r.x0, r.y0, r.x1, r.y1 = r.x - r.reach, r.y - r.reach, r.x + r.reach, r.y + r.reach
end

local records, list, tiles = {}, {}, {}
local cellValues = {}
local bodyVersion, bodyBoxes = {}, nil
local dirty = false
local wakeBox
breaks.records, breaks.list = records, list

local function tileKey(tx, ty)
	return (tx + 32768) * 65536 + ty + 32768
end

local function cellKey(cx, cy)
	return (cx + 32768) * 65536 + cy + 32768
end

local function eachTile(r, fn)
	for tx = floor(r.x0 / TILE), floor(r.x1 / TILE) do
		for ty = floor(r.y0 / TILE), floor(r.y1 / TILE) do
			fn(tileKey(tx, ty))
		end
	end
end

local function sortedInsert(t, r)
	local i = #t
	while i > 0 and t[i].id > r.id do i = i - 1 end
	table.insert(t, i + 1, r)
end

local function removeFrom(t, r)
	for i = #t, 1, -1 do
		if t[i] == r then
			table.remove(t, i)

			return
		end
	end
end

local function boxes()
	if bodyBoxes then return bodyBoxes end

	bodyBoxes = {}
	for b, polys in ipairs(ice.BodyPolys()) do
		local box = { math.huge, math.huge, -math.huge, -math.huge, polys[1] and polys[1][1].z or 0 }
		for _, poly in ipairs(polys) do
			for _, v in ipairs(poly) do
				box[1], box[2] = min(box[1], v.x), min(box[2], v.y)
				box[3], box[4] = max(box[3], v.x), max(box[4], v.y)
			end
		end
		bodyBoxes[b] = box
	end

	return bodyBoxes
end

local function forgetCells(r)
	local cx0, cx1 = floor(r.x0 / CELL) - 1, floor(r.x1 / CELL) + 1
	local cy0, cy1 = floor(r.y0 / CELL) - 1, floor(r.y1 / CELL) + 1
	for z, values in pairs(cellValues) do
		if abs(z - r.z) <= Z_REACH then
			for cx = cx0, cx1 do
				for cy = cy0, cy1 do
					values[cellKey(cx, cy)] = nil
				end
			end
		end
	end
end

local function touch(r)
	forgetCells(r)
	for b, box in ipairs(boxes()) do
		if r.x1 > box[1] and r.x0 < box[3] and r.y1 > box[2] and r.y0 < box[4] and abs(r.z - box[5]) <= Z_REACH then
			bodyVersion[b] = (bodyVersion[b] or 0) + 1
			dirty = true
		end
	end

	if not wakeBox then
		wakeBox = { r.x0, r.y0, r.z - WAKE_HEIGHT, r.x1, r.y1, r.z + WAKE_HEIGHT }
	else
		wakeBox[1], wakeBox[2], wakeBox[3] = min(wakeBox[1], r.x0), min(wakeBox[2], r.y0), min(wakeBox[3], r.z - WAKE_HEIGHT)
		wakeBox[4], wakeBox[5], wakeBox[6] = max(wakeBox[4], r.x1), max(wakeBox[5], r.y1), max(wakeBox[6], r.z + WAKE_HEIGHT)
	end

	if breaks.OnChanged then breaks.OnChanged(r) end
end

local function add(r)
	prepare(r)
	records[r.id] = r
	sortedInsert(list, r)
	eachTile(r, function(key)
		local bucket = tiles[key]
		if not bucket then
			bucket = {}
			tiles[key] = bucket
		end
		sortedInsert(bucket, r)
	end)
	touch(r)
end

local function remove(r)
	records[r.id] = nil
	removeFrom(list, r)
	eachTile(r, function(key)
		local bucket = tiles[key]
		if not bucket then return end

		removeFrom(bucket, r)
		if #bucket == 0 then tiles[key] = nil end
	end)
	touch(r)
	if #list == 0 then table.Empty(cellValues) end
end

local function setEnergy(r, q)
	r.q = q
	prepare(r)
	touch(r)
end

local function clear()
	for _, r in ipairs(list) do
		touch(r)
	end

	table.Empty(records)
	table.Empty(list)
	table.Empty(tiles)
	table.Empty(cellValues)
	bodyBoxes = nil
end

local function contribution(r, dx, dy, d2)
	local d = sqrt(d2)
	local reach = r.radius
	if d > 0 then
		local nx, ny = dx / d, dy / d
		local s = 0
		for _, ray in ipairs(r.rays) do
			local c = nx * ray[1] + ny * ray[2]
			if c > SPIKE_COS then
				local a = (c - SPIKE_COS) / (1 - SPIKE_COS)
				a = a * a
				if a > s then s = a end
			end
		end
		reach = reach * (1 + r.spike * s)
	end

	local t = d / reach
	if t <= r.plateau then return r.energy end
	if t >= 1 then return 0 end

	return r.energy * (1 - t) / (1 - r.plateau)
end

function breaks.Field(x, y, z)
	local bucket = tiles[tileKey(floor(x / TILE), floor(y / TILE))]
	if not bucket then return 0 end

	local sum = 0
	for i = 1, #bucket do
		local r = bucket[i]
		if abs(z - r.z) <= Z_REACH then
			local dx, dy = x - r.x, y - r.y
			local d2 = dx * dx + dy * dy
			if d2 < r.reach2 then sum = sum + contribution(r, dx, dy, d2) end
		end
	end

	return sum
end

function breaks.Broken(x, y, z)
	return breaks.Field(x, y, z) >= 1
end

function breaks.CellValue(cx, cy, z)
	local values = cellValues[z]
	if not values then
		values = {}
		cellValues[z] = values
	end

	local key = cellKey(cx, cy)
	local v = values[key]
	if v == nil then
		v = breaks.Field((cx + 0.5) * CELL, (cy + 0.5) * CELL, z)
		values[key] = v
	end

	return v
end

function breaks.BodyVersion(b)
	return bodyVersion[b] or 0
end

local polyBoxes = setmetatable({}, { __mode = "k" })

local function polyBox(poly)
	local box = polyBoxes[poly]
	if box then return box end

	box = { math.huge, math.huge, -math.huge, -math.huge, poly[1].z }
	for _, v in ipairs(poly) do
		box[1], box[2] = min(box[1], v.x), min(box[2], v.y)
		box[3], box[4] = max(box[3], v.x), max(box[4], v.y)
	end
	polyBoxes[poly] = box

	return box
end

function breaks.BrokenCells(x0, y0, x1, y1, z)
	local broken, bx0, by0, bx1, by1
	for _, r in ipairs(list) do
		if r.x1 > x0 and r.x0 < x1 and r.y1 > y0 and r.y0 < y1 and abs(r.z - z) <= Z_REACH then
			broken = broken or {}
			for cx = floor(max(r.x0, x0) / CELL), floor(min(r.x1, x1) / CELL) do
				for cy = floor(max(r.y0, y0) / CELL), floor(min(r.y1, y1) / CELL) do
					local key = cellKey(cx, cy)
					if broken[key] == nil then
						local hit = breaks.CellValue(cx, cy, z) >= 1
						broken[key] = hit
						if hit then
							bx0, by0 = min(bx0 or cx, cx), min(by0 or cy, cy)
							bx1, by1 = max(bx1 or cx, cx), max(by1 or cy, cy)
						end
					end
				end
			end
		end
	end

	if not bx0 then return end

	return broken, bx0, by0, bx1, by1
end

breaks.CellKey = cellKey

local function clip(pts, axis, value, sign)
	local out = {}
	local n = #pts / 2
	if n == 0 then return out end

	local px, py = pts[2 * n - 1], pts[2 * n]
	local pc = axis == 1 and px or py
	local pin = sign * (pc - value) >= 0
	for i = 1, n do
		local cx, cy = pts[2 * i - 1], pts[2 * i]
		local cc = axis == 1 and cx or cy
		local cin = sign * (cc - value) >= 0
		if cin ~= pin then
			local t = (value - pc) / (cc - pc)
			out[#out + 1] = px + (cx - px) * t
			out[#out + 1] = py + (cy - py) * t
		end
		if cin then
			out[#out + 1] = cx
			out[#out + 1] = cy
		end
		px, py, pc, pin = cx, cy, cc, cin
	end

	return out
end

local function clipRect(pts, x0, y0, x1, y1)
	if x1 <= x0 or y1 <= y0 then return {} end

	return clip(clip(clip(clip(pts, 1, x0, 1), 1, x1, -1), 2, y0, 1), 2, y1, -1)
end

breaks.ClipRect = clipRect

local function cleanArea(pts)
	local out = {}
	local n = #pts / 2
	for i = 1, n do
		local x, y = pts[2 * i - 1], pts[2 * i]
		local lx, ly = out[#out - 1], out[#out]
		if not lx or abs(x - lx) > 0.01 or abs(y - ly) > 0.01 then
			out[#out + 1] = x
			out[#out + 1] = y
		end
	end
	if #out >= 4 and abs(out[1] - out[#out - 1]) <= 0.01 and abs(out[2] - out[#out]) <= 0.01 then
		out[#out], out[#out - 1] = nil, nil
	end

	local area = 0
	n = #out / 2
	for i = 1, n do
		local j = i % n + 1
		area = area + out[2 * i - 1] * out[2 * j] - out[2 * j - 1] * out[2 * i]
	end

	return out, abs(area) * 0.5
end

breaks.CleanArea = cleanArea

local function addHull(out, pts, z)
	local area
	pts, area = cleanArea(pts)
	if #pts < 6 or area < MIN_HULL_AREA then return end

	local top, bottom = z + ice.HEIGHT_OFFSET, z - ice.THICKNESS
	local hull = {}
	for i = 1, #pts, 2 do
		hull[#hull + 1] = Vector(pts[i], pts[i + 1], top)
		hull[#hull + 1] = Vector(pts[i], pts[i + 1], bottom)
	end
	out[#out + 1] = hull
end

local function coarseCells(broken, scale)
	if scale == 1 then return broken end

	local coarse = {}
	for key, hit in pairs(broken) do
		if hit then
			local cx, cy = floor(key / 65536) - 32768, key % 65536 - 32768
			coarse[cellKey(floor(cx / scale), floor(cy / scale))] = true
		end
	end

	return coarse
end

local function splitPoly(poly, box, broken, bx0, by0, bx1, by1, scale, limit, out)
	local pts = {}
	for _, v in ipairs(poly) do
		pts[#pts + 1] = v.x
		pts[#pts + 1] = v.y
	end

	local size = CELL * scale
	broken = coarseCells(broken, scale)
	bx0, by0, bx1, by1 = floor(bx0 / scale), floor(by0 / scale), floor(bx1 / scale), floor(by1 / scale)

	local z = box[5]
	local px0, py0, px1, py1 = box[1] - 1, box[2] - 1, box[3] + 1, box[4] + 1
	local ax0, ay0, ax1, ay1 = bx0 * size, by0 * size, (bx1 + 1) * size, (by1 + 1) * size
	addHull(out, clipRect(pts, px0, py0, px1, ay0), z)
	addHull(out, clipRect(pts, px0, ay1, px1, py1), z)
	addHull(out, clipRect(pts, px0, ay0, ax0, ay1), z)
	addHull(out, clipRect(pts, ax1, ay0, px1, ay1), z)

	local w, h = bx1 - bx0 + 1, by1 - by0 + 1
	local used = {}
	local function free(i, j)
		return not used[j * w + i] and broken[cellKey(bx0 + i, by0 + j)] ~= true
	end

	for j = 0, h - 1 do
		if #out > limit then return end

		for i = 0, w - 1 do
			if free(i, j) then
				local i2 = i
				while i2 + 1 < w and free(i2 + 1, j) do i2 = i2 + 1 end

				local j2 = j
				while j2 + 1 < h do
					local whole = true
					for k = i, i2 do
						if not free(k, j2 + 1) then
							whole = false
							break
						end
					end
					if not whole then break end
					j2 = j2 + 1
				end

				for jj = j, j2 do
					for k = i, i2 do
						used[jj * w + k] = true
					end
				end

				addHull(out, clipRect(pts, (bx0 + i) * size, (by0 + j) * size, (bx0 + i2 + 1) * size, (by0 + j2 + 1) * size), z)
			end
		end
	end
end

local function buildHulls(polys, hulls, touched, scale, limit)
	local out, verts = {}, 0
	for i, poly in ipairs(polys) do
		local first = #out + 1
		local t = touched[i]
		if t then
			splitPoly(poly, t[1], t[2], t[3], t[4], t[5], t[6], scale, limit, out)
		else
			out[#out + 1] = hulls[i]
		end

		for k = first, #out do
			verts = verts + #out[k]
		end
		if #out > limit or verts > limit * MAX_BODY_VERTS / MAX_BODY_HULLS then return end
	end

	return out
end

function breaks.Hulls(b)
	local hulls = ice.Bodies()[b]
	if not hulls or #list == 0 then return hulls end

	local polys = ice.BodyPolys()[b]
	local touched = {}
	for i, poly in ipairs(polys) do
		local box = polyBox(poly)
		local broken, bx0, by0, bx1, by1 = breaks.BrokenCells(box[1], box[2], box[3], box[4], box[5])
		if broken then touched[i] = { box, broken, bx0, by0, bx1, by1 } end
	end

	local scale = 1
	while scale < MAX_HULL_SCALE do
		local out = buildHulls(polys, hulls, touched, scale, MAX_BODY_HULLS)
		if out then return out end

		scale = scale * 2
	end

	return buildHulls(polys, hulls, touched, MAX_HULL_SCALE, math.huge)
end

function breaks.HullSignature(hulls)
	local a, b = #hulls, 0
	for _, hull in ipairs(hulls) do
		for _, v in ipairs(hull) do
			local x, y, z = floor(v.x * 16), floor(v.y * 16), floor(v.z * 16)
			a = (a * 31 + x * 7 + y * 13 + z) % 2147483647
			b = (b + x * 17 + y * 3 + z * 5 + a) % 2147483629
		end
	end

	return a .. ":" .. b
end

local function writeRecord(r)
	net.WriteUInt(r.id, 24)
	net.WriteUInt(r.kind, 2)
	net.WriteInt(r.x, 18)
	net.WriteInt(r.y, 18)
	net.WriteInt(r.z, 18)
	net.WriteUInt(r.q, 16)
	net.WriteUInt(r.radius, 10)
	net.WriteInt(r.dx, 8)
	net.WriteInt(r.dy, 8)
	net.WriteUInt(r.seed, 16)
end

local function readRecord()
	return {
		id = net.ReadUInt(24),
		kind = net.ReadUInt(2),
		x = net.ReadInt(18),
		y = net.ReadInt(18),
		z = net.ReadInt(18),
		q = net.ReadUInt(16),
		radius = net.ReadUInt(10),
		dx = net.ReadInt(8),
		dy = net.ReadInt(8),
		seed = net.ReadUInt(16),
	}
end

local function rebuildPhysics()
	dirty = false
	for _, e in ipairs(ents.FindByClass(CLASS)) do
		if e.BuildPhysics and e.breaksVersion ~= breaks.BodyVersion(e:GetBody()) then
			e:BuildPhysics()
		end
	end
end

if CLIENT then
	local CRACKS = {
		[BULLET] = { length = { 0.35, 0.9 }, width = 0.4, steps = 7, wander = 0.45, branch = 0.22, rings = {}, pit = 2, grow = 3, hair = 4 },
		[MELEE] = { length = { 0.7, 1.3 }, width = 0.6, steps = 9, wander = 0.4, branch = 0.3, rings = { { 0.45, 0.6 } }, pit = 0, grow = 2, hair = 8 },
		[BLAST] = { length = { 1.2, 2.2 }, width = 0.9, steps = 14, wander = 0.35, branch = 0.35, rings = { { 0.4, 0.8 }, { 0.8, 0.7 }, { 1.3, 0.45 } }, pit = 0, grow = 1.5, hair = 14 },
	}
	local MIN_GROW = 0.5
	local TAPER = 0.85
	local BRANCH_DEPTH = 3
	local HAIR_WIDTH, HAIR_LENGTH, HAIR_STEPS = 0.35, { 0.12, 0.3 }, 3
	local MAX_RECORD_SEGMENTS = 600
	local MAX_TILE_SEGMENTS = 4000
	local RIM_WIDTH, RING_WIDTH = 2, 0.6
	local MARGIN = 4
	local CHEAP_RANGE = 4096
	local CRACK_LIFT = 0.1
	local CRACK_SHADE, CRACK_ALPHA, RIM_ALPHA = 235, 150, 210
	local MAX_TILE_VERTS = 60000
	breaks.TILE = TILE

	local visualTiles, tileSerial, geometry = {}, {}, {}
	local visualDirty = false

	local function eachVisualTile(r, fn)
		for tx = floor(r.vx0 / TILE), floor(r.vx1 / TILE) do
			for ty = floor(r.vy0 / TILE), floor(r.vy1 / TILE) do
				fn(tileKey(tx, ty), tx, ty)
			end
		end
	end

	local function markTiles(r)
		if not r.vx0 then return end

		eachVisualTile(r, function(key)
			tileSerial[key] = (tileSerial[key] or 0) + 1
		end)
	end

	local function crackGrow(r)
		local kind = KINDS[r.kind]

		return math.Clamp(sqrt(r.energy / (kind.energy * kind.reference)), MIN_GROW, CRACKS[r.kind].grow)
	end

	breaks.OnChanged = function(r)
		markTiles(r)
		if r.segs and r.segGrow ~= crackGrow(r) then r.segs = nil end
		visualDirty = true
	end

	local function crackSegments(r)
		local spec = CRACKS[r.kind]
		local rand = breaks.Random(r.seed + 7919)
		local grow = crackGrow(r)
		r.segGrow = grow
		local width = spec.width * sqrt(grow)
		local segs = {}

		local function line(x, y, dx, dy, length, w, depth, steps)
			local step = length / steps
			local ox, oy = dx, dy
			for i = 1, steps do
				if #segs >= MAX_RECORD_SEGMENTS then return end

				local j = (rand(1001) - 500) / 500 * spec.wander
				dx, dy = dx - dy * j + (ox - dx) * 0.5, dy + dx * j + (oy - dy) * 0.5
				local l = sqrt(dx * dx + dy * dy)
				dx, dy = dx / l, dy / l

				local nx, ny = x + dx * step, y + dy * step
				local sw = w * (1 - (i - 1) / steps * TAPER)
				segs[#segs + 1] = { x, y, nx, ny, sw, CRACK_ALPHA }
				local left = floor((steps - i) * 0.6)
				if depth < BRANCH_DEPTH and left >= 2 and rand(1000) < spec.branch / (depth + 1) * 1000 then
					local side = (rand(2) == 0 and 1 or -1) * (0.5 + rand(501) / 1000)
					local bx, by = dx - dy * side, dy + dx * side
					local bl = sqrt(bx * bx + by * by)
					line(nx, ny, bx / bl, by / bl, (length - i * step) * 0.6, sw * 0.6, depth + 1, left)
				end
				x, y = nx, ny
			end
		end

		local reach = r.radius * grow
		local rays = r.rays
		for _, ray in ipairs(rays) do
			local length = reach * Lerp((ray[3] - 0.5) * 2, spec.length[1], spec.length[2])
			line(r.x, r.y, ray[1], ray[2], length, width, 0, spec.steps)
		end

		for _ = 1, spec.hair do
			local ray = rays[rand(#rays) + 1]
			local along = reach * spec.length[1] * (0.15 + rand(701) / 1000)
			local side = (rand(2) == 0 and 1 or -1) * (0.6 + rand(801) / 1000)
			local hx, hy = ray[1] - ray[2] * side, ray[2] + ray[1] * side
			local hl = sqrt(hx * hx + hy * hy)
			local length = reach * Lerp(rand(1001) / 1000, HAIR_LENGTH[1], HAIR_LENGTH[2])
			line(r.x + ray[1] * along, r.y + ray[2] * along, hx / hl, hy / hl, length, width * HAIR_WIDTH, BRANCH_DEPTH, HAIR_STEPS)
		end

		for _, ring in ipairs(spec.rings) do
			for i = 1, #rays do
				if rand(1000) < ring[2] * 1000 then
					local a, b = rays[i], rays[i % #rays + 1]
					local ra = reach * ring[1] * (0.85 + rand(301) / 1000)
					local rb = reach * ring[1] * (0.85 + rand(301) / 1000)
					local ax, ay = r.x + a[1] * ra, r.y + a[2] * ra
					local bx, by = r.x + b[1] * rb, r.y + b[2] * rb
					local mx, my = (ax + bx) * 0.5, (ay + by) * 0.5
					local ox, oy = mx - r.x, my - r.y
					local ol = max(sqrt(ox * ox + oy * oy), 1e-3)
					local bow = (rand(201) - 50) / 1000 * ra
					mx, my = mx + ox / ol * bow, my + oy / ol * bow
					segs[#segs + 1] = { ax, ay, mx, my, width * RING_WIDTH, CRACK_ALPHA }
					segs[#segs + 1] = { mx, my, bx, by, width * RING_WIDTH, CRACK_ALPHA }
				end
			end
		end

		if spec.pit > 0 then
			local pr = spec.pit * sqrt(grow)
			local px, py = pr, 0
			local c, s = ROTATIONS[6][1], ROTATIONS[6][2]
			for _ = 1, 6 do
				local nx, ny = px * c - py * s, px * s + py * c
				segs[#segs + 1] = { r.x + px, r.y + py, r.x + nx, r.y + ny, width, RIM_ALPHA }
				px, py = nx, ny
			end
		end

		local x0, y0, x1, y1 = r.x0, r.y0, r.x1, r.y1
		for _, sg in ipairs(segs) do
			x0, y0 = min(x0, sg[1], sg[3]), min(y0, sg[2], sg[4])
			x1, y1 = max(x1, sg[1], sg[3]), max(y1, sg[2], sg[4])
		end
		r.vx0, r.vy0, r.vx1, r.vy1 = x0 - 2, y0 - 2, x1 + 2, y1 + 2

		return segs
	end

	local visualGeneration = 0

	local function refresh()
		visualDirty = false
		visualGeneration = visualGeneration + 1
		table.Empty(visualTiles)
		for _, r in ipairs(list) do
			if not r.segs then
				r.segs = crackSegments(r)
				markTiles(r)
			end

			eachVisualTile(r, function(key, tx, ty)
				local vt = visualTiles[key]
				if not vt then
					vt = { key = key, tx = tx, ty = ty, records = {} }
					visualTiles[key] = vt
				end
				vt.records[#vt.records + 1] = r
			end)
		end

		for key in pairs(geometry) do
			if not visualTiles[key] then geometry[key] = nil end
		end
	end

	function breaks.VisualTiles()
		if visualDirty then refresh() end

		return visualTiles
	end

	function breaks.TileSerial(key)
		return tileSerial[key] or 0
	end

	local function clipSegment(x1, y1, x2, y2, rx0, ry0, rx1, ry1)
		local t0, t1 = 0, 1
		local dx, dy = x2 - x1, y2 - y1
		local ps = { -dx, dx, -dy, dy }
		local qs = { x1 - rx0, rx1 - x1, y1 - ry0, ry1 - y1 }
		for i = 1, 4 do
			local p, q = ps[i], qs[i]
			if p == 0 then
				if q < 0 then return end
			else
				local t = q / p
				if p < 0 then
					if t > t1 then return end
					t0 = max(t0, t)
				else
					if t < t0 then return end
					t1 = min(t1, t)
				end
			end
		end

		return x1 + dx * t0, y1 + dy * t0, x1 + dx * t1, y1 + dy * t1
	end

	local function overlaps(ax, ay, bx, by, x0, y0, x1, y1)
		return max(ax, bx) > x0 and min(ax, bx) < x1 and max(ay, by) > y0 and min(ay, by) < y1
	end

	local CORNERS = { { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 1 } }

	local function marchHoles(vt, z, holes, rims, solids)
		local x0, y0 = vt.tx * TILE - MARGIN, vt.ty * TILE - MARGIN
		local x1, y1 = x0 + TILE + MARGIN * 2, y0 + TILE + MARGIN * 2
		local c0x, c0y = floor(x0 / CELL) - 1, floor(y0 / CELL) - 1
		local n = TILE / CELL + 2
		local stride = n + 1

		local potential, lx0, ly0, lx1, ly1 = 0, math.huge, math.huge, -math.huge, -math.huge
		for _, r in ipairs(vt.records) do
			if r.z == z then
				potential = potential + r.energy
				lx0, ly0 = min(lx0, r.x0), min(ly0, r.y0)
				lx1, ly1 = max(lx1, r.x1), max(ly1, r.y1)
			end
		end
		if potential < 1 then return end

		local i0, i1 = max(0, floor(lx0 / CELL - 0.5) - c0x), min(n, math.ceil(lx1 / CELL - 0.5) - c0x)
		local j0, j1 = max(0, floor(ly0 / CELL - 0.5) - c0y), min(n, math.ceil(ly1 / CELL - 0.5) - c0y)
		local values = {}
		local any = false
		for i = 0, n do
			for j = 0, n do
				local v = 0
				if i >= i0 and i <= i1 and j >= j0 and j <= j1 then
					v = breaks.CellValue(c0x + i, c0y + j, z)
				end
				values[i * stride + j] = v
				if v >= 1 then any = true end
			end
		end
		if not any then return end

		local tx0, ty0 = vt.tx * TILE, vt.ty * TILE
		local tx1, ty1 = tx0 + TILE, ty0 + TILE
		local function addSolid(pts)
			local piece, area = cleanArea(clipRect(pts, tx0, ty0, tx1, ty1))
			if #piece >= 6 and area > 0.01 then solids[#solids + 1] = piece end
		end

		local free = {}
		local cv, cx, cy, cross = {}, {}, {}, {}
		for i = 0, n - 1 do
			for j = 0, n - 1 do
				local inside = 0
				for k, c in ipairs(CORNERS) do
					local v = values[(i + c[1]) * stride + j + c[2]]
					cv[k], cx[k], cy[k] = v, (c0x + i + c[1] + 0.5) * CELL, (c0y + j + c[2] + 0.5) * CELL
					if v >= 1 then inside = inside + 1 end
				end
				for k = 1, 4 do
					local m = k % 4 + 1
					if (cv[k] >= 1) ~= (cv[m] >= 1) then
						local t = (1 - cv[k]) / (cv[m] - cv[k])
						cross[2 * k - 1], cross[2 * k] = cx[k] + (cx[m] - cx[k]) * t, cy[k] + (cy[m] - cy[k]) * t
					else
						cross[2 * k - 1], cross[2 * k] = nil, nil
					end
				end

				if inside == 0 then
					free[i * stride + j] = true
				elseif inside < 4 then
					if inside == 2 and (cv[1] >= 1) == (cv[3] >= 1) then
						for k = 1, 4 do
							if cv[k] < 1 then
								local p = (k + 2) % 4 + 1
								addSolid({ cross[2 * p - 1], cross[2 * p], cx[k], cy[k], cross[2 * k - 1], cross[2 * k] })
							end
						end
					else
						local pts = {}
						for k = 1, 4 do
							if cv[k] < 1 then
								pts[#pts + 1] = cx[k]
								pts[#pts + 1] = cy[k]
							end
							if cross[2 * k - 1] then
								pts[#pts + 1] = cross[2 * k - 1]
								pts[#pts + 1] = cross[2 * k]
							end
						end
						addSolid(pts)
					end
				end

				if inside > 0 then
					local pts, crossings = {}, {}
					local ix, iy = 0, 0
					for k = 1, 4 do
						local ax, ay = cx[k], cy[k]
						if cv[k] >= 1 then
							pts[#pts + 1] = ax
							pts[#pts + 1] = ay
							ix, iy = ix + ax / inside, iy + ay / inside
						end
						if cross[2 * k - 1] then
							local px, py = cross[2 * k - 1], cross[2 * k]
							pts[#pts + 1] = px
							pts[#pts + 1] = py
							crossings[#crossings + 1] = px
							crossings[#crossings + 1] = py
						end
					end

					local piece, area = cleanArea(pts)
					if #piece >= 6 and area > 0.01 then
						local px0, py0, px1, py1 = math.huge, math.huge, -math.huge, -math.huge
						for k = 1, #piece - 1, 2 do
							px0, py0, px1, py1 = min(px0, piece[k]), min(py0, piece[k + 1]), max(px1, piece[k]), max(py1, piece[k + 1])
						end
						if overlaps(px0, py0, px1, py1, x0, y0, x1, y1) then holes[#holes + 1] = { pts = piece, z = z } end
					end

					for c = 1, #crossings - 3, 4 do
						local ax, ay, bx, by = crossings[c], crossings[c + 1], crossings[c + 2], crossings[c + 3]
						if overlaps(ax, ay, bx, by, x0, y0, x1, y1) then
							local dx, dy = bx - ax, by - ay
							local l = max(sqrt(dx * dx + dy * dy), 1e-3)
							local nx, ny = -dy / l, dx / l
							if nx * (ix - (ax + bx) * 0.5) + ny * (iy - (ay + by) * 0.5) < 0 then nx, ny = -nx, -ny end
							rims[#rims + 1] = { ax, ay, bx, by, z, nx, ny }
						end
					end
				end
			end
		end

		for j = 0, n - 1 do
			for i = 0, n - 1 do
				if free[i * stride + j] then
					local i2 = i
					while i2 + 1 < n and free[(i2 + 1) * stride + j] do i2 = i2 + 1 end

					local j2 = j
					while j2 + 1 < n do
						local whole = true
						for k = i, i2 do
							if not free[k * stride + j2 + 1] then
								whole = false
								break
							end
						end
						if not whole then break end
						j2 = j2 + 1
					end

					for jj = j, j2 do
						for k = i, i2 do
							free[k * stride + jj] = nil
						end
					end

					local rx0, ry0 = (c0x + i + 0.5) * CELL, (c0y + j + 0.5) * CELL
					local rx1, ry1 = (c0x + i2 + 1.5) * CELL, (c0y + j2 + 1.5) * CELL
					addSolid({ rx0, ry0, rx1, ry0, rx1, ry1, rx0, ry1 })
				end
			end
		end

		return true
	end

	local holeSerial = 0

	local function shapeNumbers(g)
		local out = {}
		local function push(t)
			out[#out + 1] = #t
			for _, v in ipairs(t) do
				out[#out + 1] = v
			end
		end

		for _, h in ipairs(g.holes) do
			out[#out + 1] = h.z
			push(h.pts)
		end
		for _, rm in ipairs(g.rims) do
			push(rm)
		end
		for z, solids in SortedPairs(g.solids) do
			out[#out + 1] = z
			for _, s in ipairs(solids) do
				push(s)
			end
		end

		return out
	end

	local function sameNumbers(a, b)
		if #a ~= #b then return false end

		for i = 1, #a do
			if a[i] ~= b[i] then return false end
		end

		return true
	end

	function breaks.TileGeometry(vt)
		local serial = breaks.TileSerial(vt.key)
		local g = geometry[vt.key]
		if g and g.serial == serial then return g end

		g = { serial = serial, holes = {}, rims = {}, solids = {} }
		local levels = {}
		for _, r in ipairs(vt.records) do
			levels[r.z] = true
		end

		for z in SortedPairs(levels) do
			local solids = {}
			if marchHoles(vt, z, g.holes, g.rims, solids) then g.solids[z] = solids end
		end

		g.shape = shapeNumbers(g)
		local old = geometry[vt.key]
		if old and sameNumbers(old.shape, g.shape) then
			g.holes, g.rims, g.solids, g.shape, g.holeSerial = old.holes, old.rims, old.solids, old.shape, old.holeSerial
		else
			holeSerial = holeSerial + 1
			g.holeSerial = holeSerial
		end

		geometry[vt.key] = g

		return g
	end

	local HOLE_MAT = CreateMaterial("borealis_ice_hole", "UnlitGeneric", {
		["$basetexture"] = "vgui/white",
		["$nocull"] = 1,
	})
	local CRACK_MAT = CreateMaterial("borealis_ice_crack", "VertexLitGeneric", {
		["$basetexture"] = "vgui/white",
		["$vertexcolor"] = 1,
		["$vertexalpha"] = 1,
		["$translucent"] = 1,
		["$nocull"] = 1,
	})
	local UP = Vector(0, 0, 1)
	local cheap = {}

	local function cheapMeshes(vt)
		local g = breaks.TileGeometry(vt)
		local c = cheap[vt.key]
		if c and c.serial == g.serial then return c end

		if c then
			if c.hole then c.hole:Destroy() end
			if c.crack then c.crack:Destroy() end
		end

		c = { serial = g.serial }
		cheap[vt.key] = c

		local lift = ice.HEIGHT_OFFSET
		local x0, y0 = vt.tx * TILE, vt.ty * TILE
		local x1, y1 = x0 + TILE, y0 + TILE
		local holes, tris = {}, 0
		for _, h in ipairs(g.holes) do
			local piece = cleanArea(clipRect(h.pts, x0, y0, x1, y1))
			if #piece >= 6 then
				holes[#holes + 1] = { pts = piece, z = h.z }
				tris = tris + #piece / 2 - 2
			end
		end
		local segments = {}
		for _, r in ipairs(vt.records) do
			for _, sg in ipairs(r.segs) do
				if #segments >= MAX_TILE_SEGMENTS then break end

				local ax, ay, bx, by = clipSegment(sg[1], sg[2], sg[3], sg[4], x0, y0, x1, y1)
				if ax then segments[#segments + 1] = { ax, ay, bx, by, sg[5], sg[6], r.z } end
			end
		end
		for _, rm in ipairs(g.rims) do
			local ax, ay, bx, by = clipSegment(rm[1], rm[2], rm[3], rm[4], x0, y0, x1, y1)
			if ax then segments[#segments + 1] = { ax, ay, bx, by, RIM_WIDTH, RIM_ALPHA, rm[5] } end
		end
		if tris > 0 then
			c.hole = Mesh(HOLE_MAT)
			mesh.Begin(c.hole, MATERIAL_TRIANGLES, tris)
			for _, h in ipairs(holes) do
				local p, z = h.pts, h.z + lift
				for k = 3, #p - 3, 2 do
					for _, idx in ipairs({ 1, k, k + 2 }) do
						mesh.Position(Vector(p[idx], p[idx + 1], z))
						mesh.AdvanceVertex()
					end
				end
			end
			mesh.End()
		end

		local quads = min(#segments, MAX_TILE_VERTS / 6)
		if quads > 0 then
			c.crack = Mesh(CRACK_MAT)
			mesh.Begin(c.crack, MATERIAL_TRIANGLES, quads * 2)
			for q = 1, quads do
				local sg = segments[q]
				local dx, dy = sg[3] - sg[1], sg[4] - sg[2]
				local l = max(sqrt(dx * dx + dy * dy), 1e-3)
				local hx, hy = -dy / l * sg[5] * 0.5, dx / l * sg[5] * 0.5
				local z = sg[7] + lift + CRACK_LIFT
				local a = Vector(sg[1] + hx, sg[2] + hy, z)
				local b = Vector(sg[1] - hx, sg[2] - hy, z)
				local cc = Vector(sg[3] - hx, sg[4] - hy, z)
				local d = Vector(sg[3] + hx, sg[4] + hy, z)
				for _, v in ipairs({ a, b, cc, a, cc, d }) do
					mesh.Position(v)
					mesh.Normal(UP)
					mesh.Color(CRACK_SHADE, CRACK_SHADE, CRACK_SHADE, sg[6])
					mesh.AdvanceVertex()
				end
			end
			mesh.End()
		end

		return c
	end

	local near = {}

	function breaks.DrawCheap(drawIce)
		table.Empty(near)
		local eye = EyePos()
		for _, vt in pairs(breaks.VisualTiles()) do
			local cx, cy = (vt.tx + 0.5) * TILE, (vt.ty + 0.5) * TILE
			if (cx - eye.x) ^ 2 + (cy - eye.y) ^ 2 < CHEAP_RANGE * CHEAP_RANGE then near[#near + 1] = cheapMeshes(vt) end
		end

		for key, c in pairs(cheap) do
			if not visualTiles[key] then
				if c.hole then c.hole:Destroy() end
				if c.crack then c.crack:Destroy() end
				cheap[key] = nil
			end
		end

		if #near == 0 then
			drawIce()

			return
		end

		render.ClearStencil()
		render.SetStencilEnable(true)
		render.SetStencilFailOperation(STENCIL_KEEP)
		render.SetStencilZFailOperation(STENCIL_KEEP)
		render.SetStencilPassOperation(STENCIL_REPLACE)
		render.SetStencilCompareFunction(STENCIL_ALWAYS)
		render.SetStencilWriteMask(1)
		render.SetStencilTestMask(1)
		render.SetStencilReferenceValue(1)
		render.OverrideColorWriteEnable(true, false)
		render.OverrideAlphaWriteEnable(true, false)
		render.SetMaterial(HOLE_MAT)
		for _, c in ipairs(near) do
			if c.hole then c.hole:Draw() end
		end
		render.OverrideAlphaWriteEnable(false, false)
		render.OverrideColorWriteEnable(false, false)

		render.SetStencilCompareFunction(STENCIL_NOTEQUAL)
		render.SetStencilWriteMask(2)
		render.SetStencilReferenceValue(3)
		drawIce()

		render.SetStencilCompareFunction(STENCIL_EQUAL)
		render.SetStencilPassOperation(STENCIL_KEEP)
		render.SetStencilTestMask(2)
		render.SetStencilReferenceValue(2)
		render.SetMaterial(CRACK_MAT)
		for _, c in ipairs(near) do
			if c.crack then c.crack:Draw() end
		end
		render.SetStencilEnable(false)
	end

	local WALL_RANGE = 4096
	local WALL_TOP, WALL_BAND, WALL_WATERLINE, WALL_BOTTOM = { 1, 1, 1, 0.95 }, { 0.85, 0.9, 0.95, 0.9 }, { 0.5, 0.6, 0.68, 0.8 }, { 0.36, 0.46, 0.54, 0.65 }
	local WALL_BAND_DEPTH = 1.5
	local WALL_ALBEDO, WALL_AMBIENT_FILL = 0.29, 0.5
	local WALL_VERTEX_SCALE = 0.5
	local WALL_LIGHT_CELL, WALL_LIGHT_LIFT = 16, 8
	local WALL_MAX_VERTS = 32000
	local WALL_MAT = CreateMaterial("borealis_ice_wall", "UnlitGeneric", {
		["$basetexture"] = "vgui/white",
		["$vertexcolor"] = 1,
		["$vertexalpha"] = 1,
		["$translucent"] = 1,
		["$nocull"] = 1,
	})
	local wallMeshes = {}
	local wallColor = Vector(1, 1, 1)

	local function wallLight(x, y, z, cache)
		local key = floor(x / WALL_LIGHT_CELL) .. "," .. floor(y / WALL_LIGHT_CELL)
		local l = cache[key]
		if l then return l end

		local pos = Vector(x, y, z + WALL_LIGHT_LIFT)
		local a, d = render.ComputeLighting(pos, UP), render.ComputeDynamicLighting(pos, UP)
		l = { max(a.x - d.x, 0), max(a.y - d.y, 0), max(a.z - d.z, 0) }
		cache[key] = l

		return l
	end

	local function onIce(x, y, z)
		return bit.band(util.PointContents(Vector(x, y, z - 1)), CONTENTS_WATER) ~= 0
	end

	local function encode(v)
		v = math.Clamp(v, 0, 1)

		return (v <= 0.0031308 and v * 12.92 or 1.055 * v ^ (1 / 2.4) - 0.055) * 255
	end

	local wallPosition = Vector()

	local function wallVertex(x, y, z, albedo, light)
		wallPosition:SetUnpacked(x, y, z)
		mesh.Position(wallPosition)
		mesh.Color(encode(albedo[1] * light[1]), encode(albedo[2] * light[2]), encode(albedo[3] * light[3]), albedo[4] * 255)
		mesh.AdvanceVertex()
	end

	local function wallQuad(ax, ay, bx, by, z0, z1, c0, c1, la, lb)
		wallVertex(ax, ay, z0, c0, la)
		wallVertex(bx, by, z0, c0, lb)
		wallVertex(bx, by, z1, c1, lb)
		wallVertex(ax, ay, z0, c0, la)
		wallVertex(bx, by, z1, c1, lb)
		wallVertex(ax, ay, z1, c1, la)
	end

	local WALL_SEGMENT_VERTS = 18

	local function writeWalls(msh, segments, count, mean)
		mesh.Begin(msh, MATERIAL_TRIANGLES, count * WALL_SEGMENT_VERTS / 3)
		for i = 1, count do
			local s = segments[i]
			local ax, ay, bx, by, z = s[1], s[2], s[3], s[4], s[5]
			local la, lb = {}, {}
			for c = 1, 3 do
				la[c], lb[c] = s[6][c] / mean[c] * WALL_VERTEX_SCALE, s[7][c] / mean[c] * WALL_VERTEX_SCALE
			end
			local top, bottom = z + ice.HEIGHT_OFFSET, z - ice.THICKNESS
			local band = top - WALL_BAND_DEPTH
			wallQuad(ax, ay, bx, by, top, band, WALL_TOP, WALL_BAND, la, lb)
			wallQuad(ax, ay, bx, by, band, z, WALL_BAND, WALL_WATERLINE, la, lb)
			wallQuad(ax, ay, bx, by, z, bottom, WALL_WATERLINE, WALL_BOTTOM, la, lb)
		end
		mesh.End()
	end

	local function buildWalls(vt)
		local g = breaks.TileGeometry(vt)
		local x0, y0 = vt.tx * TILE, vt.ty * TILE
		local x1, y1 = x0 + TILE, y0 + TILE
		local segments = {}
		for _, rm in ipairs(g.rims) do
			local ax, ay, bx, by = clipSegment(rm[1], rm[2], rm[3], rm[4], x0, y0, x1, y1)
			if ax and onIce((ax + bx) * 0.5 - rm[6], (ay + by) * 0.5 - rm[7], rm[5]) then
				segments[#segments + 1] = { ax, ay, bx, by, rm[5] }
			end
		end

		local count = min(#segments, floor(WALL_MAX_VERTS / WALL_SEGMENT_VERTS))
		if count == 0 then return end

		local lights, mean = {}, { 0, 0, 0 }
		for i = 1, count do
			local s = segments[i]
			s[6], s[7] = wallLight(s[1], s[2], s[5], lights), wallLight(s[3], s[4], s[5], lights)
			for c = 1, 3 do
				mean[c] = mean[c] + s[6][c] + s[7][c]
			end
		end
		for c = 1, 3 do
			mean[c] = max(mean[c] / (count * 2), 1e-3)
		end

		local msh = Mesh(WALL_MAT)
		local ok, err = pcall(writeWalls, msh, segments, count, mean)
		if ok then return msh, mean, segments, count end

		pcall(mesh.End)
		msh:Destroy()
		ErrorNoHalt("[borealis] ice walls failed: " .. tostring(err) .. "\n")
	end

	local function writeWallDepth(msh, segments, count)
		mesh.Begin(msh, MATERIAL_TRIANGLES, count * 2)
		for i = 1, count do
			local s = segments[i]
			local top, bottom = s[5] + ice.HEIGHT_OFFSET, s[5] - ice.THICKNESS
			for _, v in ipairs({ { s[1], s[2], top }, { s[3], s[4], top }, { s[3], s[4], bottom }, { s[1], s[2], top }, { s[3], s[4], bottom }, { s[1], s[2], bottom } }) do
				wallPosition:SetUnpacked(v[1], v[2], v[3])
				mesh.Position(wallPosition)
				mesh.AdvanceVertex()
			end
		end
		mesh.End()
	end

	local function destroyWall(w)
		if w.mesh then w.mesh:Destroy() end
		if w.depth then w.depth:Destroy() end
	end

	local drawnWalls = {}

	local function drawWalls()
		table.Empty(drawnWalls)
		if not shaderpack.ViewAllowed() or not ice.Active() then return end

		local tiles = breaks.VisualTiles()
		for key, w in pairs(wallMeshes) do
			if not tiles[key] then
				destroyWall(w)
				wallMeshes[key] = nil
			end
		end
		if not next(tiles) then return end

		local eye = EyePos()
		local foliage = shaderpack.foliage
		local scale = foliage and foliage.WorldLightScale and foliage.WorldLightScale() or 1
		local amb = render.GetAmbientLightColor()
		local k = WALL_ALBEDO / WALL_VERTEX_SCALE
		render.OverrideAlphaWriteEnable(true, false)
		for key, vt in pairs(tiles) do
			local cx, cy = (vt.tx + 0.5) * TILE, (vt.ty + 0.5) * TILE
			if (cx - eye.x) ^ 2 + (cy - eye.y) ^ 2 < WALL_RANGE * WALL_RANGE then
				local serial = breaks.TileGeometry(vt).holeSerial
				local w = wallMeshes[key]
				if not w or w.serial ~= serial then
					if w then destroyWall(w) end
					local msh, mean, segments, count = buildWalls(vt)
					w = { serial = serial, mesh = msh, mean = mean, segments = segments, count = count }
					wallMeshes[key] = w
				end
				if w.mesh then
					local m = w.mean
					wallColor:SetUnpacked(
						k * (m[1] * scale + amb.x * WALL_AMBIENT_FILL),
						k * (m[2] * scale + amb.y * WALL_AMBIENT_FILL),
						k * (m[3] * scale + amb.z * WALL_AMBIENT_FILL)
					)
					WALL_MAT:SetVector("$color", wallColor)
					render.SetMaterial(WALL_MAT)
					w.mesh:Draw()
					drawnWalls[#drawnWalls + 1] = w
				end
			end
		end
		render.OverrideAlphaWriteEnable(false, false)
	end

	breaks.DrawWalls = drawWalls

	function breaks.DrawWallDepth(mat)
		if #drawnWalls == 0 then return end

		render.SetMaterial(mat)
		for _, w in ipairs(drawnWalls) do
			if w.depth == nil then
				local msh = Mesh(mat)
				local ok, err = pcall(writeWallDepth, msh, w.segments, w.count)
				if ok then
					w.depth = msh
				else
					pcall(mesh.End)
					msh:Destroy()
					w.depth = false
					ErrorNoHalt("[borealis] ice wall depth failed: " .. tostring(err) .. "\n")
				end
			end
			if w.depth then w.depth:Draw() end
		end
	end

	hook.Add("PostDrawTranslucentRenderables", "borealis_ice_walls", function(depth, skybox, skybox3d)
		if depth or skybox or skybox3d then return end

		local water = shaderpack.surfacewater
		if water and water.active then return end

		drawWalls()
	end)

	local ATLAS_SCALE = 2
	local ATLAS_COLUMNS = 4
	local ATLAS_CHANNELS = 3
	local ATLAS_SLOTS = ATLAS_COLUMNS * ATLAS_COLUMNS * ATLAS_CHANNELS
	local ATLAS_STRIDE = TILE * ATLAS_SCALE + 2
	local ATLAS_SIZE = ATLAS_COLUMNS * ATLAS_STRIDE
	local ATLAS_RANGE = 4096
	local FIELD_RANGE, FIELD_EDGE = 4, 0.5
	local RIM_LINE = 1.2
	local BATCH = 600
	local MAX_RECORD_MESH_VERTS = 400000
	local MAX_TILE_RECORDS = 192
	local MAX_FULL_DRAWS = 1
	local SETTLE_DELAY = 1
	local ATLAS_MAT = CreateMaterial("borealis_ice_atlas_draw", "UnlitGeneric", {
		["$basetexture"] = "vgui/white",
		["$vertexcolor"] = 1,
		["$vertexalpha"] = 1,
	})
	local atlasRT
	local keySlot, slotKey, slotSerial, readySlot = {}, {}, {}, {}

	local function atlasTexture()
		if atlasRT == nil then
			atlasRT = GetRenderTargetEx("borealis_ice_breaks_" .. ATLAS_SIZE, ATLAS_SIZE, ATLAS_SIZE, RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_NONE, 4 + 8 + 256 + 512, 0, IMAGE_FORMAT_RGBA8888)
			if shaderpack.UsableRT(atlasRT, ATLAS_SIZE, ATLAS_SIZE) then
				render.PushRenderTarget(atlasRT)
				render.Clear(255, 255, 255, 255)
				render.PopRenderTarget()
			else
				atlasRT = false
			end
		end

		return atlasRT or nil
	end

	breaks.AtlasTexture = atlasTexture

	local function slotOrigin(slot)
		local cell = floor(slot / ATLAS_CHANNELS)

		return cell % ATLAS_COLUMNS * ATLAS_STRIDE, floor(cell / ATLAS_COLUMNS) * ATLAS_STRIDE, slot % ATLAS_CHANNELS
	end

	function breaks.AtlasUV(slot, tx, ty, x, y)
		local sx, sy, channel = slotOrigin(slot)

		return channel + (sx + 1 + (x - tx * TILE) * ATLAS_SCALE) / ATLAS_SIZE, (sy + 1 + (y - ty * TILE) * ATLAS_SCALE) / ATLAS_SIZE
	end

	function breaks.AtlasSlots()
		return readySlot
	end

	local channel = 0
	local atlasPosition = Vector()

	local function vertex(x, y, v)
		atlasPosition:SetUnpacked(x * ATLAS_SCALE + 1, y * ATLAS_SCALE + 1, 0)
		mesh.Position(atlasPosition)
		if channel == 0 then
			mesh.Color(v, 255, 255, 255)
		elseif channel == 1 then
			mesh.Color(255, v, 255, 255)
		else
			mesh.Color(255, 255, v, 255)
		end
		mesh.AdvanceVertex()
	end

	local function clearVertex(x, y)
		atlasPosition:SetUnpacked(x, y, 0)
		mesh.Position(atlasPosition)
		mesh.Color(channel == 0 and 255 or 0, channel == 1 and 255 or 0, channel == 2 and 255 or 0, 0)
		mesh.AdvanceVertex()
	end

	local CAP_SIDES = 6
	local CAP = ROTATIONS[CAP_SIDES]
	local SEGMENT_VERTS = 12 + CAP_SIDES / 2 * 3 * 2

	local function fieldSegment(ax, ay, bx, by, hw)
		local dx, dy = bx - ax, by - ay
		local l = max(sqrt(dx * dx + dy * dy), 1e-3)
		local reach = hw + FIELD_RANGE * FIELD_EDGE
		local nx, ny = -dy / l * reach, dx / l * reach
		local core = floor(max(FIELD_EDGE - hw / FIELD_RANGE, 0) * 255 + 0.5)
		vertex(ax, ay, core)
		vertex(bx, by, core)
		vertex(bx + nx, by + ny, 255)
		vertex(ax, ay, core)
		vertex(bx + nx, by + ny, 255)
		vertex(ax + nx, ay + ny, 255)
		vertex(ax, ay, core)
		vertex(bx - nx, by - ny, 255)
		vertex(bx, by, core)
		vertex(ax, ay, core)
		vertex(ax - nx, ay - ny, 255)
		vertex(bx - nx, by - ny, 255)
		for e = 0, 1 do
			local cx, cy = e == 0 and ax or bx, e == 0 and ay or by
			local px, py = e == 0 and nx or -nx, e == 0 and ny or -ny
			for _ = 1, CAP_SIDES / 2 do
				local qx, qy = px * CAP[1] - py * CAP[2], px * CAP[2] + py * CAP[1]
				vertex(cx, cy, core)
				vertex(cx + px, cy + py, 255)
				vertex(cx + qx, cy + qy, 255)
				px, py = qx, qy
			end
		end
	end

	local function writeSegments(segs, first, last, ox, oy)
		for i = first, last do
			local sg = segs[i]
			fieldSegment(sg[1] - ox, sg[2] - oy, sg[3] - ox, sg[4] - oy, sg[5] * 0.5)
		end
	end

	local function drawSegments(segs, ox, oy)
		for first = 1, #segs, BATCH do
			local last = min(first + BATCH - 1, #segs)
			mesh.Begin(MATERIAL_TRIANGLES, (last - first + 1) * SEGMENT_VERTS / 3)
			writeSegments(segs, first, last, ox, oy)
			mesh.End()
		end
	end

	local recordMeshes = {}
	local recordMeshVerts = 0

	local function dropRecordMesh(r)
		local m = recordMeshes[r]
		if not m then return end

		for ch = 0, ATLAS_CHANNELS - 1 do
			if m[ch] then m[ch]:Destroy() end
		end
		recordMeshVerts = recordMeshVerts - m.verts
		recordMeshes[r] = nil
	end

	local function recordMesh(r)
		local m = recordMeshes[r]
		if m and m.segs ~= r.segs then
			dropRecordMesh(r)
			m = nil
		end
		if not m then
			m = { segs = r.segs, verts = 0 }
			recordMeshes[r] = m
		end

		local msh = m[channel]
		local verts = #r.segs * SEGMENT_VERTS
		if msh == nil and verts > 0 and recordMeshVerts + verts <= MAX_RECORD_MESH_VERTS then
			m.verts = m.verts + verts
			recordMeshVerts = recordMeshVerts + verts
			msh = Mesh(ATLAS_MAT)
			local ok, err = pcall(function()
				mesh.Begin(msh, MATERIAL_TRIANGLES, #r.segs * SEGMENT_VERTS / 3)
				writeSegments(r.segs, 1, #r.segs, r.x, r.y)
				mesh.End()
			end)
			if not ok then
				pcall(mesh.End)
				msh:Destroy()
				msh = false
				ErrorNoHalt("[borealis] ice crack mesh failed: " .. tostring(err) .. "\n")
			end
			m[channel] = msh
		end

		return msh
	end

	local function sweepRecordMeshes(near)
		for r in pairs(recordMeshes) do
			if records[r.id] ~= r or r.segs ~= recordMeshes[r].segs or not near[r] then dropRecordMesh(r) end
		end
	end

	local tileStarted, shifted = false, false
	local shift = Matrix()
	local shiftVector = Vector()

	local slotDrawn, slotHole, slotStale, slotChanged = {}, {}, {}, {}

	local function drawRecord(r, ox, oy)
		local msh = recordMesh(r)
		if msh then
			shiftVector:SetUnpacked((r.x - ox) * ATLAS_SCALE, (r.y - oy) * ATLAS_SCALE, 0)
			shift:SetTranslation(shiftVector)
			cam.PushModelMatrix(shift)
			shifted = true
			msh:Draw()
			cam.PopModelMatrix()
			shifted = false
		else
			drawSegments(r.segs, ox, oy)
		end
	end

	local function newestRecords(vt)
		local out = {}
		for i = #vt.records, 1, -1 do
			if #out >= MAX_TILE_RECORDS then break end

			out[#out + 1] = vt.records[i]
		end

		return out
	end

	local function drawTile(slot, vt, full)
		local g = breaks.TileGeometry(vt)
		local sx, sy, ch = slotOrigin(slot)
		local ox, oy = vt.tx * TILE, vt.ty * TILE
		local drawn = slotDrawn[slot]
		local current = newestRecords(vt)

		local pending, stale = {}, false
		if full or not drawn then
			full, drawn = true, {}
			pending = current
		else
			for _, r in ipairs(current) do
				if drawn[r] ~= r.segs then
					if drawn[r] then stale = true end
					pending[#pending + 1] = r
				end
			end
		end

		local rimsChanged = slotHole[slot] ~= g.holeSerial
		if rimsChanged and not full and slotHole[slot] then stale = true end

		render.SetViewPort(sx, sy, ATLAS_STRIDE, ATLAS_STRIDE)
		cam.Start2D()
		tileStarted = true
		channel = ch
		render.SetMaterial(ATLAS_MAT)
		if full then
			render.OverrideBlend(true, BLEND_ONE, BLEND_ONE, BLENDFUNC_MAX, BLEND_ONE, BLEND_ONE, BLENDFUNC_MAX)
			mesh.Begin(MATERIAL_QUADS, 1)
			clearVertex(0, 0)
			clearVertex(ATLAS_STRIDE, 0)
			clearVertex(ATLAS_STRIDE, ATLAS_STRIDE)
			clearVertex(0, ATLAS_STRIDE)
			mesh.End()
		end
		render.OverrideBlend(true, BLEND_ONE, BLEND_ONE, BLENDFUNC_MIN, BLEND_ONE, BLEND_ONE, BLENDFUNC_MIN)

		for _, r in ipairs(pending) do
			drawRecord(r, ox, oy)
			drawn[r] = r.segs
		end

		if full or rimsChanged then
			local rims = {}
			for _, rm in ipairs(g.rims) do
				rims[#rims + 1] = { rm[1], rm[2], rm[3], rm[4], RIM_LINE }
			end
			drawSegments(rims, ox, oy)
		end

		render.OverrideBlend(false)
		cam.End2D()

		if not full and table.Count(drawn) > MAX_TILE_RECORDS then stale = true end

		slotDrawn[slot], slotHole[slot] = drawn, g.holeSerial
		slotStale[slot] = not full and (stale or slotStale[slot]) or nil
	end

	local function needsFull(slot, vt)
		local drawn = slotDrawn[slot]
		if not drawn then return true end

		local present = {}
		for _, r in ipairs(vt.records) do
			present[r] = true
		end
		for r in pairs(drawn) do
			if not present[r] then return true end
		end

		return false
	end

	local wanted = {}
	local sweptGeneration = 0
	local function byDistance(a, b)
		return a.d < b.d
	end

	local function updateAtlas()
		local tiles = breaks.VisualTiles()
		if not next(tiles) and not next(keySlot) then return end

		local rt = atlasTexture()
		if not rt then return end

		local eye = EyePos()
		table.Empty(wanted)
		for key, vt in pairs(tiles) do
			local dx, dy = (vt.tx + 0.5) * TILE - eye.x, (vt.ty + 0.5) * TILE - eye.y
			local d = dx * dx + dy * dy
			if d < ATLAS_RANGE * ATLAS_RANGE then wanted[#wanted + 1] = { key = key, vt = vt, d = d } end
		end
		table.sort(wanted, byDistance)
		for i = #wanted, ATLAS_SLOTS + 1, -1 do
			wanted[i] = nil
		end

		local keep = {}
		local keysChanged = false
		for _, w in ipairs(wanted) do
			keep[w.key] = true
			if not keySlot[w.key] then keysChanged = true end
		end

		if keysChanged or sweptGeneration ~= visualGeneration then
			sweptGeneration = visualGeneration
			local near = {}
			for _, w in ipairs(wanted) do
				for _, r in ipairs(w.vt.records) do
					near[r] = true
				end
			end
			sweepRecordMeshes(near)
		end
		for key, slot in pairs(keySlot) do
			if not keep[key] then
				keySlot[key] = nil
				slotKey[slot] = nil
				readySlot[key] = nil
			end
		end

		local pushed = false
		local fullDraws = MAX_FULL_DRAWS
		local now = RealTime()
		for _, w in ipairs(wanted) do
			local slot = keySlot[w.key]
			if not slot then
				for s = 0, ATLAS_SLOTS - 1 do
					if not slotKey[s] then
						slot = s
						break
					end
				end
				keySlot[w.key], slotKey[slot] = slot, w.key
				slotSerial[slot], slotDrawn[slot], slotHole[slot], slotStale[slot] = nil, nil, nil, nil
			end

			local serial = breaks.TileSerial(w.key)
			local changed = slotSerial[slot] ~= serial
			local full
			if changed then
				full = needsFull(slot, w.vt)
			elseif slotStale[slot] and now - slotChanged[slot] >= SETTLE_DELAY then
				full = true
			end

			if (changed or full) and (not full or fullDraws > 0) then
				if full then fullDraws = fullDraws - 1 end
				if not pushed then
					render.PushRenderTarget(rt)
					pushed = true
				end
				tileStarted, shifted = false, false
				local ok, err = pcall(drawTile, slot, w.vt, full)
				if not ok then
					pcall(mesh.End)
					if shifted then cam.PopModelMatrix() end
					render.OverrideBlend(false)
					if tileStarted then cam.End2D() end
					slotStale[slot] = nil
					ErrorNoHalt("[borealis] ice atlas tile failed: " .. tostring(err) .. "\n")
				end
				if changed then slotChanged[slot] = now end
				slotSerial[slot] = serial
				readySlot[w.key] = slot
			end
		end

		if pushed then
			render.SetViewPort(0, 0, ATLAS_SIZE, ATLAS_SIZE)
			render.PopRenderTarget()
		end
	end

	hook.Add("PreRender", NET, function()
		if #list > 0 or next(keySlot) then updateAtlas() end
	end)

	net.Receive(NET, function()
		local msg = net.ReadUInt(2)
		if msg == MSG_RESET then
			clear()

			return
		end

		for _ = 1, net.ReadUInt(8) do
			if msg == MSG_ADD then
				local r = readRecord()
				local old = records[r.id]
				if old then remove(old) end
				add(r)
			elseif msg == MSG_UPDATE then
				local id, q = net.ReadUInt(24), net.ReadUInt(16)
				local r = records[id]
				if r then setEnergy(r, q) end
			else
				local r = records[net.ReadUInt(24)]
				if r then remove(r) end
			end
		end
	end)

	local nextClientRebuild = 0

	hook.Add("Think", NET, function()
		local now = RealTime()
		if dirty and now >= nextClientRebuild then
			nextClientRebuild = now + REBUILD_INTERVAL
			wakeBox = nil
			rebuildPhysics()
		end
	end)

	return
end

util.AddNetworkString(NET)

local nextId = 0
local pendingAdd, pendingUpdate, pendingRemove = {}, {}, {}
local syncs = {}
local nextRebuild, nextRefreeze = 0, 0
local REBUILD_SHARE = 0.1
local tokens, lastRefill, quietUntil = 0, 0, 0

local function allowChange()
	local now = SysTime()
	if now < quietUntil then return false end

	local rate = breaks.rate_cvar:GetFloat()
	if rate <= 0 then return true end

	tokens = min(rate, tokens + (now - lastRefill) * rate)
	lastRefill = now
	if tokens < 1 then return false end

	tokens = tokens - 1

	return true
end

local function sendBatch(msg, items, write, send)
	for first = 1, #items, CHUNK do
		local last = min(first + CHUNK - 1, #items)
		net.Start(NET)
		net.WriteUInt(msg, 2)
		net.WriteUInt(last - first + 1, 8)
		for i = first, last do
			write(items[i])
		end
		send()
	end
end

local function flush()
	if #pendingAdd > 0 then
		sendBatch(MSG_ADD, pendingAdd, writeRecord, net.Broadcast)
		pendingAdd = {}
	end

	if next(pendingUpdate) then
		local items = {}
		for _, r in pairs(pendingUpdate) do
			if records[r.id] == r then items[#items + 1] = r end
		end
		sendBatch(MSG_UPDATE, items, function(r)
			net.WriteUInt(r.id, 24)
			net.WriteUInt(r.q, 16)
		end, net.Broadcast)
		pendingUpdate = {}
	end

	if #pendingRemove > 0 then
		sendBatch(MSG_REMOVE, pendingRemove, function(id) net.WriteUInt(id, 24) end, net.Broadcast)
		pendingRemove = {}
	end
end

local function syncStep()
	for ply, cursor in pairs(syncs) do
		if not IsValid(ply) then
			syncs[ply] = nil
			continue
		end

		local items = {}
		for _, r in ipairs(list) do
			if r.id > cursor then
				items[#items + 1] = r
				if #items >= CHUNK then break end
			end
		end

		if #items == 0 then
			syncs[ply] = nil
			continue
		end

		sendBatch(MSG_ADD, items, writeRecord, function() net.Send(ply) end)
		syncs[ply] = items[#items].id
	end
end

local function opened(before, r)
	if before >= 1 or breaks.Field(r.x, r.y, r.z) < 1 then return end

	local pos = Vector(r.x, r.y, r.z + ice.HEIGHT_OFFSET)
	sound.Play(BREAK_SOUNDS[math.random(#BREAK_SOUNDS)], pos, 80, math.random(70, 85))

	local data = EffectData()
	data:SetOrigin(pos)
	data:SetScale(math.Clamp(r.radius / 6, 4, 24))
	util.Effect("watersplash", data, true, true)
end

local function kindOf(dmgType)
	if bit.band(dmgType, DMG_BLAST) ~= 0 then return BLAST end
	if bit.band(dmgType, bit.bor(DMG_CLUB, DMG_SLASH)) ~= 0 then return MELEE end
	if bit.band(dmgType, bit.bor(DMG_BULLET, DMG_BUCKSHOT, DMG_AIRBOAT, DMG_SNIPER)) ~= 0 then return BULLET end
end

function breaks.Hit(ent, kind, pos, damage, force)
	local spec = KINDS[kind]
	local q = math.Clamp(floor(damage * spec.energy * ENERGY_UNIT + 0.5), 0, 65535)
	if q == 0 then return end

	local _, maxs = ent:WorldSpaceAABB()
	local x, y = floor(pos.x + 0.5), floor(pos.y + 0.5)
	local z = floor((ent.top or maxs.z) - ice.HEIGHT_OFFSET + 0.5)
	local tick = engine.TickCount()

	if kind ~= MELEE then
		local reach = kind == BULLET and BULLET_MERGE or BLAST_MERGE
		local bucket = tiles[tileKey(floor(x / TILE), floor(y / TILE))]
		for _, r in ipairs(bucket or {}) do
			local dx, dy = r.x - x, r.y - y
			if r.kind == kind and r.z == z and dx * dx + dy * dy <= reach * reach then
				if kind == BLAST then
					if r.tick == tick then return end
				else
					if not allowChange() then return end

					local before = breaks.Field(r.x, r.y, r.z)
					setEnergy(r, min(r.q + q, 65535))
					pendingUpdate[r.id] = r
					opened(before, r)

					return
				end
			end
		end
	end

	if not allowChange() then return end

	local fx, fy = 0, 0
	local len = force:Length()
	if kind == BULLET and len > 0 then
		fx, fy = math.Clamp(math.Round(force.x / len * 127), -127, 127), math.Clamp(math.Round(force.y / len * 127), -127, 127)
	end

	local radius = spec.radius
	if kind == BLAST then
		radius = math.Clamp(floor(spec.radius * sqrt(damage / spec.reference) + 0.5), BLAST_RADIUS_MIN, BLAST_RADIUS_MAX)
	end

	nextId = nextId % 16777215 + 1
	local r = { id = nextId, kind = kind, x = x, y = y, z = z, q = q, radius = radius, dx = fx, dy = fy, seed = math.random(0, 65535), born = CurTime(), tick = tick }
	local before = breaks.Field(x, y, z)
	add(r)
	pendingAdd[#pendingAdd + 1] = r
	opened(before, r)
end

local function blocked(r)
	local top, bottom = r.z + ice.HEIGHT_OFFSET, r.z - ice.THICKNESS
	for _, e in ipairs(ents.FindInBox(Vector(r.x0, r.y0, r.z - SWIM_DEPTH), Vector(r.x1, r.y1, top + WAKE_HEIGHT))) do
		if e:GetClass() ~= CLASS then
			local mins, maxs = e:WorldSpaceAABB()
			if e:IsPlayer() and e:Alive() or e:IsNPC() then
				if mins.z < r.z then return true end
			elseif e:GetMoveType() == MOVETYPE_VPHYSICS then
				local phys = e:GetPhysicsObject()
				if IsValid(phys) and phys:IsMoveable() and mins.z < top and maxs.z > bottom then return true end
			end
		end
	end

	return false
end

local function refreeze(now)
	local delay = REFREEZE:GetFloat()
	local over = #list - MAX_RECORDS
	local gone = {}
	for _, r in ipairs(list) do
		local expired = delay > 0 and now - r.born >= delay
		if (expired or over > 0) and not blocked(r) then
			gone[#gone + 1] = r
			over = over - 1
		end
	end

	for _, r in ipairs(gone) do
		remove(r)
		pendingRemove[#pendingRemove + 1] = r.id
	end
end

local function wake()
	local box = wakeBox
	wakeBox = nil
	if not box then return end

	for _, e in ipairs(ents.FindInBox(Vector(box[1], box[2], box[3]), Vector(box[4], box[5], box[6]))) do
		if e:GetClass() ~= CLASS then
			local phys = e:GetPhysicsObject()
			if IsValid(phys) then phys:Wake() end
		end
	end
end

function breaks.Reset()
	clear()
	wakeBox = nil
	pendingAdd, pendingUpdate, pendingRemove = {}, {}, {}
	for ply in pairs(syncs) do
		syncs[ply] = 0
	end

	net.Start(NET)
	net.WriteUInt(MSG_RESET, 2)
	net.Broadcast()
end

local function damagePosition(ent, dmg)
	local pos = dmg:GetDamagePosition()
	if not pos:IsZero() then return pos end

	local attacker = dmg:GetAttacker()
	if not IsValid(attacker) or not attacker.GetAimVector then return end

	local start = attacker:EyePos()
	local tr = util.TraceLine({
		start = start,
		endpos = start + attacker:GetAimVector() * AIM_REACH,
		filter = function(e) return e == ent end,
		ignoreworld = true,
	})
	if tr.Entity == ent then return tr.HitPos end
end

hook.Add("EntityTakeDamage", NET, function(ent, dmg)
	if ent:GetClass() ~= CLASS or not breaks.breakable_cvar:GetBool() then return end

	local kind = kindOf(dmg:GetDamageType())
	if not kind then return end

	local pos = damagePosition(ent, dmg)
	if pos then breaks.Hit(ent, kind, pos, dmg:GetDamage(), dmg:GetDamageForce()) end
end)

hook.Add("Think", NET, function()
	local now = CurTime()
	if #list > 0 and now >= nextRefreeze then
		nextRefreeze = now + REFREEZE_INTERVAL
		refreeze(now)
	end

	flush()
	if next(syncs) then syncStep() end

	if dirty and now >= nextRebuild then
		nextRebuild = now + REBUILD_INTERVAL
		local start = SysTime()
		rebuildPhysics()
		local done = SysTime()
		quietUntil = done + (done - start) * (1 / REBUILD_SHARE - 1)
		wake()
	end
end)

shaderpack.OnPlayerReady(NET, function(ply)
	syncs[ply] = 0
end)
