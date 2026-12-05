local menu, bench = shaderpack.menu, shaderpack.bench
if not (menu and menu.ui and bench) then return end

local ui = menu.ui
local COL, CASE, FONT, H, SOUND = ui.COL, ui.CASE, ui.FONT, ui.H, ui.SOUND
local px, rect, text, say, section, leader = ui.px, ui.rect, ui.text, ui.say, ui.section, ui.leader

local TAG = "borealis_bench_hud"
local RUN_W, RUN_H = 720, 200
local RESULT_W, RESULT_H = 960, 820
local SIDE, TOP, BOTTOM = 16, 16, 62
local MARGIN = 24
local KEY_W, KEY_H = 124, 40
local BAR_SEGMENTS = 20

local PHASES = { settle = "LETTING THE SCENE SETTLE", frame = "WHOLE FRAME", effects = "EACH EFFECT ALONE" }
local MIN_MS = 0.01

local function remaining(sec)
	sec = math.max(0, math.floor(sec))
	if sec >= 60 then return string.format("%dM %02dS", math.floor(sec / 60), sec % 60) end

	return sec .. "S"
end

local function worstFrame(r)
	local worst = 0
	for _, v in ipairs(r.frame) do
		worst = math.max(worst, v)
	end

	return worst
end

local CONDITION = {}

function CONDITION:Init()
	self:SetText("")
end

function CONDITION:Paint(w, h)
	local r = self.Result
	local name = r.name:upper()
	local ms = string.format("%.1f MS", worstFrame(r))

	if self:IsActive() then
		rect(0, 0, w, h, COL.ink)
		text(name, FONT.body, px(8), h / 2, COL.screen, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
		text(ms, FONT.small, w - px(8), h / 2, COL.screen, TEXT_ALIGN_RIGHT, TEXT_ALIGN_CENTER)
		return
	end

	local hovered = self:IsHovered() and ui.ready()
	if hovered then rect(0, 0, w, h, COL.hover) end
	say(name, FONT.body, px(8), h / 2, hovered and COL.bright or COL.mid, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
	say(ms, FONT.small, w - px(8), h / 2, COL.dim, TEXT_ALIGN_RIGHT, TEXT_ALIGN_CENTER)
end

function CONDITION:DoClick()
	ui.playUI(SOUND.click, ui.CLICK_VOLUME)
	self:OnPress()
end

vgui.Register("BorealisBenchCondition", CONDITION, "DButton")

local HUD = {}

function HUD:Init()
	self.TTY = { start = 0, used = 0 }
	self.Opened = RealTime()
	self.Selected = 1
	self:SetMouseInputEnabled(false)
	self:SetKeyboardInputEnabled(false)
	self:Build()
	ui.playUI(SOUND.onShort, ui.ON_VOLUME)
end

function HUD:Build()
	for _, child in ipairs(self:GetChildren()) do
		child:Remove()
	end

	local state = bench.state
	self.State = state
	self.TTY.start = RealTime() + (self.Built and 0.04 or 0.32)
	self.Built = true
	self.Help = nil

	local big = state == "done" and bench.results ~= nil
	local sw, sh = px(big and RESULT_W or RUN_W), px(big and RESULT_H or RUN_H)
	local w, h = sw + px(SIDE) * 2, sh + px(TOP) + px(BOTTOM)
	self:SetSize(w, h)
	self:SetPos(math.floor((ScrW() - w) / 2), px(MARGIN))

	self.ScreenX, self.ScreenY, self.ScreenW, self.ScreenH = px(SIDE), px(TOP), sw, sh
	local pad = px(24)
	self.ContentX, self.ContentY, self.ContentW = self.ScreenX + pad, self.ScreenY + px(18), sw - pad * 2
	self.PromptY = self.ScreenY + sh - px(16) - H.small
	self.KeyY = self.ScreenY + sh + px(14)

	if state == "running" then return end

	self:MakePopup()
	self:SetKeyboardInputEnabled(false)

	local offW = px(84)
	local off = vgui.Create("BorealisKey", self)
	off:Setup("Off", function() self:Close() end, CASE.orange, "Close")
	off:SetPos(w - px(SIDE) - offW, self.KeyY)
	off:SetSize(offW, px(KEY_H))

	if not big then return end

	local copy = vgui.Create("BorealisKey", self)
	copy:Setup("Copy", function()
		ui.playUI(SOUND.click, ui.CLICK_VOLUME)
		SetClipboardText(bench.text or "")
		self.Copied = true
	end, nil, function() return self.Copied and "Copied" or "Copy results to the clipboard" end)
	copy:SetPos(w - px(SIDE) - offW - px(10) - px(KEY_W), self.KeyY)
	copy:SetSize(px(KEY_W), px(KEY_H))

	local railW, railH = px(220), H.body + px(18)
	self.RailW = railW
	self.TableY = self.ContentY + H.small + px(22)
	for i, r in ipairs(bench.results.conditions) do
		local button = vgui.Create("BorealisBenchCondition", self)
		button.Result = r
		button.BorealisHelp = "Show " .. r.name .. " results"
		button.IsActive = function() return self.Selected == i end
		button.OnPress = function()
			if self.Selected ~= i then self.TTY.start = RealTime() + 0.04 end
			self.Selected = i
		end
		button:SetPos(self.ContentX, self.TableY + (i - 1) * (railH + px(4)))
		button:SetSize(railW, railH)
	end

	local peak = 0
	for _, r in ipairs(bench.results.conditions) do
		for _, row in ipairs(r.rows) do
			peak = math.max(peak, row.worst)
		end
	end
	self.Peak = peak
end

function HUD:Close()
	if self.Closing then return end

	self.Closing = RealTime()
	self:SetMouseInputEnabled(false)
	ui.playUI(SOUND.off, ui.OFF_VOLUME)
end

function HUD:Think()
	if self.State ~= bench.state then self:Build() end

	if self.Closing and RealTime() - self.Closing > 0.3 then
		self:Remove()
	end
end

function HUD:Power()
	if self.Closing then return math.Clamp((RealTime() - self.Closing) / 0.2, 0, 1) end

	return 1 - math.Clamp((RealTime() - self.Opened - 0.08) / 0.28, 0, 1)
end

function HUD:DrawCasing(w, h)
	surface.DisableClipping(true)
	rect(px(6), px(6), w, h, CASE.shadow)
	surface.DisableClipping(false)

	rect(0, 0, w, h, CASE.body)
	surface.SetMaterial(ui.GRADIENT)
	surface.SetDrawColor(CASE.top)
	surface.DrawTexturedRect(0, 0, w, math.floor(h * 0.6))
	rect(0, 0, w, 1, CASE.edge)
	rect(0, 0, 1, h, CASE.edge)
	rect(w - 1, 0, 1, h, CASE.shade)
	rect(0, h - 1, w, 1, CASE.shade)

	local sx, sy, sw, sh = self.ScreenX, self.ScreenY, self.ScreenW, self.ScreenH
	local lip = px(6)
	rect(sx - lip, sy - lip, sw + lip * 2, sh + lip * 2, CASE.shade)
	rect(sx - lip, sy + sh + lip - 1, sw + lip * 2, 1, CASE.edge)
	rect(sx - px(3), sy - px(3), sw + px(6), sh + px(6), CASE.recess)

	ui.engrave("PERFORMANCE MONITOR", FONT.label, sx, self.KeyY + px(KEY_H) / 2, TEXT_ALIGN_LEFT)
end

function HUD:Bar(x, y, w, h, frac, col)
	local gap = px(3)
	local step = (w + gap) / BAR_SEGMENTS
	local filled = math.Round(math.Clamp(frac, 0, 1) * BAR_SEGMENTS)
	local f = ui.reveal(BAR_SEGMENTS)
	for i = 0, math.floor(BAR_SEGMENTS * f) - 1 do
		local sx = math.floor(x + i * step)
		rect(sx, y, math.floor(x + (i + 1) * step) - gap - sx, h, i < filled and col or COL.line)
	end
end

function HUD:PaintRunning()
	local p = bench.progress
	if not p then return end

	local x, y, cw = self.ContentX, self.ContentY, self.ContentW
	local eta = "ESTIMATING"
	local estimate = p.Remaining()
	if estimate then
		local now = RealTime()
		local shown = self.Eta
		if not shown or estimate < shown then
			shown = estimate
		else
			shown = shown - (now - self.EtaTime) * shown / estimate
		end
		self.Eta, self.EtaTime = shown, now
		eta = "ABOUT " .. remaining(shown) .. " LEFT"
	end
	section(x, y, cw, "BENCHMARK", eta)

	local ly = y + H.small + px(14)
	say((p.cond or ""):upper(), FONT.big, x, ly, COL.bright)
	say(p.view == "up" and "LOOKING UP" or "LOOKING AT THE HORIZON", FONT.small, x + cw, ly + H.big - H.small - px(8), COL.mid, TEXT_ALIGN_RIGHT)

	local my = ly + H.big + px(2)
	leader(x, my, cw, "MEASURING", PHASES[p.phase] or "")

	local by = my + H.body + px(12)
	self:Bar(x, by, cw, px(12), p.Done(), COL.ink)
end

function HUD:PaintMessage()
	local message = bench.message or {}
	local x, y, cw = self.ContentX, self.ContentY, self.ContentW
	section(x, y, cw, "BENCHMARK", bench.state == "refused" and "NOT STARTED" or "STOPPED", COL.amber)

	local ly = y + H.small + px(14)
	say((message[1] or ""):upper(), FONT.big, x, ly, COL.amber)
	say(message[2] or "", FONT.body, x, ly + H.big + px(6), COL.mid)
end

function HUD:PaintResults()
	local results = bench.results
	local r = results.conditions[self.Selected]
	local x, y, cw = self.ContentX, self.ContentY, self.ContentW
	section(x, y, cw, "RESULTS", string.format("%s  %dX%d  MSAA %d  HDR %s", results.map:upper(), results.width, results.height, results.msaa, results.hdr and "ON" or "OFF"))

	local gap = px(28)
	local tx = x + self.RailW + gap
	local tw = cw - self.RailW - gap
	local valW = px(84)
	local labW = px(230)
	local barX = tx + labW
	local barW = tw - labW - valW * 2 - px(16)
	local rowH = H.body + px(2)

	rect(x + self.RailW + math.floor(gap / 2), self.TableY, 1, self.PromptY - px(20) - self.TableY, COL.line)

	local hy = self.TableY
	say("MS PER FRAME", FONT.small, tx, hy, COL.dim)
	for vi, view in ipairs(bench.VIEWS) do
		say(view[1]:upper(), FONT.small, tx + tw - valW * (#bench.VIEWS - vi), hy, COL.dim, TEXT_ALIGN_RIGHT)
	end

	local function values(list, y, col)
		for vi, v in ipairs(list) do
			say(string.format("%.2f", v), FONT.body, tx + tw - valW * (#list - vi), y, v >= MIN_MS and col or COL.dim, TEXT_ALIGN_RIGHT)
		end
	end

	local fy = hy + H.small + px(10)
	say("WHOLE FRAME", FONT.body, tx, fy, COL.bright)
	values(r.frame, fy, COL.bright)
	say("BOREALIS TOTAL", FONT.body, tx, fy + rowH, COL.mid)
	values(r.total, fy + rowH, COL.mid)

	local ry = fy + rowH * 2 + px(8)
	local bottom = self.PromptY - px(20) - rowH * 2
	rect(tx, ry - px(5), tw, 1, COL.line)
	for i, row in ipairs(r.rows) do
		if row.worst < MIN_MS then break end
		if ry > bottom then
			local hidden = 0
			for j = i, #r.rows do
				if r.rows[j].worst >= MIN_MS then hidden = hidden + 1 end
			end
			say(string.format("+%d MORE IN THE COPIED RESULTS", hidden), FONT.small, tx, ry, COL.dim)
			break
		end

		say(row.name:upper(), FONT.body, tx, ry, COL.mid)
		self:Bar(barX, ry + math.floor(rowH * 0.3), barW, math.floor(rowH * 0.4), self.Peak > 0 and row.worst / self.Peak or 0, COL.ink)
		values(row.values, ry, COL.bright)
		ry = ry + rowH
	end
end

function HUD:PaintPrompt()
	local help = self.State == "running" and "Stay still and keep the game focused" or nil
	local hovered = vgui.GetHoveredPanel()
	while IsValid(hovered) and hovered ~= self do
		if hovered.BorealisHelp then
			help = hovered.BorealisHelp
			break
		end
		hovered = hovered:GetParent()
	end
	if isfunction(help) then help = help(hovered) end

	if help ~= self.Help then
		self.Help = help
		self.HelpStart = RealTime()
	end

	local cx, cw = self.ContentX, self.ContentW
	rect(cx, self.PromptY - px(8), cw, 1, COL.line)
	if not help then return end

	local str = "> " .. help:upper()
	local n = 2 + math.floor((RealTime() - self.HelpStart) * 120)
	local tw = text(str:sub(1, n), FONT.small, cx, self.PromptY, COL.ink)
	if n < #str or (RealTime() - self.HelpStart) % 1 < 0.55 then
		rect(cx + tw + px(3), self.PromptY + H.small * 0.2, H.small * 0.42, H.small * 0.62, COL.ink)
	end
end

function HUD:Paint(w, h)
	ui.useTTY(self.TTY)
	self:DrawCasing(w, h)
	rect(self.ScreenX, self.ScreenY, self.ScreenW, self.ScreenH, COL.screen)

	if self.State == "running" then
		self:PaintRunning()
	elseif self.State == "done" and bench.results then
		self:PaintResults()
	else
		self:PaintMessage()
	end

	self:PaintPrompt()
end

function HUD:PaintOver()
	if self.State == "running" then return end

	ui.screenPass(self, self.ScreenX, self.ScreenY, self.ScreenW, self.ScreenH, self:Power())
end

function HUD:OnRemove()
	hook.Remove("OnPauseMenuShow", TAG)
end

vgui.Register("BorealisBenchHUD", HUD, "EditablePanel")

hook.Add("BorealisBench", TAG, function(state)
	if state == "running" or not IsValid(menu.BenchHUD) or menu.BenchHUD.Closing then
		if IsValid(menu.BenchHUD) then menu.BenchHUD:Remove() end
		menu.BenchHUD = vgui.Create("BorealisBenchHUD")
	end

	hook.Add("OnPauseMenuShow", TAG, function()
		local hud = menu.BenchHUD
		if IsValid(hud) and hud.State ~= "running" and not hud.Closing then
			hud:Close()
			return false
		end
	end)
end)

hook.Add("OnScreenSizeChanged", TAG, function()
	if IsValid(menu.BenchHUD) then
		timer.Simple(0, function()
			if IsValid(menu.BenchHUD) then menu.BenchHUD:Build() end
		end)
	end
end)
