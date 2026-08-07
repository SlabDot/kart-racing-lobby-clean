--!nonstrict
--@title: GarageCoat
--[[@description:
	How the paint gets ONTO the kart. Two beats the spray drives: `wet`, a flush of colour over the
	whole body (primer going on, and the gloss settling after), and `sweep`, the bought wrap arriving
	panel by panel behind the jets so you watch the kart change rather than find it changed.
	Nothing here knows what a wrap IS -- it replays the look KartShopConfig.applySkin already computed.
]]

local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")

local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))

local Sp = Cfg.Spray

local GarageCoat = {}

local WRAP_TEXTURE = "WrapTexture" -- KartShopConfig's name for the SurfaceAppearance a wrap adds

-- ── the flush ───────────────────────────────────────────────────────────────
-- WHY A HIGHLIGHT AND NOT THE PANELS: the obvious build for "wet" is per-part. It was built and
-- thrown away. Both levers a part gives you go the wrong way — lifting Color toward white washes the
-- paint out, and Reflectance mirrors the SKY, which in this lobby is white-blue, so glossy panels go
-- pale rather than wet. A Highlight tinted to the colour reads as a coat OF THAT COLOUR, for one
-- instance.

local flushToken = 0

-- The pulse train as an envelope 0..1: each pass rises and falls, each softer than the last, so the
-- body settles instead of stopping.
local function envelope(t: number, pulses: number): number
	local peak = 0
	for i = 0, pulses - 1 do
		local u = (t - i * Sp.COAT_GAP) / Sp.COAT_PULSE
		if u >= 0 and u <= 1 then
			peak = math.max(peak, math.sin(u * math.pi) * (1 - i * Sp.COAT_DECAY))
		end
	end
	return peak
end

function GarageCoat.flushTime(pulses: number?): number
	return ((pulses or Sp.COAT_PULSES) - 1) * Sp.COAT_GAP + Sp.COAT_PULSE
end

-- A locked kart is a flat black silhouette: lighting it up hands over the shape the lock withholds.
local function paintable(kart: Model?): boolean
	return kart ~= nil and kart.Parent ~= nil and kart:GetAttribute("GarageLocked") ~= true
end

function GarageCoat.wet(kart: Model?, color: Color3, pulses: number?): boolean
	if not paintable(kart) then
		return false
	end
	flushToken += 1
	local my = flushToken
	local count = pulses or Sp.COAT_PULSES

	local hl = Instance.new("Highlight")
	hl.DepthMode = Enum.HighlightDepthMode.Occluded
	hl.FillColor = color
	hl.FillTransparency = 1
	hl.OutlineColor = color
	hl.OutlineTransparency = 1
	hl.Adornee = kart
	hl.Parent = kart

	local total = GarageCoat.flushTime(count)
	local t0 = os.clock()
	local conn: RBXScriptConnection? = nil
	conn = RunService.RenderStepped:Connect(function()
		local t = os.clock() - t0
		if flushToken ~= my or t >= total or not hl.Parent then
			if conn then
				conn:Disconnect()
			end
			hl:Destroy()
			return
		end
		local wet = envelope(t, count)
		hl.FillTransparency = 1 - Sp.COAT_FILL * wet
		hl.OutlineTransparency = 1 - Sp.COAT_OUTLINE * wet
	end)
	Debris:AddItem(hl, total + 0.5) -- a dropped connection must not leave the kart lit
	return true
end

-- ── the sweep ───────────────────────────────────────────────────────────────
-- The wrap arriving panel by panel. Held and replayed rather than re-derived: `hold` remembers the
-- look the kart has NOW, the caller then repaints it however it likes (the unlock's own reveal), and
-- `sweep` puts the held look straight back on and hands the new one out one panel at a time. So this
-- knows nothing about wraps, roles or shading — whatever applySkin did, it delivers gradually.

type Look = {
	part: BasePart,
	color: Color3,
	material: Enum.Material,
	variant: string,
	reflectance: number,
	texture: { [string]: any }?, -- the wrap's SurfaceAppearance, as properties
}

local sweepToken = 0
local held: { Look }? = nil
local heldKart: Model? = nil

local function surfaceOf(part: BasePart): { [string]: any }?
	local s = part:FindFirstChild(WRAP_TEXTURE)
	if not (s and s:IsA("SurfaceAppearance")) then
		return nil
	end
	return {
		ColorMap = s.ColorMap,
		NormalMap = s.NormalMap,
		MetalnessMap = s.MetalnessMap,
		RoughnessMap = s.RoughnessMap,
		AlphaMode = s.AlphaMode,
	}
end

local function lookOf(part: BasePart): Look
	return {
		part = part,
		color = part.Color,
		material = part.Material,
		variant = part.MaterialVariant,
		reflectance = part.Reflectance,
		texture = surfaceOf(part),
	}
end

local function snapshot(kart: Model): { Look }
	local out: { Look } = {}
	for _, d in kart:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(out, lookOf(d))
		end
	end
	return out
end

local function wear(look: Look)
	local part = look.part
	if not part.Parent then
		return
	end
	part.Color = look.color
	part.Material = look.material
	part.MaterialVariant = look.variant
	part.Reflectance = look.reflectance
	local existing = part:FindFirstChild(WRAP_TEXTURE)
	if existing then
		existing:Destroy()
	end
	if look.texture then
		local s = Instance.new("SurfaceAppearance")
		s.Name = WRAP_TEXTURE
		for k, v in look.texture do
			(s :: any)[k] = v
		end
		s.Parent = part
	end
end

-- Remember what the kart looks like right now. Call BEFORE the repaint the sweep is going to play.
function GarageCoat.hold(kart: Model?)
	if not paintable(kart) then
		held, heldKart = nil, nil
		return
	end
	held, heldKart = snapshot(kart :: Model), kart
end

function GarageCoat.forget()
	held, heldKart = nil, nil
end

function GarageCoat.stop()
	flushToken += 1
	sweepToken += 1
	GarageCoat.forget()
end

-- Ordered along the kart's LONG horizontal axis, measured off its own bounding box rather than a
-- forward vector: the garage's karts sit at whatever yaw the turntable left them, and half the roster
-- is a re-import whose pivot disagrees with its body. A box has no such opinion.
local function order(kart: Model, list: { Look }, dur: number, part: number): { number }
	local box, size = kart:GetBoundingBox()
	local alongX = size.X >= size.Z
	local span = if alongX then size.X else size.Z
	local travel = math.max(dur - part, 0)
	local starts = table.create(#list)
	for i, look in list do
		local at = box:PointToObjectSpace(look.part.Position)
		local u = if span > 1e-3 then math.clamp(((if alongX then at.X else at.Z) + span * 0.5) / span, 0, 1) else 0
		starts[i] = u * travel
	end
	return starts
end

-- Plays the change from the held look to the one the kart is wearing NOW, nose to tail over `dur`.
-- The kart is put back to the held look in this same frame, so it is never rendered mid-swap.
-- `part` is the width of the front, as a slice of `dur`; a browse step wants a narrower, faster one.
function GarageCoat.sweep(kart: Model?, dur: number, part: number?): boolean
	if not (paintable(kart) and held and heldKart == kart) then
		GarageCoat.forget()
		return false
	end
	local before = held :: { Look }
	GarageCoat.forget()
	local after = snapshot(kart :: Model)
	if #after == 0 then
		return false
	end
	for _, look in before do
		wear(look) -- back to the old paint, within the frame; nothing sees this
	end

	sweepToken += 1
	local my = sweepToken
	local starts = order(kart :: Model, after, dur, part or Sp.WAVE_PART)
	local worn = table.create(#after, false)
	local t0 = os.clock()
	local conn: RBXScriptConnection? = nil
	conn = RunService.RenderStepped:Connect(function()
		local t = os.clock() - t0
		local done = t >= dur
		if sweepToken ~= my or not (kart :: Model).Parent then
			if conn then
				conn:Disconnect()
			end
			return
		end
		for i, look in after do
			if not worn[i] and (done or t >= starts[i]) then
				worn[i] = true
				wear(look)
			end
		end
		if done and conn then
			conn:Disconnect()
		end
	end)
	return true
end

-- hold + repaint + sweep, for a change that is nothing but the change: stepping the paint rail, an
-- equip landing. Returns false when the kart can't take it, and the caller repaints plainly instead.
--
-- Re-entrant on purpose. Scrolling fires one of these per step, and a step landing mid-sweep captures
-- a half-swept kart as its own start — which is exactly right: it sweeps on from wherever the last
-- one got to, and every path still ends on what applySkin produced.
function GarageCoat.swap(kart: Model?, repaint: () -> (), dur: number, part: number?): boolean
	if not paintable(kart) then
		return false
	end
	GarageCoat.hold(kart)
	repaint()
	return GarageCoat.sweep(kart, dur, part)
end

return GarageCoat
