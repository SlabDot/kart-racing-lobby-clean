--!nonstrict
--@title: GarageSpray
--[[@description:
	The world half of buying paint: cans fly in around the podium kart, hose it in the colour that was
	bought and leave it inside a cloud of it. The cloud is not decoration — it is what the repaint is
	hidden under, the same trick the white flash plays for a silhouette swap, so GarageUnlock times its
	charge off COAT_AT and re-places the kart on that frame.
]]

local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local KartShopConfig = require(ReplicatedStorage.Config.KartShopConfig)
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))
local GarageAudio = require(script.Parent:WaitForChild("GarageAudio"))
local S = require(script.Parent:WaitForChild("GarageState"))

type Pad = S.Pad

local Sp = Cfg.Spray

local GarageSpray = {}

-- The can's nozzle sits at the top of a ~6.5 stud model, measured off Assets.Templates.SprayCan; the
-- whole aim is built on it, so a re-import that changes the can's height changes this number.
local NOZZLE_UP = 3.2
local SMOKE = "rbxassetid://15751693964" -- the game's own smoke sheet (SmokeScreen's), tinted per paint

-- When the paint lands. Everything before it is the wind-up, so this is what the unlock's charge is
-- stretched to reach.
GarageSpray.COAT_AT = Sp.IN + Sp.COAT

local token = 0
local conn: RBXScriptConnection? = nil
local live: { Instance } = {}

local function template(): Model?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	local can = templates and templates:FindFirstChild("SprayCan")
	return if can and can:IsA("Model") then can else nil
end

local function ghost(model: Model)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide, d.CanQuery, d.CanTouch = false, false, false
			d.CastShadow = false
		end
	end
end

local function fadeOut(model: Model, dur: number)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			TweenService:Create(d, TweenInfo.new(dur), { Transparency = 1 }):Play()
		end
	end
end

-- Nozzle-up, aimed at the kart: lookAt gives a LookVector, and the can sprays out of its TOP, so the
-- frame is rolled a quarter turn to put that top where the shot was pointing.
local function aim(from: Vector3, at: Vector3): CFrame
	return CFrame.lookAt(from, at) * CFrame.Angles(-math.pi / 2, 0, 0)
end

local function paintSequence(color: Color3): ColorSequence
	return ColorSequence.new({
		ColorSequenceKeypoint.new(0, color:Lerp(Color3.new(1, 1, 1), 0.35)),
		ColorSequenceKeypoint.new(0.3, color),
		ColorSequenceKeypoint.new(1, color),
	})
end

-- A wrap is a PALETTE, not a colour: Amethyst is black bodywork lit by violet, and a cloud in nothing
-- but its shell colour sprays a black kart. So the cans divide the wrap's roles between them and the
-- cloud drifts across all of them.
--
-- Value-floored, because paint has to be visible AS mist: the trim colours are near-black by design
-- (they are the shadow line on a panel), and at their authored value they spray as dirty smoke.
local MIST_VALUE = 0.42

local function mistable(c: Color3): Color3
	local h, s, v = c:ToHSV()
	return if v >= MIST_VALUE then c else Color3.fromHSV(h, s, MIST_VALUE)
end

-- Deduped AFTER the floor, not before: two trims a shade apart are distinct on a panel and identical
-- as mist, and lifting them is what makes them identical. The wrap's own dedup can't know that.
local MIST_APART = 0.12

local function palette(skinId: string?, fallback: Color3): { Color3 }
	local skin = if skinId then KartShopConfig.skinById(skinId) else nil
	local out = {}
	for _, raw in KartShopConfig.paletteOf(skin) do
		local c = mistable(raw)
		local seen = false
		for _, had in out do
			if math.abs(had.R - c.R) + math.abs(had.G - c.G) + math.abs(had.B - c.B) < MIST_APART then
				seen = true
				break
			end
		end
		if not seen then
			table.insert(out, c)
		end
	end
	if #out == 0 then
		table.insert(out, fallback)
	end
	return out
end

-- The cloud wears the whole wrap at once, one colour rolling into the next over a particle's life, so
-- the mist reads as the paint rather than as coloured smoke that happens to be nearby.
local function driftSequence(colors: { Color3 }): ColorSequence
	if #colors < 2 then
		return paintSequence(colors[1])
	end
	local keys = { ColorSequenceKeypoint.new(0, colors[1]:Lerp(Color3.new(1, 1, 1), 0.35)) }
	for i, c in colors do
		table.insert(keys, ColorSequenceKeypoint.new(0.15 + 0.85 * (i - 1) / (#colors - 1), c))
	end
	return ColorSequence.new(keys)
end

-- A TEXTURED wrap is not its colours — Candy, Slime and Rainbow are a pattern, and spraying their
-- swatch alone sells none of it. So the pattern itself comes off the can as chips: small, tumbling,
-- untinted, thrown out of the cloud and falling. Square particles are wrong for mist and exactly
-- right for flecks of paint, which is why the pattern rides these and never the cloud.
local function fleckEmitter(pattern: string): ParticleEmitter
	local fleck = Instance.new("ParticleEmitter")
	fleck.Texture = pattern
	fleck.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.1),
		NumberSequenceKeypoint.new(0.7, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	fleck.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.7),
		NumberSequenceKeypoint.new(1, 0.35),
	})
	fleck.Lifetime = NumberRange.new(0.6, 1.1)
	fleck.Speed = NumberRange.new(9, 20)
	fleck.SpreadAngle = Vector2.new(180, 180)
	fleck.Acceleration = Vector3.new(0, -26, 0)
	fleck.Drag = 2
	fleck.Rotation = NumberRange.new(0, 360)
	fleck.RotSpeed = NumberRange.new(-260, 260)
	fleck.Rate = 0
	fleck.Enabled = false
	return fleck
end

-- The jet: a tight cone out of the nozzle. Emitted from the part's top face, which is the face the
-- aim above points at the kart, so the paint always travels the gap rather than hanging off the can.
local function jetEmitter(color: Color3): ParticleEmitter
	local jet = Instance.new("ParticleEmitter")
	jet.Texture = SMOKE
	jet.Color = paintSequence(color)
	jet.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(0.6, 0.45),
		NumberSequenceKeypoint.new(1, 1),
	})
	jet.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.25),
		NumberSequenceKeypoint.new(1, 2.2),
	})
	jet.Lifetime = NumberRange.new(0.25, 0.4)
	jet.Speed = NumberRange.new(22, 30)
	jet.SpreadAngle = Vector2.new(8, 8)
	jet.Drag = 6
	jet.Rate = Sp.JET_RATE
	jet.EmissionDirection = Enum.NormalId.Top
	jet.Rotation = NumberRange.new(0, 360)
	jet.RotSpeed = NumberRange.new(-120, 120)
	jet.LightEmission = 0.25
	jet.Enabled = false
	return jet
end

-- What settles ON the kart. Slow, wide and long-lived where the jet is fast and thin — this is the
-- half that has to be opaque enough to swap a paint job behind.
local function cloudEmitter(colors: { Color3 }): ParticleEmitter
	local cloud = Instance.new("ParticleEmitter")
	cloud.Texture = SMOKE
	cloud.Color = driftSequence(colors)
	cloud.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.15, 0.2),
		NumberSequenceKeypoint.new(0.55, 0.35),
		NumberSequenceKeypoint.new(1, 1),
	})
	cloud.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 2),
		NumberSequenceKeypoint.new(0.5, 5.5),
		NumberSequenceKeypoint.new(1, 8),
	})
	cloud.Lifetime = NumberRange.new(Sp.CLOUD_LIFE * 0.75, Sp.CLOUD_LIFE)
	cloud.Speed = NumberRange.new(2, 5)
	cloud.SpreadAngle = Vector2.new(180, 180)
	cloud.Acceleration = Vector3.new(0, 2.5, 0) -- paint mist rises as it thins
	cloud.Drag = 3
	cloud.Rotation = NumberRange.new(0, 360)
	cloud.RotSpeed = NumberRange.new(-40, 40)
	cloud.Rate = 0
	cloud.Enabled = false
	return cloud
end

local function anchorPart(name: string, cf: CFrame): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Size = Vector3.one
	p.Transparency = 1
	p.Anchored = true
	p.CanCollide, p.CanQuery, p.CanTouch = false, false, false
	p.CastShadow = false
	p.CFrame = cf
	p.Parent = Workspace
	return p
end

function GarageSpray.stop()
	token += 1
	if conn then
		conn:Disconnect()
		conn = nil
	end
	for _, inst in live do
		inst:Destroy()
	end
	table.clear(live)
end

export type Opts = {
	color: Color3, -- the wrap's shell colour; also the whole palette when there is no skinId to read
	skinId: string?, -- dresses the cans in the wrap being sold, so what flies in is what lands
	kind: string?, -- which hiss (see GarageAudio)
	-- Run on the frame the jets open, under a deliberately heavy first pulse. This is where the kart
	-- comes OFF what it is wearing — see GarageUnlock, which owns what "off" means.
	onCover: (() -> ())?,
}

-- Returns false when there is nothing to spray, which is the caller's cue to play the hiss on its own.
function GarageSpray.play(pad: Pad, opts: Opts): boolean
	local color, skinId, kind = opts.color, opts.skinId, opts.kind
	local kart = pad.kart
	local tmpl = template()
	if not (kart and kart.Parent and tmpl) then
		return false
	end
	GarageSpray.stop()
	token += 1
	local my = token

	local box, size = kart:GetBoundingBox()
	local center = box.Position
	local span = math.max(size.X, size.Z)
	local radius = span * Sp.RADIUS_SPAN + Sp.RADIUS_PAD
	local hover = center + Vector3.new(0, size.Y * Sp.HEIGHT_SPAN + Sp.HEIGHT_PAD, 0)

	local skin = if skinId then KartShopConfig.skinById(skinId) else nil
	local colors = palette(skinId, color)
	local pattern = KartShopConfig.patternOf(skin)

	local cloudPart = anchorPart("SprayCloud", CFrame.new(center))
	cloudPart.Size = size * 0.9
	local cloud = cloudEmitter(colors)
	cloud.Parent = cloudPart
	table.insert(live, cloudPart)
	local flecks = if pattern then fleckEmitter(pattern) else nil
	if flecks then
		flecks.Parent = cloudPart
	end

	-- One can per colour where the wrap has few, so nothing sprays a colour the kart isn't getting;
	-- capped at CANS_MAX, and a wrap with more colours than cans simply shows the first few.
	local count = math.clamp(#colors, Sp.CANS_MIN, Sp.CANS_MAX)
	local cans = {}
	for i = 1, count do
		local can = tmpl:Clone()
		KartShopConfig.dressSprayCan(can, skinId)
		ghost(can)
		can:ScaleTo(Sp.CAN_SCALE)
		can.Parent = Workspace
		table.insert(live, can)

		local slot = (i - 1) / count * math.pi * 2 + math.random() * 0.3
		local nozzle = anchorPart("SprayJet", CFrame.new(hover))
		nozzle.Size = Vector3.new(0.2, 0.2, 0.2)
		-- Each can holds one of the wrap's colours, in role order: the shell colour goes on first.
		local jet = jetEmitter(colors[(i - 1) % #colors + 1])
		jet.Parent = nozzle
		table.insert(live, nozzle)
		-- Each can owns a slice of the kart rather than all of them hosing its middle: the coat reads as
		-- the whole body being covered, and the jets stay out of each other.
		local aimAt = center + Vector3.new(
			(math.random() - 0.5) * size.X * 0.7,
			(math.random() - 0.5) * size.Y * 0.5,
			(math.random() - 0.5) * size.Z * 0.7
		)
		cans[i] = { model = can, nozzle = nozzle, jet = jet, slot = slot, at = aimAt, bob = math.random() * 6 }
	end

	local t0 = os.clock()
	local nextPuff = Sp.IN
	local hissed, peeled = false, false
	local total = Sp.IN + Sp.SPRAY + Sp.OUT

	conn = RunService.RenderStepped:Connect(function()
		if token ~= my then
			return
		end
		local t = os.clock() - t0
		if t >= total then
			for _, c in cans do
				c.jet.Enabled = false
			end
			-- Handed to Debris rather than destroyed here: the cloud's last particles outlive the cans by
			-- their own lifetime, and cutting the emitter's parent takes them with it.
			if conn then
				conn:Disconnect()
				conn = nil
			end
			for _, inst in live do
				Debris:AddItem(inst, Sp.CLOUD_LIFE + 0.2)
			end
			table.clear(live)
			return
		end

		local spraying = t >= Sp.IN and t < Sp.IN + Sp.SPRAY
		if spraying and not hissed then
			hissed = true
			GarageAudio.hiss(kind)
			for _, c in cans do
				c.jet.Enabled = true
			end
			-- The cover pulse: one heavy burst so the kart is INSIDE the cloud on this frame rather than
			-- a tenth of a second later, because what happens next must not be seen happening.
			cloud:Emit(Sp.PUFF * Sp.COVER * #cans)
			if flecks then
				flecks:Emit(Sp.FLECK * #cans)
			end
			if opts.onCover then
				local ok, err = pcall(opts.onCover)
				if not ok then
					warn(`[GarageSpray] cover failed: {err}`)
				end
			end
		end
		if spraying and t >= nextPuff then
			nextPuff += Sp.PUFF_GAP
			cloud:Emit(Sp.PUFF * #cans)
			if flecks then
				flecks:Emit(Sp.FLECK * #cans)
			end
		elseif not spraying and hissed then
			for _, c in cans do
				c.jet.Enabled = false
			end
		end

		-- Three legs off one clock: fly in, orbit and hose, then peel away. `reach` is how far out the
		-- ring is at this instant; the aim is the same maths throughout, so a can is pointed at the kart
		-- from the moment it appears.
		local reach, lift, rattle = 1, 0, 0
		if t < Sp.IN then
			local u = t / Sp.IN
			local ease = 1 - (1 - u) ^ 3
			reach = Sp.FAR + (1 - Sp.FAR) * ease
			lift = (1 - ease) * 6
			rattle = (1 - u) * Sp.RATTLE
		elseif not spraying then
			local u = (t - Sp.IN - Sp.SPRAY) / Sp.OUT
			reach = 1 + (Sp.FAR - 1) * u * u
			lift = u * u * 5
			if not peeled then
				peeled = true
				for _, c in cans do
					fadeOut(c.model, Sp.OUT * 0.9)
				end
			end
		end

		local turn = math.min(t, Sp.IN + Sp.SPRAY) * Sp.SPIN
		for _, c in cans do
			local ang = c.slot + turn
			local pos = hover
				+ Vector3.new(math.cos(ang), 0, math.sin(ang)) * radius * reach
				+ Vector3.new(0, lift + math.sin(t * 5 + c.bob) * Sp.BOB, 0)
			local cf = aim(pos, c.at)
			if rattle > 0 then
				cf = cf * CFrame.Angles(math.sin(t * rattle) * 0.25, 0, math.cos(t * rattle * 1.3) * 0.25)
			end
			c.model:PivotTo(cf)
			c.nozzle.CFrame = cf * CFrame.new(0, NOZZLE_UP * Sp.CAN_SCALE, 0)
		end
	end)
	return true
end

return GarageSpray
