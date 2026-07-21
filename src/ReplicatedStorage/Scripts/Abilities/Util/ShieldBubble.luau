--!strict
--@title: Abilities.Util.ShieldBubble
--[[@description:
	Hexagon bubble shell for Shield. Fits itself to the kart (templates run 10-20 studs
	long and Giant/Mini Mode rescale them mid-race) and sweeps closed around it tile by tile.
	spawn() is the in-race shell; preview() is the garage variant, which welds nothing and so
	can scale out as well as in.
]]

local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Assets = require(script.Parent:WaitForChild("Assets"))

local ShieldBubble = {}

local KART_PROBE_TAG = "KartProbe"

-- Authored hexagon transparency; the reveal and shimmer both tween against this.
local BASE_TRANSPARENCY = 0.67
local SHIMMER_TRANSPARENCY = 0.3
-- Shell inner face vs the kart's footprint radius. Below 1.0 the wheel corners kiss the
-- shell, which is the snug look -- raise it if a kart starts poking through.
local FIT_PADDING = 0.92

-- In-race the shell is anchored and pivot-followed while it grows (~150 CFrame writes/frame),
-- then welds to the body and costs nothing for the rest of the duration. Welding is also why
-- it can't spin -- it rides the kart's rotation instead.
local GROW_TIME = 0.26
local GROW_FROM = 0.5
local REVEAL_TIME = 0.3
local FADE_TIME = 0.28

local SHIMMER_INTERVAL = 0.16
local SHIMMER_COUNT = 5

-- Fire every emitter once, honouring its authored @EmitCount. The model carries its own
-- raise/break VFX, so Shield needs no separate burst asset.
local function burstEmitters(root: Instance)
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			local n = d:GetAttribute("EmitCount")
			d:Emit(if typeof(n) == "number" and n > 0 then n else 12)
		end
	end
end

local function maxEmitterLifetime(root: Instance): number
	local m = 0.5
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			m = math.max(m, d.Lifetime.Max)
		end
	end
	return m
end

local function setEffectsEnabled(root: Instance, on: boolean)
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Trail") then
			(d :: any).Enabled = on
		end
	end
end

local function hexagonsOf(model: Model): { BasePart }
	local out: { BasePart } = {}
	local folder = model:FindFirstChild("Hexagons")
	if not folder then return out end
	for _, p in folder:GetChildren() do
		if p:IsA("BasePart") then
			table.insert(out, p)
		end
	end
	return out
end

-- Smallest hexagon distance from the shell centre = the clearance the kart must fit
-- inside. Measured off the clone rather than hardcoded so a re-exported model still fits.
local function innerRadius(centre: Vector3, hexes: { BasePart }): number
	local r = math.huge
	for _, p in hexes do
		r = math.min(r, (p.Position - centre).Magnitude)
	end
	return if r == math.huge then 1 else r
end

local function prepare(model: Model)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.Massless = true
			d.CastShadow = false
			CollectionService:AddTag(d, KART_PROBE_TAG)
		end
	end
end

-- Reveal order: signed angle off the kart's nose, so the shell closes from front and rear
-- toward the flanks instead of popping in as one lump.
local function sweepOrder(hexes: { BasePart }, centre: Vector3, forward: Vector3): { BasePart }
	local flatFwd = Vector3.new(forward.X, 0, forward.Z)
	flatFwd = if flatFwd.Magnitude < 1e-3 then Vector3.zAxis else flatFwd.Unit
	local right = Vector3.new(-flatFwd.Z, 0, flatFwd.X)

	local keyed: { { part: BasePart, key: number } } = {}
	for _, p in hexes do
		local d = p.Position - centre
		local flat = Vector3.new(d.X, 0, d.Z)
		local key = if flat.Magnitude < 1e-3
			then 0
			else math.abs(math.atan2(flat:Dot(right), flat:Dot(flatFwd)))
		table.insert(keyed, { part = p, key = key })
	end
	table.sort(keyed, function(a, b)
		return a.key < b.key
	end)

	local out: { BasePart } = {}
	for _, e in keyed do
		table.insert(out, e.part)
	end
	return out
end

-- Tile-by-tile fade across `ordered` over `time`, ending at `target` transparency.
local function sweepTo(ordered: { BasePart }, time: number, target: number, reverse: boolean?)
	local n = #ordered
	for i, p in ordered do
		local f = (i - 1) / n
		task.delay(time * (if reverse then 1 - f else f), function()
			if p.Parent then
				TweenService:Create(p, TweenInfo.new(0.16), { Transparency = target }):Play()
			end
		end)
	end
end

local function shimmerLoop(model: Model, hexes: { BasePart }, isDone: () -> boolean)
	task.spawn(function()
		-- A reversing tween returns to the value it STARTED at, so shimmering a still-hidden
		-- tile would strand it invisible. Wait out the reveal first.
		task.wait(REVEAL_TIME + 0.15)
		while not isDone() and model.Parent do
			for _ = 1, SHIMMER_COUNT do
				local p = hexes[math.random(#hexes)]
				if p.Parent then
					TweenService:Create(
						p,
						TweenInfo.new(SHIMMER_INTERVAL * 2, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, 0, true),
						{ Transparency = SHIMMER_TRANSPARENCY }
					):Play()
				end
			end
			task.wait(SHIMMER_INTERVAL)
		end
	end)
end

-- Clone + validate the authored shell. nil = missing/malformed, so callers fall back.
local function resolve(skinId: string?): (Model?, BasePart?, { BasePart })
	local clone = Assets.get("Shield", "VFX/Bubble", skinId)
	if not clone then
		return nil, nil, {}
	end
	if not clone:IsA("Model") or not clone.PrimaryPart then
		clone:Destroy()
		return nil, nil, {}
	end
	local hexes = hexagonsOf(clone)
	if #hexes == 0 then
		clone:Destroy()
		return nil, nil, {}
	end
	prepare(clone)
	setEffectsEnabled(clone, false)
	return clone, clone.PrimaryPart, hexes
end

-- Inner radius of the authored shell at ScaleTo(1). spawn()/preview() re-measure their own
-- clone so a re-export self-corrects; this constant is for callers that need the scale
-- BEFORE cloning.
ShieldBubble.AUTHORED_INNER_RADIUS = 14.89

-- Fit to the horizontal footprint, not the full 3D diagonal: karts are long and flat, so
-- height inflates the radius without being what pokes through. The Y term is just a guard
-- for an unusually tall kart.
function ShieldBubble.fitScale(kart: Model, authoredInner: number?): number
	local _, kartSize = kart:GetBoundingBox()
	local half = kartSize * 0.5
	local fitRadius = math.max(Vector3.new(half.X, 0, half.Z).Magnitude, half.Y * 1.05)
	return (fitRadius * FIT_PADDING) / (authoredInner or ShieldBubble.AUTHORED_INNER_RADIUS)
end

local nextRigId = 0

-- One shell per owner: a re-cast (or a force-cast) tears the previous one down first so
-- two shells can never share a body.
local activeByOwner: { [number]: () -> () } = {}

-- Returns false when the authored asset is missing/malformed so the caller can fall
-- back to its procedural bubble.
function ShieldBubble.spawn(ownerId: number, kart: Model, body: BasePart, skinId: string?, duration: number): boolean
	local model, shell, hexes = resolve(skinId)
	if not model or not shell then
		return false
	end

	local prevEnd = activeByOwner[ownerId]
	if prevEnd then prevEnd() end

	-- Centre on the kart's visual middle, not the body part's origin.
	local scale = ShieldBubble.fitScale(kart, innerRadius(shell.Position, hexes))
	local localCentre = body.CFrame:Inverse() * (kart:GetBoundingBox()).Position
	local ordered = sweepOrder(hexes, shell.Position, -body.CFrame.RightVector)

	for _, p in hexes do
		p.Transparency = 1
	end
	model.Parent = body

	-- Grow phase: anchored, pivot-followed, scaling up. Bound after the kart's body writer
	-- (RenderStepped runs before every BindToRenderStep, so it would read last frame's
	-- CFrame and the shell would trail the kart by a frame).
	nextRigId += 1
	local bindName = "ShieldBubbleGrow_" .. nextRigId
	local startT = os.clock()
	local grown = false

	local function weldToBody()
		if grown then return end
		grown = true
		RunService:UnbindFromRenderStep(bindName)
		if not model.Parent or not body.Parent then return end
		model:ScaleTo(scale)
		model:PivotTo(body.CFrame * CFrame.new(localCentre))
		for _, d in model:GetDescendants() do
			if d:IsA("BasePart") then
				d.Anchored = false
			end
		end
		local w = Instance.new("WeldConstraint")
		w.Part0 = body
		w.Part1 = shell
		w.Parent = shell
	end

	RunService:BindToRenderStep(bindName, Enum.RenderPriority.Camera.Value + 5, function()
		if not model.Parent or not body.Parent then
			RunService:UnbindFromRenderStep(bindName)
			return
		end
		local t = (os.clock() - startT) / GROW_TIME
		if t >= 1 then
			weldToBody()
			return
		end
		-- Back-ease overshoot so it snaps out rather than inflating linearly.
		local e = TweenService:GetValue(t, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
		model:ScaleTo(scale * (GROW_FROM + (1 - GROW_FROM) * e))
		model:PivotTo(body.CFrame * CFrame.new(localCentre))
	end)

	setEffectsEnabled(model, true)
	burstEmitters(model)
	sweepTo(ordered, REVEAL_TIME, BASE_TRANSPARENCY)

	local ended = false
	local function endShell()
		if ended then return end
		ended = true
		if activeByOwner[ownerId] == endShell then
			activeByOwner[ownerId] = nil
		end
		RunService:UnbindFromRenderStep(bindName)
		if not model.Parent then return end
		-- Break beat: one last burst off the model's own emitters, then stop the continuous
		-- ones. Emit() particles live out their lifetime regardless.
		burstEmitters(model)
		setEffectsEnabled(model, false)
		sweepTo(ordered, FADE_TIME, 1, true)
		Debris:AddItem(model, FADE_TIME + maxEmitterLifetime(model) + 0.2)
	end

	activeByOwner[ownerId] = endShell
	shimmerLoop(model, hexes, function()
		return ended
	end)
	task.delay(duration, endShell)
	return true
end

-- Garage variant: same tile choreography, but the showroom kart is static and PivotTo-driven,
-- so nothing welds and the shell can scale OUT as well as in. Parents to the kart so it rides
-- the turntable. Returns the model (for the caller's preview cleanup) or nil to fall back.
function ShieldBubble.preview(kart: Model, duration: number, skinId: string?): Model?
	-- A leftover shell would inflate the kart's bounding box and each preview would size
	-- itself off the last one, growing without bound.
	local stale = kart:FindFirstChild("Bubble")
	if stale then stale:Destroy() end

	local model, shell, hexes = resolve(skinId)
	if not model or not shell then
		return nil
	end

	local bbCF = kart:GetBoundingBox()
	local scale = ShieldBubble.fitScale(kart, innerRadius(shell.Position, hexes))
	local ordered = sweepOrder(hexes, shell.Position, -bbCF.RightVector)

	for _, p in hexes do
		p.Transparency = 1
	end
	model:ScaleTo(scale * GROW_FROM)
	model:PivotTo(bbCF)
	model.Parent = kart

	setEffectsEnabled(model, true)
	burstEmitters(model)
	sweepTo(ordered, REVEAL_TIME, BASE_TRANSPARENCY)

	local ended = false
	local fadeAt = math.max(GROW_TIME, duration - FADE_TIME)
	local startT = os.clock()

	task.spawn(function()
		while model.Parent do
			local el = os.clock() - startT
			if el >= duration then
				break
			end
			if el < GROW_TIME then
				local e = TweenService:GetValue(el / GROW_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
				model:ScaleTo(scale * (GROW_FROM + (1 - GROW_FROM) * e))
			elseif el >= fadeAt then
				-- Implode as the tiles peel off, so it reads as collapsing rather than blinking out.
				local f = (el - fadeAt) / math.max(duration - fadeAt, 1e-3)
				model:ScaleTo(scale * (1 - 0.25 * f))
				if not ended then
					ended = true
					burstEmitters(model)
					setEffectsEnabled(model, false)
					sweepTo(ordered, FADE_TIME, 1, true)
				end
			end
			RunService.Heartbeat:Wait()
		end
		ended = true
		if model.Parent then
			model:Destroy()
		end
	end)

	shimmerLoop(model, hexes, function()
		return ended
	end)
	return model
end

-- Garage SHOWPIECE: the shell worn at rest while the ability is merely selected. Deliberately inert
-- next to preview() — no sweep-in, no shimmer, no emitters, no timed collapse — because this one
-- sits there for as long as you browse, and anything that animates would pull the eye off whatever
-- you actually came to look at. Fainter than BASE_TRANSPARENCY for the same reason: it has to read
-- as "you have a shield" without hiding the kart or its paint behind a wall of hexagons.
-- The caller owns the lifetime; nothing here schedules its own cleanup.
local SHOWPIECE_TRANSPARENCY = 0.88

function ShieldBubble.showpiece(kart: Model, skinId: string?): Model?
	local stale = kart:FindFirstChild("Bubble")
	if stale then
		stale:Destroy() -- a leftover shell would inflate the bounding box the next fit measures
	end
	local model, shell, hexes = resolve(skinId)
	if not model or not shell then
		return nil
	end
	local bbCF = kart:GetBoundingBox()
	model:ScaleTo(ShieldBubble.fitScale(kart, innerRadius(shell.Position, hexes)))
	model:PivotTo(bbCF)
	for _, p in hexes do
		p.Transparency = SHOWPIECE_TRANSPARENCY
	end
	model.Parent = kart
	return model
end

return ShieldBubble
