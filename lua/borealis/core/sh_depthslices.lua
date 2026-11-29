local MARK_PS, MARK_VS = "borealis_depthmark_ps30", "borealis_fog_vs30"
local COPY_PS, COPY_VS = "borealis_viewcopy_ps30", "borealis_passthrough_vs30"

if SERVER then
	shaderpack.AddResources({ MARK_VS, MARK_PS, COPY_PS, COPY_VS })

	return
end

local depthslices = shaderpack.depthslices or {}
shaderpack.depthslices = depthslices

local SLICES = 32
local NEAR = 16
local FAR = 8000
local QUAD_NEAR = 12
local OVERSIZE = 6
local MARK_BIAS = 0.002
local CLAMP = 4 + 8
local POINT_CLAMP = 1 + 4 + 8
local R32F = 27

depthslices.SLICES, depthslices.NEAR, depthslices.FAR = SLICES, NEAR, FAR
depthslices.effects = depthslices.effects or {}

local dist = {}
do
	local ratio = (FAR / NEAR) ^ (1 / (SLICES - 1))
	depthslices.RATIO = ratio
	for k = 0, SLICES - 1 do
		dist[k] = NEAR * ratio ^ k
	end
end

local AA = GetConVar("mat_antialias")
local viewKey, viewSize, sizedRT = shaderpack.ViewKey, shaderpack.ViewSize, shaderpack.SizedRT

function depthslices.Samples()
	if render.GetRenderTarget() then return 1 end

	return math.Clamp(AA and AA:GetInt() or 1, 1, 16)
end

local ALPHA1 = Color(0, 0, 0, 255)
local NO_CODE = 254
local sliceColor = Color(0, 0, 0, 0)
local capturedKey = -1
local dirtyKey = -1
local refogKey = -1
local MARK, COPY
local markRetry, copyRetry = 0, 0

local quadPos, quadNormal = Vector(), Vector()

local function quad(eye, fwd, halfW, halfH, t, col)
	quadPos:Set(fwd)
	quadPos:Mul(t)
	quadPos:Add(eye)
	quadNormal:Set(fwd)
	quadNormal:Negate()
	local clipping = render.EnableClipping(false)
	render.DrawQuadEasy(quadPos, quadNormal, halfW * t * OVERSIZE, halfH * t * OVERSIZE, col, 0)
	render.EnableClipping(clipping)
end

local function quadNear(vs)
	return math.max(QUAD_NEAR, vs.znear * 1.5)
end

local cachedKey = -1
local cachedEye, cachedFwd, cachedW, cachedH, cachedVs

local function viewFan()
	if cachedKey == viewKey() then return cachedEye, cachedFwd, cachedW, cachedH, cachedVs end
	local halfW, halfH, vs = shaderpack.ViewTan()

	return EyePos(), EyeAngles():Forward(), halfW, halfH, vs
end

local function cacheView()
	cachedKey = -1
	cachedEye, cachedFwd, cachedW, cachedH, cachedVs = viewFan()
	cachedKey = viewKey()
end

local function clearViewCache()
	cachedKey = -1
end

function depthslices.ViewTan()
	if cachedKey == viewKey() then return cachedW, cachedH, cachedVs end

	return shaderpack.ViewTan()
end

local function fillAlpha(col)
	local eye, fwd, halfW, halfH, vs = viewFan()

	render.OverrideColorWriteEnable(true, false)
	render.OverrideAlphaWriteEnable(true, true)
	render.OverrideBlend(true, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD)
	render.SetColorMaterial()
	render.OverrideDepthEnable(true, false)
	cam.IgnoreZ(true)
	quad(eye, fwd, halfW, halfH, quadNear(vs), col)
	cam.IgnoreZ(false)
	render.OverrideDepthEnable(false, false)
	render.OverrideBlend(false)
	render.OverrideAlphaWriteEnable(false, false)
	render.OverrideColorWriteEnable(false, false)
end

local ALPHA0 = Color(0, 0, 0, 0)
local alphaTargets = {}

local function viewHasAlpha()
	local rt = render.GetRenderTarget()
	if rt == nil then return true end

	local name = rt:GetName()
	local known = alphaTargets[name]
	if known ~= nil then return known end

	local x, y, w, h = shaderpack.ViewRect()
	fillAlpha(ALPHA0)
	render.CapturePixels()
	local _, _, _, a = render.ReadPixel(x + math.floor(w / 2), y + math.floor(h / 2))
	fillAlpha(ALPHA1)
	alphaTargets[name] = a < 128

	return alphaTargets[name]
end

local function fillNoCode(rt)
	render.PushRenderTarget(rt)
	render.OverrideColorWriteEnable(true, false)
	render.OverrideAlphaWriteEnable(true, true)
	render.OverrideBlend(true, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD)
	local clipping = render.EnableClipping(false)
	cam.Start2D()
	surface.SetDrawColor(0, 0, 0, NO_CODE)
	draw.NoTexture()
	surface.DrawRect(0, 0, rt:Width(), rt:Height())
	cam.End2D()
	render.EnableClipping(clipping)
	render.OverrideBlend(false)
	render.OverrideAlphaWriteEnable(false, false)
	render.OverrideColorWriteEnable(false, false)
	render.PopRenderTarget()
end

local function capture(eye, fwd, halfW, halfH, vs)
	local key = viewKey()
	if capturedKey == key then return end
	capturedKey = key
	if not viewHasAlpha() then return end
	dirtyKey = key

	local first = 0
	while first < SLICES and dist[first] <= vs.znear do
		first = first + 1
	end

	render.OverrideColorWriteEnable(true, false)
	render.OverrideAlphaWriteEnable(true, true)
	render.OverrideBlend(true, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD, BLEND_ONE, BLEND_ZERO, BLENDFUNC_ADD)
	render.SetColorMaterial()
	render.OverrideDepthEnable(true, false)
	sliceColor.a = first
	cam.IgnoreZ(true)
	quad(eye, fwd, halfW, halfH, quadNear(vs), sliceColor)
	cam.IgnoreZ(false)
	render.OverrideDepthEnable(false, false)
	for k = first, SLICES - 1 do
		sliceColor.a = k + 1
		quad(eye, fwd, halfW, halfH, dist[k], sliceColor)
	end
	render.OverrideBlend(false)
	render.OverrideAlphaWriteEnable(false, false)
	render.OverrideColorWriteEnable(false, false)
end

function depthslices.Capture()
	if capturedKey == viewKey() then return end

	capture(viewFan())
end

function depthslices.Invalidate()
	capturedKey = -1
end

function depthslices.SkipRefog()
	refogKey = -1
end

local depthKey, depthFresh = -1, false

function depthslices.DepthPassFresh()
	local key = viewKey()
	if depthKey ~= key then
		depthKey = key
		depthFresh = hook.Run("NeedsDepthPass") == true
	end

	return depthFresh
end

local function copyReady()
	if COPY then return true end
	if RealTime() < copyRetry then return false end
	copyRetry = RealTime() + 5

	if not shaderpack.Available({ COPY_PS, COPY_VS }) then return false end

	COPY = CreateShaderMaterial("borealis_depthslices_copy_" .. os.time(), {
		["$pixshader"] = COPY_PS,
		["$vertexshader"] = COPY_VS,
		["$alpha_blend"] = 0,
		["$linearread_basetexture"] = 1,
		["$linearwrite"] = 1,
		["$ignorez"] = 1,
		["$c0_x"] = 0, ["$c0_y"] = 0, ["$c0_z"] = 0, ["$c0_w"] = 0,
	})

	return true
end

local copiedKey, copiedDepth = -1, nil

function depthslices.Depth()
	local depth = render.GetResolvedFullFrameDepth()
	if render.GetRenderTarget() == nil then return depth end

	local key = viewKey()
	if copiedKey == key then return copiedDepth end
	if not shaderpack.UsableRT(depth) or not copyReady() then return nil end

	local x, y, w, h = shaderpack.ViewRect()
	local rt = sizedRT("borealis_view_depth", w, h, RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_NONE, POINT_CLAMP, R32F)
	if not rt then return nil end

	local dw, dh = depth:Width(), depth:Height()
	COPY:SetTexture("$basetexture", depth)
	shaderpack.SetConstant(COPY, "$c0", 1 / dw, 1 / dh, x / dw, y / dh)
	render.PushRenderTarget(rt)
	render.SetMaterial(COPY)
	shaderpack.DrawScreenQuad()
	render.PopRenderTarget()
	copiedKey, copiedDepth = key, rt

	return rt
end

function depthslices.CopyView(target)
	if shaderpack.ViewFillsTarget() then
		render.CopyRenderTargetToTexture(target)

		return true
	end
	if not copyReady() then return false end

	local source = render.GetRenderTarget()
	local x, y = shaderpack.ViewRect()
	local tw, th = source:Width(), source:Height()
	COPY:SetTexture("$basetexture", source)
	shaderpack.SetConstant(COPY, "$c0", 1 / tw, 1 / th, x / tw, y / th)
	render.PushRenderTarget(target)
	render.SetMaterial(COPY)
	shaderpack.DrawScreenQuad()
	render.PopRenderTarget()

	return true
end

function depthslices.Frame()
	if render.GetRenderTarget() == nil then
		render.UpdateScreenEffectTexture()

		return render.GetScreenEffectTexture()
	end

	local w, h = viewSize()
	local rt = sizedRT("borealis_view_frame", w, h, RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_NONE, CLAMP, IMAGE_FORMAT_RGBA8888)
	if not rt or not depthslices.CopyView(rt) then return nil end
	if not viewHasAlpha() then fillNoCode(rt) end

	return rt
end

function depthslices.BeginDepthWrite()
	if not depthslices.DepthPassFresh() then return false end

	local depth = depthslices.Depth()
	if not depth then return false end

	render.PushRenderTarget(depth)
	render.OverrideBlend(true, BLEND_ONE, BLEND_ONE, BLENDFUNC_MIN, BLEND_ONE, BLEND_ONE, BLENDFUNC_MIN)

	return true
end

function depthslices.EndDepthWrite()
	render.OverrideBlend(false)
	render.PopRenderTarget()
end

function depthslices.KeepAlpha(draw)
	render.OverrideAlphaWriteEnable(true, false)
	draw()
	render.OverrideAlphaWriteEnable(false, false)
end

local usableRT = shaderpack.UsableRT

function depthslices.Composite(mat, color)
	local depth = depthslices.Depth()
	if not usableRT(depth) then return false end

	local eye, fwd, halfW, halfH, vs = viewFan()
	capture(eye, fwd, halfW, halfH, vs)
	local fb = depthslices.Frame()
	if not usableRT(fb) then return false end
	mat:SetTexture("$texture1", depth)
	mat:SetTexture("$basetexture", fb)

	render.OverrideAlphaWriteEnable(true, false)
	render.OverrideDepthEnable(true, false)
	render.SetMaterial(mat)
	quad(eye, fwd, halfW, halfH, quadNear(vs), color)
	render.OverrideDepthEnable(false, false)
	render.OverrideAlphaWriteEnable(false, false)

	return true
end

local function byOrder(a, b)
	return a.order < b.order
end

function depthslices.AddEffect(name, order, draw, refog, needsDepth)
	depthslices.RemoveEffect(name)
	local t = depthslices.effects
	t[#t + 1] = { name = name, order = order, draw = draw, refog = refog, needsDepth = needsDepth }
	table.sort(t, byOrder)
end

function depthslices.RemoveEffect(name)
	local t = depthslices.effects
	for i = #t, 1, -1 do
		if t[i].name == name then
			table.remove(t, i)
		end
	end
end

local function codesTarget()
	local w, h = viewSize()

	return sizedRT("borealis_depthslices_codes", w, h, RT_SIZE_NO_CHANGE, MATERIAL_RT_DEPTH_NONE, CLAMP, IMAGE_FORMAT_RGBA8888)
end

local function markReady()
	if MARK then return true end
	if RealTime() < markRetry then return false end
	markRetry = RealTime() + 5

	if not shaderpack.Available({ MARK_PS, MARK_VS }) then return false end

	local codes = codesTarget()
	if not codes then return false end

	MARK = CreateShaderMaterial("borealis_depthslices_mark_" .. os.time(), {
		["$pixshader"] = MARK_PS,
		["$vertexshader"] = MARK_VS,
		["$basetexture"] = codes:GetName(),
		["$linearread_texture1"] = 1,
		["$linearread_texture2"] = 1,
		["$linearwrite"] = 0,
		["$ignorez"] = 0,
		["$alpha_blend"] = 0,
		["$nocull"] = 1,
		["$c0_x"] = 3, ["$c0_y"] = 30000, ["$c0_z"] = MARK_BIAS, ["$c0_w"] = 0,
	})

	return true
end

local function refog(codes)
	local eye, fwd, halfW, halfH, vs = viewFan()
	local depth, fb = depthslices.Depth(), depthslices.Frame()
	if not usableRT(depth) or not usableRT(fb) then return end
	MARK:SetTexture("$texture2", fb)
	MARK:SetTexture("$basetexture", codes)
	MARK:SetTexture("$texture1", depth)
	shaderpack.SetConstant(MARK, "$c0", vs.znear, vs.zfar, nil, depthslices.Samples())

	capturedKey = -1
	capture(eye, fwd, halfW, halfH, vs)

	render.SetStencilWriteMask(255)
	render.SetStencilTestMask(255)
	render.SetStencilReferenceValue(1)
	render.ClearStencil()
	render.SetStencilEnable(true)
	render.SetStencilCompareFunction(STENCIL_ALWAYS)
	render.SetStencilPassOperation(STENCIL_KEEP)
	render.SetStencilFailOperation(STENCIL_KEEP)
	render.SetStencilZFailOperation(STENCIL_REPLACE)

	render.OverrideColorWriteEnable(true, false)
	render.OverrideAlphaWriteEnable(true, false)
	render.SetMaterial(MARK)
	render.OverrideDepthEnable(true, false)
	quad(eye, fwd, halfW, halfH, quadNear(vs), color_white)
	render.OverrideDepthEnable(false, false)
	render.OverrideAlphaWriteEnable(false, false)
	render.OverrideColorWriteEnable(false, false)

	render.SetStencilZFailOperation(STENCIL_KEEP)
	render.SetStencilCompareFunction(STENCIL_NOTEQUAL)
	fillAlpha(ALPHA1)

	render.SetStencilCompareFunction(STENCIL_EQUAL)
	local t = depthslices.effects
	for i = 1, #t do
		if t[i].refog then
			t[i].draw()
		end
	end
	fillAlpha(ALPHA1)
	render.SetStencilEnable(false)
end

hook.Add("NeedsDepthPass", "borealis_depthslices", function()
	if not shaderpack.ViewAllowed() then return end

	local t = depthslices.effects
	for i = 1, #t do
		local needsDepth = t[i].needsDepth
		if needsDepth and needsDepth() then return true end
	end
end)

local falseFiltered = depthslices.falseFiltered or setmetatable({}, { __mode = "k" })
depthslices.falseFiltered = falseFiltered

local function filterFalseDepthRequests()
	local hooks = hook.GetTable().NeedsDepthPass
	if not hooks then return end

	local pending = {}
	for name, fn in pairs(hooks) do
		if name ~= "borealis_depthslices" and not falseFiltered[fn] then
			pending[name] = fn
		end
	end

	for name, fn in pairs(pending) do
		local filtered = function(...)
			local needs = fn(...)
			if needs ~= false then return needs end
		end
		falseFiltered[filtered] = true
		hook.Add("NeedsDepthPass", name, filtered)
	end
end

filterFalseDepthRequests()
timer.Create("borealis_depthslices_filter", 5, 0, filterFalseDepthRequests)

hook.Add("PreDrawTranslucentRenderables", "borealis_depthslices_effects", function(bDepth, bSkybox, b3DSky)
	if bDepth or bSkybox or b3DSky or not shaderpack.ViewAllowed() then return end
	depthslices.Invalidate()
	cacheView()
	local t = depthslices.effects
	local wantsRefog = false
	for i = 1, #t do
		if t[i].draw() and t[i].refog then
			wantsRefog = true
		end
	end
	clearViewCache()

	local codes = wantsRefog and viewHasAlpha() and markReady() and codesTarget()
	if codes and depthslices.CopyView(codes) then
		refogKey = viewKey()
	end
end)

hook.Add("PostDrawTranslucentRenderables", "borealis_depthslices_restore", function(bDepth, bSkybox, b3DSky)
	if bDepth or bSkybox or b3DSky then return end
	if dirtyKey ~= viewKey() or not shaderpack.ViewAllowed() then return end

	fillAlpha(ALPHA1)
end)

hook.Add("PreDrawViewModels", "borealis_depthslices_refog", function()
	if refogKey ~= viewKey() or not shaderpack.ViewAllowed() then return end
	refogKey = -1
	local codes = codesTarget()
	if not codes then return end
	cacheView()
	refog(codes)
	clearViewCache()
end)
