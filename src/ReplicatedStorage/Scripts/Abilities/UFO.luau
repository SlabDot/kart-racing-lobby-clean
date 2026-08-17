--!strict
--@title: UFO
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
-- Multi-target lock rides a private UFOTargetIds attr since Targeting holds only one.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Log = require(script.Parent.Parent:WaitForChild("Log"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Targeting = require(script.Parent.Util:WaitForChild("Targeting"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Traps = require(script.Parent.Util:WaitForChild("Traps"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local ActionFeed = require(script.Parent.Parent:WaitForChild("ActionFeed"))

local TARGET_ATTR = "UFOTargetIds"

local CONFIG = {
	Cooldown = 26,

	MinStuds = 0,
	MaxStuds = 90,
	MaxTargets = 1, -- ONE victim per cast. At 3 a pack (or the training dummies) spawned a squadron.

	-- The beam does not take hold the moment the saucer arrives: it hovers over its mark for `Time`
	-- first, and a victim who gets `Escape` studs SIDEWAYS in that window slips it. Sideways is measured
	-- against their heading at lock-on, so flooring it in a straight line never works — only a drift or
	-- a hard swerve does. `Grace` is the client's slack for the levitate attribute to replicate before
	-- it decides the abduction failed and flies the hull off empty-handed.
	Lock = {
		Time = 0.6,
		Escape = 18,
		Grace = 0.35,
	},

	Lift = 12, -- studs the beam hauls a victim up. Kept low on purpose; the "clips into the ground on the
	-- way down" was the release free-falling them, now fixed by an eased settle in Effects.Levitate.
	LevitateDuration = 5.0,

	-- The saucer ARRIVES over the caster and then hunts: it flies to its mark at Speed and the abduction
	-- only starts once it is overhead. Server and client derive the delay from this same table and the
	-- same two positions, so the beam landing and the actual levitate stay on the same beat.
	-- The hunt is a launch-and-accelerate, not a constant crawl. It LEAVES at the caster's own speed
	-- (a saucer launched from a kart doing 150 does not start from a standstill), then builds at
	-- `Accel` toward a cruise that is always `Overtake` faster than the kart that launched it — a flat
	-- speed meant a fast target simply outran the beam.
	Approach = {
		Cruise = 150, -- studs/sec floor for the cruise cap
		Overtake = 1.4, -- cruise is at least this multiple of the launch speed, so it always closes
		Accel = 280, -- studs/sec² it builds from the launch speed to the cruise
		MinLaunch = 45, -- a saucer cast from a stopped kart still leaves with some pace
		MinTime = 0.25, -- floor: a point-blank cast still reads as a hunt, not an instant grab
		MaxTime = 0.9, -- ceiling: a target out at MaxStuds can't eat the whole cast in transit
	},

	-- One saucer PER nearby enemy (up to MaxTargets). Each drops in from high overhead, tracks its own
	-- target while the beam holds it, then climbs back out.
	MatchScale = 0.6, -- authored saucer is ~50 studs wide; 0.6 fills the sky over a single kart
	SpawnHeight = 42, -- above the activator
	HoverAbove = 24, -- mockup fallback: hover height above its target (authored uses its beam reach)
	MoveAlpha = 0.12, -- tracking lerp toward the target each frame
	SpinRad = math.rad(120), -- rad/s
	VisualLinger = 1.0,

	EntryHeight = 130, -- how far above the hover spot the saucer starts its eased drop-in
	EntryTime = 0.55, -- descent duration
	ExitTime = 0.9, -- ascent + fade-out duration
	FlyOffTime = 2.2, -- `ExitFlyOff` looks instead: bank + wind-up, then blast off sideways
	-- No enemy in range at cast: the saucer loiters over the caster this long, grabbing the first enemy
	-- to wander into range; if none does, it climbs back up and vanishes.
	HoverWaitDuration = 2.5,
	LoiterHoverBonus = 8, -- extra height while searching, so the beam clearly hangs SHORT of the caster

	-- Fraction of the authored beams' reach the saucer hovers at ON A CAST. The beams are fixed-length,
	-- so at 1.0 the hull has to sit at their full reach — ~37 studs over the track for the stock saucer,
	-- which put it up near the skybox. Under 1 they overshoot through the kart and die in the ground,
	-- which still reads as a column of light; the garage preview has always done this (PreviewHoverScale).
	MatchHoverScale = 0.65,
	PreviewEntryHeight = 34, -- garage preview drop-in height (EntryHeight would start off-frame)

	HullColor = Color3.fromRGB(150, 152, 170),
	DomeColor = Color3.fromRGB(140, 230, 255),
	BeamColor = Color3.fromRGB(120, 255, 170),
	BeamWidth = 3.5,
	BeamTransparency = 0.5,
	SaucerDiameter = 14,
	HoverVolume = 1.5,

	PreviewScale = 0.5, -- the authored saucer is 50 studs wide; half fills the garage frame
	-- Fraction of the authored beams' reach to hover at. Under 1 the beams overshoot THROUGH the kart
	-- (they're fixed-length) — that still reads as a light column, and it keeps the saucer in frame.
	PreviewHoverScale = 0.7,
	-- Garage SHOWPIECE: hovers this far over the kart's roof and turns at this share of the look's
	-- own SpinRad. The cast's 120 deg/s is a saucer arriving; a ship merely parked overhead while you
	-- browse wants to look patient, not frantic.
	ShowpieceHover = 4.5,
	ShowpieceSpinFrac = 0.3,

	-- DRIFT-cast (cast while drifting, like Nitro's drift-nitro): instead of a saucer per kart, ONE
	-- mothership looms high over the pack and beams up EVERYONE in a far wider radius — higher, longer.
	SpecialScale = 1.7, -- drift-cast hull: ~85 studs across, the big one

	Special = {
		Radius = 150,
		MaxTargets = 8,
		Lift = 13,
		-- Drives BOTH the abduction and how long the hull keeps station before it starts its exit
		-- (runMothership departs at EntryTime + this), so raising it makes the ship linger too.
		LevitateDuration = 10.0,
		EntryHeight = 240, -- drops in from way up
		EntryTime = 0.95,
		HoverHeight = 55, -- looms this high over its FIXED world anchor (locked — it does NOT follow you)
		FrontOffset = 44, -- solo cast: anchor this far in front of the caster so the drop-in is in view
	},
}

local AUTHORED_SAUCER = "Models/UFO"
local HOVER_SOUND = "Hovering"

-- Cosmetic layer. A skin may override PALETTE, PROPORTIONS and its hull MODEL — never lift, duration,
-- radius or target count, which stay on CONFIG so the server's Effects.levitate calls can't diverge
-- from what the client draws. Hulls all live flat in AbilityAssets/UFO/Models and a skin names the one
-- it wants; the colours below only dress the procedural mockup if that model is missing.
type Look = {
	Model: string, -- asset path of the hull; a skin may ship its own instead of overriding Models/UFO
	HullColor: Color3,
	DomeColor: Color3,
	BeamColor: Color3,
	BeamWidth: number,
	BeamTransparency: number,
	SaucerDiameter: number,
	HoverAbove: number,
	MatchScale: number,
	PreviewScale: number,
	SpecialScale: number,
	SpecialHoverHeight: number, -- drift-cast hover; that path uses a fixed height, not the beam reach
	HoverScale: number, -- lifts above the authored beam reach; >1 leaves the beam short of the target
	SpinRad: number, -- yaw rate, rad/s
	ExitFlyOff: boolean, -- leave banked-and-blasting sideways instead of rising straight up and fading
	-- Garage SHOWPIECE width, as a multiple of the kart's own footprint. Sized off the kart rather
	-- than off PreviewScale because the hulls differ wildly (stock 50 studs, Mothership 75) and the
	-- podium lens frames one kart — scaling the authored widths straight through put the Mothership
	-- wider than the whole frame. A bigger multiple is how a bigger ship still reads as bigger.
	ShowpieceWidth: number,
}

local DEFAULT_LOOK: Look = {
	Model = AUTHORED_SAUCER,
	HullColor = CONFIG.HullColor,
	DomeColor = CONFIG.DomeColor,
	BeamColor = CONFIG.BeamColor,
	BeamWidth = CONFIG.BeamWidth,
	BeamTransparency = CONFIG.BeamTransparency,
	SaucerDiameter = CONFIG.SaucerDiameter,
	HoverAbove = CONFIG.HoverAbove,
	MatchScale = CONFIG.MatchScale,
	PreviewScale = CONFIG.PreviewScale,
	SpecialScale = CONFIG.SpecialScale,
	SpecialHoverHeight = CONFIG.Special.HoverHeight,
	HoverScale = 1,
	SpinRad = CONFIG.SpinRad,
	ExitFlyOff = false,
	ShowpieceWidth = 1.1,
}

local SKIN_LOOKS: { [string]: { [string]: any } } = {
	-- Ships its own authored hull (75.4 studs across vs the stock saucer's 50, with its own tractor
	-- beams reaching ~74 studs down), so the scales below are re-derived against that width rather
	-- than inherited. The colours only dress the procedural mockup if the model ever goes missing.
	UFO_Mothership = {
		Model = "Models/Mothership",
		HullColor = Color3.fromRGB(58, 52, 86),
		DomeColor = Color3.fromRGB(226, 150, 255),
		BeamColor = Color3.fromRGB(196, 120, 255),
		BeamWidth = 5.2,
		BeamTransparency = 0.42,
		SaucerDiameter = 20,
		HoverAbove = 30,
		MatchScale = 2.0, -- ~151 studs wide, hovering ~190 (stock saucer: 30 wide, 37 up)
		PreviewScale = 1.24, -- ~94 studs in the garage, hovering ~82 (stock: 25 wide, 21 up)
		SpecialScale = 5.2, -- ~392 studs for the drift-cast: the stock mothership is 85
		SpecialHoverHeight = 260, -- drift hover is a fixed height, so it raises on its own
		-- Rides above the authored beams' reach. The 2x scale already doubled hover on its own; this
		-- is the extra lift on top, and its cost is the beams stopping ~25 studs short of the kart.
		-- Past ~1.2 that gap starts reading as broken rather than as a light column.
		HoverScale = 1.15,
		SpinRad = math.rad(38), -- a hull this size reads wrong spinning at the stock 120°/s
		-- A hull this size rising straight up read as an elevator. It leaves like a ship instead.
		ExitFlyOff = true,
		ShowpieceWidth = 1.7, -- still clearly the big one, without eating the frame
	},
}

local function lookFor(skinId: string?): Look
	local override = if skinId then SKIN_LOOKS[skinId] else nil
	if not override then return DEFAULT_LOOK end
	local merged: any = table.clone(DEFAULT_LOOK)
	for k, v in override do
		merged[k] = v
	end
	return merged
end

-- Hovering plays FROM the abducted kart (parented to its body, so it's spatial and follows the lift).
-- Managed here rather than via Assets.playSound: that helper holds the Sound for the CLIP's length
-- (18s+), which would leave it droning long after the kart is set back down.
local function playHover(body: BasePart, life: number, volume: number, skinId: string?): Sound?
	local clone = Assets.get("UFO", "Sounds/" .. HOVER_SOUND, skinId)
	if not (clone and clone:IsA("Sound")) then return nil end
	local sound = clone :: Sound
	sound.Volume = VFX.gain(volume)
	sound.Parent = body
	sound:Play()
	task.delay(life, function()
		if not sound.Parent then return end
		TweenService:Create(sound, TweenInfo.new(0.4), { Volume = 0 }):Play()
		Debris:AddItem(sound, 0.5)
	end)
	return sound
end

-- Speed the saucer LEAVES the caster at: the kart's own, so a cast at pace launches at pace. Signed
-- on the kart (reverse is negative), and capped at the cruise floor so a rocket-boosted kart can't
-- launch a saucer that is already past its own top speed.
local function launchSpeed(kart: Model?): number
	local ap = CONFIG.Approach
	return math.clamp(math.abs(Karts.getSpeed(kart)), ap.MinLaunch, ap.Cruise)
end

-- The whole flight in one table, so the hull the client draws and the levitate the server schedules
-- are derived from the SAME curve. `dur` is what both sides time off; `raw` is the unclamped flight
-- the easing keeps its shape from, so a clamp shortens the trip without flattening the acceleration.
type Plan = { dur: number, raw: number, dist: number, v0: number, cruise: number }

local function distanceAt(t: number, v0: number, cruise: number): number
	local accel = CONFIG.Approach.Accel
	local tCap = math.max(0, (cruise - v0) / accel)
	if t <= tCap then return v0 * t + 0.5 * accel * t * t end
	local dCap = v0 * tCap + 0.5 * accel * tCap * tCap
	return dCap + cruise * (t - tCap)
end

-- Horizontal only — the hover height is constant, so counting the vertical gap would stretch the
-- flight of a target standing on a ramp.
local function planApproach(from: Vector3, to: Vector3, v0: number): Plan
	local ap = CONFIG.Approach
	local dist = Vector3.new(to.X - from.X, 0, to.Z - from.Z).Magnitude
	local cruise = math.max(ap.Cruise, v0 * ap.Overtake)
	local accel = ap.Accel
	local tCap = math.max(0, (cruise - v0) / accel)
	local dCap = distanceAt(tCap, v0, cruise)
	local raw = if dist <= dCap
		then (math.sqrt(v0 * v0 + 2 * accel * dist) - v0) / accel
		else tCap + (dist - dCap) / cruise
	return {
		dur = math.clamp(raw, ap.MinTime, ap.MaxTime),
		raw = math.max(raw, 1e-3),
		dist = dist,
		v0 = v0,
		cruise = cruise,
	}
end

-- Share of the gap closed at normalised flight progress `a`. Reads as a launch that keeps gaining
-- rather than the old symmetric ease-in-out, which spent its first third barely moving.
local function planFraction(plan: Plan, a: number): number
	if plan.dist <= 1e-3 then return a end
	return math.clamp(distanceAt(a * plan.raw, plan.v0, plan.cruise) / plan.dist, 0, 1)
end

-- Whether the tractor beam actually took hold. The server owns the levitate, so BOTH sides read the
-- capture off this one replicated deadline rather than each judging the dodge for themselves.
local function isHeld(kart: Model): boolean
	local until_ = kart:GetAttribute("Effect_Levitate_Until")
	return typeof(until_) == "number" and until_ > workspace:GetServerTimeNow()
end

-- Blocks for CONFIG.Lock.Time and reports whether the victim stayed under the beam. Yields, so it must
-- run on its own thread.
local function survivesLock(kart: Model): boolean
	local cf, origin = Karts.getCFrame(kart), Karts.getPos(kart)
	if not (cf and origin) then return false end
	local fwd = Vector3.new(-cf.RightVector.X, 0, -cf.RightVector.Z) -- kart forward is -RightVector here
	fwd = if fwd.Magnitude > 1e-3 then fwd.Unit else Vector3.new(0, 0, 1)
	local side = Vector3.new(-fwd.Z, 0, fwd.X)

	local deadline = os.clock() + CONFIG.Lock.Time
	while os.clock() < deadline do
		task.wait(0.05)
		if not (kart.Parent and Karts.getBody(kart)) then return false end
		local p = Karts.getPos(kart)
		if p and math.abs((p - origin):Dot(side)) >= CONFIG.Lock.Escape then return false end
	end
	return true
end

-- The drift-cast mothership is admin-only. AdminAuth owns the IsAdmin attribute and only the server can
-- write it, so reading it from OnServerActivated IS the authoritative gate; every client reads the same
-- replicated value purely to decide whether to draw the thing. This module is shared code, which is why
-- it goes through the attribute rather than requiring AdminAuth out of ServerScriptService.
-- AdminAuth.isAdmin passes in Studio, so playtesting still gets the mothership.
local function isAdminCaster(ownerId: number): boolean
	local player = Players:GetPlayerByUserId(ownerId)
	return player ~= nil and player:GetAttribute("IsAdmin") == true
end

local function serializeIds(ids: { number }): string
	local parts = {}
	for _, id in ids do
		table.insert(parts, tostring(id))
	end
	return table.concat(parts, ",")
end

local function readTargetKarts(activator: Model): { Model }
	local raw = activator:GetAttribute(TARGET_ATTR)
	local karts: { Model } = {}
	if typeof(raw) ~= "string" or raw == "" then return karts end
	for _, s in string.split(raw, ",") do
		local id = tonumber(s)
		if id then
			local kart = Karts.findByOwner(id)
			if kart then table.insert(karts, kart) end
		end
	end
	return karts
end

-- An admin force-cast names its victim outright and skips CanActivate, so the ordinary lock is
-- never written. Both halves read the victim off ctx instead of scanning from the caster.
local function forcedKart(ctx: any): Model?
	local id = if typeof(ctx) == "table" and typeof(ctx.forcedVictimId) == "number"
		then ctx.forcedVictimId
		else nil
	return if id then Karts.findByOwner(id) else nil
end

local function newPart(name: string, size: Vector3, color: Color3, transparency: number): BasePart
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.Color = color
	p.Material = Enum.Material.Neon
	p.Transparency = transparency
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	Traps.tagAsKartProbe(p) -- so kart wall-sweeps don't treat it as a wall
	return p
end

local function buildSaucer(lk: Look): (Model, BasePart)
	local model = Instance.new("Model")
	model.Name = "UFO_Mockup"

	local d = lk.SaucerDiameter
	local hull = newPart("Hull", Vector3.new(1.4, d, d), lk.HullColor, 0.1)
	hull.Shape = Enum.PartType.Cylinder
	hull.Parent = model
	model.PrimaryPart = hull

	local dome = newPart("Dome", Vector3.new(d * 0.5, d * 0.5, d * 0.5), lk.DomeColor, 0.35)
	dome.Shape = Enum.PartType.Ball
	dome.Parent = model

	local light = Instance.new("PointLight")
	light.Color = lk.BeamColor
	light.Range = 30
	light.Brightness = 3
	light.Parent = hull

	return model, hull
end

-- The authored saucer: real mesh hull, its own tractor Beams, and its own particle emitters (all
-- ship Enabled). Nil when the asset is missing so callers fall back to the mockup above.
local function loadAuthoredSaucer(scale: number, skinId: string?, lk: Look?): Model?
	local model = Assets.get("UFO", (lk or DEFAULT_LOOK).Model, skinId)
	if not (model and model:IsA("Model") and (model :: Model).PrimaryPart) then
		if model then model:Destroy() end
		return nil
	end
	local saucer = model :: Model
	saucer:ScaleTo(scale)
	for _, d in saucer:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true -- the emitter hosts are authored unanchored; they'd drop out of the hull
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.CastShadow = false
			Traps.tagAsKartProbe(d)
		end
	end
	return saucer
end

-- How far the authored beams hang below the pivot. They're fixed-length and point straight DOWN, so
-- the hover height must match their reach or the beam stops in mid-air short of the kart.
local function beamReach(model: Model): number
	local pivotY = model:GetPivot().Position.Y
	local lowest = pivotY
	for _, d in model:GetDescendants() do
		if d:IsA("Beam") then
			local a0, a1 = d.Attachment0, d.Attachment1
			if a0 then lowest = math.min(lowest, a0.WorldPosition.Y) end
			if a1 then lowest = math.min(lowest, a1.WorldPosition.Y) end
		end
	end
	return pivotY - lowest
end

-- `upright` for the authored mesh saucer; the mockup's hull is a Cylinder built on its side, so it
-- needs the 90° roll.
local function poseSaucer(model: Model, pos: Vector3, spin: number, upright: boolean?, lk: Look, tilt: CFrame?)
	local base = CFrame.new(pos) * (tilt or CFrame.identity) * CFrame.Angles(0, spin, 0)
	model:PivotTo(if upright then base else base * CFrame.Angles(0, 0, math.rad(90)))
	local dome = model:FindFirstChild("Dome") :: BasePart?
	if dome then
		dome.CFrame = base * CFrame.new(0, lk.SaucerDiameter * 0.18, 0)
	end
end

-- Garage SHOWPIECE: the saucer parked over the kart while the ability is merely selected. Sized to
-- the kart (see Look.ShowpieceWidth) rather than to the authored hull, hovering just clear of the
-- roof, turning slowly. Skin-aware: Mothership brings its own hull and its own width multiple.
-- Posed each frame from the kart's own bounding box, so it tracks the turntable without orbiting it.
-- The caller owns the lifetime; the loop ends by itself once the model is destroyed.
local function showpieceSaucer(kart: Model): Model?
	local skinId = Karts.getSkin(kart, "UFO")
	local lk = lookFor(skinId)
	local authored = loadAuthoredSaucer(1, skinId, lk)
	local saucer: Model = authored or (buildSaucer(lk))

	local _, ksize = kart:GetBoundingBox()
	local kartWidth = math.max(ksize.X, ksize.Z)
	local ext = saucer:GetExtentsSize()
	local hullWidth = math.max(ext.X, ext.Z)
	if hullWidth > 1e-3 then
		saucer:ScaleTo(saucer:GetScale() * ((kartWidth * lk.ShowpieceWidth) / hullWidth))
	end
	saucer.Parent = MatchScene.localVfxParent()

	local spinRate = lk.SpinRad * CONFIG.ShowpieceSpinFrac
	task.spawn(function()
		local spin = 0
		while saucer.Parent and kart.Parent do
			local dt = RunService.Heartbeat:Wait()
			spin += spinRate * dt
			local kcf, size = kart:GetBoundingBox()
			local top = kcf.Position.Y + size.Y * 0.5
			local hover = top + CONFIG.ShowpieceHover + saucer:GetExtentsSize().Y * 0.5
			poseSaucer(saucer, Vector3.new(kcf.Position.X, hover, kcf.Position.Z), spin, authored ~= nil, lk)
		end
	end)
	return saucer
end

local function easeOutBack(t: number): number
	local c1, c3 = 1.70158, 2.70158
	local u = t - 1
	return 1 + c3 * u * u * u + c1 * u * u
end

-- `ExitFlyOff` departure, driven by normalised exit progress `a`. The first `ChargeFrac` tilts the
-- leading edge up into `dir` and winds the spin while the hull squats; after that it rips away along
-- `dir` on a shallow climb. Travel is sized off the hull so the garage preview and the map-sized
-- drift-cast both leave frame at the same apparent speed.
local FLY_OFF = {
	ChargeFrac = 0.3,
	DistanceScale = 9, -- hull diameters travelled horizontally
	RiseScale = 2.2, -- hull diameters climbed (shallow: a fly-by, not a launch)
	SquatScale = 0.06, -- hull diameters it dips while winding up
	Tilt = math.rad(52),
	SpinRad = math.rad(200), -- extra yaw rate at full charge
}

-- `reach` scales the travel down for enclosed spaces (the garage showroom has walls; the map doesn't).
local function flyOffPose(landed: Vector3, dir: Vector3, diameter: number, a: number, reach: number?): (Vector3, CFrame, number)
	local r = reach or 1
	local charge = math.clamp(a / FLY_OFF.ChargeFrac, 0, 1)
	local blast = math.max(0, (a - FLY_OFF.ChargeFrac) / (1 - FLY_OFF.ChargeFrac))
	blast = blast * blast * blast -- hangs a beat at full tilt, then rips away
	local squat = diameter * FLY_OFF.SquatScale * charge * (1 - blast)
	local pos = landed
		+ dir * (diameter * FLY_OFF.DistanceScale * r * blast)
		+ Vector3.new(0, diameter * FLY_OFF.RiseScale * r * blast - squat, 0)
	local axis = Vector3.new(dir.Z, 0, -dir.X) -- horizontal, perpendicular to travel
	return pos, CFrame.fromAxisAngle(axis, FLY_OFF.Tilt * charge), FLY_OFF.SpinRad * charge
end

local function hullDiameter(model: Model): number
	local size = model:GetExtentsSize()
	return math.max(size.X, size.Z)
end

-- The authored hulls' own tractor Beams point straight down; they read as broken hanging off a banked
-- ship, so the departure cuts them (particles/lights stay — they sell the burn).
local function setSaucerBeams(model: Instance, enabled: boolean)
	for _, d in model:GetDescendants() do
		if d:IsA("Beam") then
			d.Enabled = enabled
		end
	end
end

-- Fade the whole saucer out (LocalTransparencyModifier leaves the authored transparencies intact so a
-- pooled/re-shown model still looks right) and cut its emitters/lights/beams past the halfway point.
local function setSaucerFade(model: Instance, alpha: number)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") or d:IsA("Decal") or d:IsA("Texture") then
			(d :: any).LocalTransparencyModifier = alpha
		elseif d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Trail") or d:IsA("Light") then
			(d :: any).Enabled = alpha < 0.5
		end
	end
end

-- One self-contained saucer with its own lifecycle: eased drop-in from high overhead OVER THE CASTER,
-- a hunt across to its mark, the abduction, then a climb back out. `centerGetter()` returns the world
-- point to hover over (a live target) or nil; `loiterGetter()` is the caster, which is both where the
-- saucer arrives and where it waits while nothing is in reach.
--
-- The drop-in always lands on the caster — a target is not chased until the hull is on screen, which is
-- what makes the ability read as a summon rather than as something that materialises on top of you.
-- Engages for `engageSeconds` once it ARRIVES over a target; if none appears within `waitSeconds`, it
-- leaves. `waitSeconds` only governs the pre-acquisition loiter: once a mark is taken the saucer sees
-- the flight through.
-- Its instances live in a private sub-scope so one saucer finishing never tears down its siblings.
local function runSaucer(
	parent: Scope.Scope,
	skinId: string?,
	centerGetter: () -> Vector3?,
	loiterGetter: () -> Vector3,
	engageSeconds: number,
	waitSeconds: number,
	-- The flight, when the caller already fixed it at cast (so the hull, the hover sound and the
	-- server's levitate all run off ONE curve). Omitted on the loitering path, where the mark isn't
	-- known yet and the plan is built at acquisition instead — as the server's poll also does.
	plan: Plan?,
	-- Launch speed for that late plan, sampled when the mark is taken rather than at cast.
	speedGetter: () -> number,
	-- Did the beam take hold? Polled once the lock window is up; false means the victim swerved out of
	-- it, and the hull leaves empty-handed instead of miming an abduction the server never applied.
	heldGetter: (() -> boolean)?
)
	local scope = Scope.new()
	parent:Add(function()
		scope:Clean()
	end)

	local lk = lookFor(skinId)
	local authored = loadAuthoredSaucer(lk.MatchScale, skinId, lk)
	local saucer: Model = authored or (buildSaucer(lk))
	saucer.Parent = MatchScene.localVfxParent()
	scope:Add(saucer)

	-- Only the authored branch takes MatchHoverScale: its height is DERIVED from beam geometry and came
	-- out far too high. The mockup's HoverAbove is already a hand-set low number.
	local hover = if authored
		then beamReach(saucer) * lk.HoverScale * CONFIG.MatchHoverScale
		else lk.HoverAbove * lk.HoverScale

	-- The mockup has no beams of its own — give it the procedural beam + ring the original used.
	local beam: BasePart? = nil
	local ring: BasePart? = nil
	if not authored then
		beam = newPart("Beam", Vector3.new(lk.BeamWidth, lk.BeamWidth, 1), lk.BeamColor, lk.BeamTransparency)
		beam.Parent = MatchScene.localVfxParent()
		scope:Add(beam)
		ring = newPart("Ring", Vector3.new(0.4, lk.BeamWidth * 2.4, lk.BeamWidth * 2.4), lk.BeamColor, 0.3)
		ring.Shape = Enum.PartType.Cylinder
		ring.Parent = MatchScene.localVfxParent()
		scope:Add(ring)
	end

	local pos = loiterGetter() + Vector3.new(0, hover + CONFIG.EntryHeight, 0)
	local spin = 0
	local t0 = os.clock()
	local acquiredAt: number? = nil -- when the hunt began (never before the drop-in has landed)
	local flight: Plan? = plan
	local engagedAt: number? = nil -- when it arrived overhead and the beam started charging
	local held = false
	local exitStart: number? = nil

	local flyOff = lk.ExitFlyOff == true
	local exitDur = if flyOff then CONFIG.FlyOffTime else CONFIG.ExitTime
	local diameter = hullDiameter(saucer)
	-- Captured on the first exit frame: the fly-off needs a FIXED departure point, and until then the
	-- hull is still tracking a moving victim.
	local exitFrom: Vector3? = nil
	local exitDir = Vector3.new(0, 0, 1)
	local beamsCut = false

	-- Arrival flash once the drop-in lands.
	task.delay(CONFIG.EntryTime, function()
		if scope.dead then return end
		VFX.burstSphere(pos, lk.BeamColor, 2, 10, 0.5)
	end)

	scope:Connect(RunService.Heartbeat, function(dt: number)
		if not saucer.Parent then
			scope:Clean()
			return
		end
		local now = os.clock()
		local el = now - t0
		spin += lk.SpinRad * dt

		local center = centerGetter()
		local origin = loiterGetter()
		-- Gated on the drop-in finishing, so the hunt starts from a saucer the caster can already see.
		if center and not acquiredAt and el >= CONFIG.EntryTime then
			acquiredAt = now
			if not flight then
				flight = planApproach(origin, center, speedGetter())
			end
		end
		local approach = if acquiredAt and flight
			then math.clamp((now - acquiredAt) / math.max((flight :: Plan).dur, 1e-3), 0, 1)
			else 0
		if approach >= 1 and not engagedAt then
			engagedAt = now
		end
		if engagedAt and not exitStart and heldGetter and not held then
			if now - (engagedAt :: number) >= CONFIG.Lock.Time + CONFIG.Lock.Grace then
				if heldGetter() then
					held = true
				else
					exitStart = now -- dodged: no hold to draw, so the hull gives up and leaves
				end
			end
		end

		if not exitStart then
			if engagedAt then
				if now - engagedAt >= engageSeconds then exitStart = now end
			-- Only ever gives up while it is EMPTY-HANDED and already landed. Testing `el` against
			-- waitSeconds alone bailed on frame one of a targeted cast (waitSeconds is 0 there, and
			-- nothing is acquired until the drop-in ends) — the saucer arrived and left without hunting.
			elseif not acquiredAt and not center and el >= CONFIG.EntryTime + waitSeconds then
				exitStart = now -- loitered the full wait, nobody came
			end
		end

		local tilt: CFrame? = nil
		-- Rides from the caster across to the mark, and sinks out of its search height as it closes.
		local aim = if center and flight
			then origin:Lerp(center, planFraction(flight :: Plan, approach))
			else origin
		local hoverH = hover + CONFIG.LoiterHoverBonus * (1 - approach)
		local landed = aim + Vector3.new(0, hoverH, 0)

		if exitStart then
			local a = math.clamp((now - (exitStart :: number)) / exitDur, 0, 1)
			local beamFade = a
			if flyOff then
				if not exitFrom then
					exitFrom = pos
					local flat = Vector3.new(pos.X, 0, pos.Z)
					exitDir = if flat.Magnitude > 1 then flat.Unit else Vector3.new(0, 0, 1)
				end
				local sr
				pos, tilt, sr = flyOffPose(exitFrom :: Vector3, exitDir, diameter, a)
				spin += sr * dt
				if not beamsCut and a >= FLY_OFF.ChargeFrac then
					beamsCut = true
					setSaucerBeams(saucer, false)
				end
				beamFade = math.clamp(a / FLY_OFF.ChargeFrac, 0, 1) -- beams retract over the wind-up
				setSaucerFade(saucer, math.max(0, (a - 0.8) / 0.2))
			else
				pos = pos:Lerp(landed + Vector3.new(0, CONFIG.EntryHeight, 0), 0.12)
				setSaucerFade(saucer, a)
			end
			if beam then beam.Transparency = lk.BeamTransparency + (1 - lk.BeamTransparency) * beamFade end
			if ring then ring.Transparency = 0.3 + 0.7 * beamFade end
			if a >= 1 then
				scope:Clean()
				return
			end
		elseif el < CONFIG.EntryTime then
			local a = easeOutBack(math.clamp(el / CONFIG.EntryTime, 0, 1))
			pos = (landed + Vector3.new(0, CONFIG.EntryHeight, 0)):Lerp(landed, a)
		else
			pos = pos:Lerp(landed, CONFIG.MoveAlpha)
		end

		poseSaucer(saucer, pos, spin, authored ~= nil, lk, tilt)

		if beam and ring then
			-- Only once it's overhead: a tractor beam raking across the track mid-flight would claim a
			-- hold the ability doesn't have yet.
			if center and engagedAt then
				local len = math.max(0.2, (pos - center).Magnitude)
				beam.Size = Vector3.new(lk.BeamWidth, lk.BeamWidth, len)
				beam.CFrame = CFrame.lookAt((pos + center) * 0.5, center)
				ring.CFrame = CFrame.new(center) * CFrame.Angles(0, 0, math.rad(90))
				if not exitStart then
					beam.Transparency = lk.BeamTransparency
					ring.Transparency = 0.3
				end
			else
				beam.Transparency = 1
				ring.Transparency = 1
			end
		end
	end)
end

-- DRIFT-cast payload: ONE oversized mothership that drops from the sky onto a FIXED world anchor
-- (captured at cast — the hull does NOT follow the caster), holds there while its tractor beams haul in
-- every abducted kart at once, then climbs back out and fades. The beams track each moving victim; the
-- ship stays world-locked. Procedural beams because the authored saucer's own beams only point down.
local function runMothership(
	parent: Scope.Scope,
	skinId: string?,
	anchor: Vector3,
	targetKarts: { Model }
)
	local scope = Scope.new()
	parent:Add(function()
		scope:Clean()
	end)
	local sp = CONFIG.Special
	local lk = lookFor(skinId)

	local authored = loadAuthoredSaucer(lk.SpecialScale, skinId, lk)
	local saucer: Model = authored or (buildSaucer(lk))
	saucer.Parent = MatchScene.localVfxParent()
	scope:Add(saucer)

	local beams: { BasePart } = {}
	local rings: { BasePart } = {}
	for i = 1, #targetKarts do
		local beam = newPart("MBeam" .. i, Vector3.new(lk.BeamWidth, lk.BeamWidth, 1), lk.BeamColor, lk.BeamTransparency)
		beam.Parent = MatchScene.localVfxParent()
		scope:Add(beam)
		beams[i] = beam
		local ring = newPart("MRing" .. i, Vector3.new(0.4, lk.BeamWidth * 2.4, lk.BeamWidth * 2.4), lk.BeamColor, 0.3)
		ring.Shape = Enum.PartType.Cylinder
		ring.Parent = MatchScene.localVfxParent()
		scope:Add(ring)
		rings[i] = ring
	end

	-- World-locked hover point: constant for the whole cast, so the ship holds its spot in the world.
	local landed = anchor + Vector3.new(0, lk.SpecialHoverHeight, 0)
	local pos = landed + Vector3.new(0, sp.EntryHeight, 0)
	local spin = 0
	local t0 = os.clock()
	local exitStart: number? = nil

	-- Departure heading, derived from the anchor so every client sends it the same way: radially out
	-- from the world origin, which on a map built around the origin points away from the track.
	local flyOff = lk.ExitFlyOff == true
	local exitDur = if flyOff then CONFIG.FlyOffTime else CONFIG.ExitTime
	local flat = Vector3.new(anchor.X, 0, anchor.Z)
	local exitDir = if flat.Magnitude > 1 then flat.Unit else Vector3.new(0, 0, 1)
	local diameter = hullDiameter(saucer)
	local beamsCut = false

	task.delay(sp.EntryTime, function()
		if not scope.dead then
			VFX.burstSphere(landed, lk.BeamColor, 3, 16, 0.7)
		end
	end)

	scope:Connect(RunService.Heartbeat, function(dt: number)
		if not saucer.Parent then
			scope:Clean()
			return
		end
		local now = os.clock()
		local el = now - t0
		spin += lk.SpinRad * 0.7 * dt -- the big hull turns slower

		if not exitStart and el >= sp.EntryTime + sp.LevitateDuration then
			exitStart = now
		end

		local fade = 0 -- the tractor beams' fade; the hull's is separate under ExitFlyOff
		local tilt: CFrame? = nil
		if exitStart then
			local a = math.clamp((now - (exitStart :: number)) / exitDur, 0, 1)
			if flyOff then
				local sr
				pos, tilt, sr = flyOffPose(landed, exitDir, diameter, a)
				spin += sr * dt
				if not beamsCut and a >= FLY_OFF.ChargeFrac then
					beamsCut = true
					setSaucerBeams(saucer, false)
				end
				fade = math.clamp(a / FLY_OFF.ChargeFrac, 0, 1) -- beams retract over the wind-up
				-- The hull stays solid through the blast and only dissolves once it's far out; fading it
				-- from the start would hide the departure it exists to show.
				setSaucerFade(saucer, math.max(0, (a - 0.8) / 0.2))
			else
				fade = a
				pos = pos:Lerp(landed + Vector3.new(0, sp.EntryHeight, 0), 0.1)
				setSaucerFade(saucer, fade)
			end
			if a >= 1 then
				scope:Clean()
				return
			end
		elseif el < sp.EntryTime then
			local a = easeOutBack(math.clamp(el / sp.EntryTime, 0, 1))
			pos = (landed + Vector3.new(0, sp.EntryHeight, 0)):Lerp(landed, a)
		else
			pos = landed -- world-locked hold: the hull stays put, it does NOT drift toward the player
		end
		poseSaucer(saucer, pos, spin, authored ~= nil, lk, tilt)

		for i, kart in targetKarts do
			local beam, ring = beams[i], rings[i]
			if not (beam and ring) then continue end
			local tp = if kart.Parent and Karts.getBody(kart) then Karts.getPos(kart) else nil
			if tp then
				local len = math.max(0.2, (pos - tp).Magnitude)
				beam.Size = Vector3.new(lk.BeamWidth, lk.BeamWidth, len)
				beam.CFrame = CFrame.lookAt((pos + tp) * 0.5, tp)
				beam.Transparency = lk.BeamTransparency + (1 - lk.BeamTransparency) * fade
				ring.CFrame = CFrame.new(tp) * CFrame.Angles(0, 0, math.rad(90))
				ring.Transparency = 0.3 + 0.7 * fade
			else
				beam.Transparency = 1
				ring.Transparency = 1
			end
		end
	end)
end

return {
	Id = "UFO",
	Name = "UFO",
	Icon = "🛸",
	Image = "rbxassetid://132361134055236",
	-- No longer advertises the drift-cast: that's the admin-only mothership now, and a shop blurb
	-- promising a combo the buyer can never trigger is a support ticket waiting to happen.
	Description = "A UFO locks onto the nearest racer, pulling them into the air for 3 seconds..",
	Cooldown = CONFIG.Cooldown,
	Config = CONFIG,

	-- Offensive, so an admin force-cast routes FROM the admin with the victim as the forced target
	-- instead of making the victim the caster (which abducted their neighbours, not them).
	Shape = "nearest",
	Range = CONFIG.MaxStuds,

	-- Selecting the ability parks the saucer overhead, slowly turning, before anything is played.
	-- Mothership swaps the hull AND its width multiple, so the skin reads at a glance.
	ShowPiece = {
		build = function(kart: Model): Instance?
			return showpieceSaucer(kart)
		end,
	},

	-- Castable even with nobody near: the lock may come back empty, and a target-less cast summons a
	-- single loitering saucer (see OnActivated). We still stamp whatever IS in range so each of them
	-- gets its own saucer.
	CanActivate = function(ownerId: number): (boolean, string?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return false, "no-kart" end

		local targets = Targeting.findAll(activator, {
			abilityId = "UFO",
			minStuds = CONFIG.MinStuds,
			maxStuds = CONFIG.MaxStuds,
			allyFilter = "enemy",
			requireLineOfSight = false,
			limit = CONFIG.MaxTargets,
		})

		local ids: { number } = {}
		for _, t in targets do
			local id = t.kart:GetAttribute("OwnerUserId")
			if typeof(id) == "number" then table.insert(ids, id) end
		end

		activator:SetAttribute(TARGET_ATTR, serializeIds(ids)) -- "" when nobody is near
		return true
	end,

	OnServerActivated = function(ownerId: number, ctx: any)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end

		local forced = forcedKart(ctx)

		-- DRIFT-cast (exactly like Nitro's drift-nitro): mothership — beam up the whole pack in a far
		-- wider radius, lifted higher and longer. Gated on the authoritative replicated `Drifting`
		-- attribute (OR the act.drift snapshot as backup), and on the caster being an ADMIN. Scanned
		-- fresh here, not from the lock. A non-admin drift-cast falls through to the ordinary saucer
		-- below rather than being refused: the mothership is a hidden perk, and a drift that silently
		-- did nothing would read as a bug.
		local drifting = activator:GetAttribute("Drifting") == true
			or (ctx ~= nil and ctx.act ~= nil and ctx.act.drift == true)
		-- A named victim never upgrades to the mothership: "UFO → PlayerX" must hit X, not the pack.
		if not forced and drifting and isAdminCaster(ownerId) then
			local sp = CONFIG.Special
			local found = Targeting.findAll(activator, {
				abilityId = "UFO",
				minStuds = CONFIG.MinStuds,
				maxStuds = sp.Radius,
				allyFilter = "enemy",
				requireLineOfSight = false,
				limit = sp.MaxTargets,
			})
			for _, t in found do
				Effects.levitate(t.kart, sp.Lift, sp.LevitateDuration)
				ActionFeed.report(ownerId, t.ownerId, "UFO")
			end
			return
		end

		-- Held until the saucer has actually flown from the caster to its mark (see runSaucer): the
		-- abduction is what the hull is DOING, so starting it at cast hauls the victim up under empty sky.
		-- Same table and same two positions the client draws the flight from. `entry` covers the drop-in,
		-- which only the cast-time targets wait through — a victim found later is picked up by a saucer
		-- that landed long ago.
		local function grabOnArrival(kart: Model, entry: boolean)
			local from, to = Karts.getPos(activator), Karts.getPos(kart)
			local flight = if from and to
				then planApproach(from, to, launchSpeed(activator)).dur
				else CONFIG.Approach.MinTime
			task.delay(flight + (if entry then CONFIG.EntryTime else 0), function()
				-- Re-checked on arrival: a victim who left or lost their kart in transit is simply missed.
				if not (kart.Parent and Karts.getBody(kart)) then return end
				if not survivesLock(kart) then return end
				if not (kart.Parent and Karts.getBody(kart)) then return end
				Effects.levitate(kart, CONFIG.Lift, CONFIG.LevitateDuration)
				ActionFeed.report(ownerId, kart:GetAttribute("OwnerUserId"), "UFO")
			end)
		end

		local locked = if forced then { forced } else readTargetKarts(activator)
		if #locked > 0 then
			for _, kart in locked do
				grabOnArrival(kart, true)
			end
			return
		end

		-- Nobody was in range at cast: the loitering saucer grabs the first enemy that wanders into
		-- range within the wait window. Poll on the server so the levitate stays authoritative.
		task.spawn(function()
			local deadline = os.clock() + CONFIG.HoverWaitDuration
			while os.clock() < deadline do
				if not activator.Parent then return end
				local found = Targeting.findAll(activator, {
					abilityId = "UFO",
					minStuds = CONFIG.MinStuds,
					maxStuds = CONFIG.MaxStuds,
					allyFilter = "enemy",
					requireLineOfSight = false,
					limit = CONFIG.MaxTargets,
				})
				if #found > 0 then
					for _, t in found do
						grabOnArrival(t.kart, false)
					end
					return
				end
				task.wait(0.15)
			end
		end)
	end,

	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?, ctx: any)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local actBody = Karts.getBody(activator)
		if not actBody then return end
		local skinId = Karts.getSkin(activator, "UFO")
		local exitTime = if lookFor(skinId).ExitFlyOff then CONFIG.FlyOffTime else CONFIG.ExitTime
		local forced = forcedKart(ctx)

		local scope = Scope.new()
		local function casterPos(): Vector3
			return Karts.getPos(activator) or actBody.Position
		end
		local function casterSpeed(): number
			return launchSpeed(activator)
		end

		-- DRIFT-cast: the mothership. Triggered off the replicated `Drifting` attribute (what Nitro's
		-- drift-nitro / Rocket's rapid-fire use — set every frame from state.drift by OwnKartView, so it's
		-- reliable and stays true through the whole slide) OR the press-frame act.drift snapshot as a
		-- backup, AND on the caster being an ADMIN. ONE giant saucer drops onto a FIXED anchor and beams
		-- the whole pack at once. Every client evaluates the same gate so what's drawn matches what the
		-- server actually applied — the server re-checks it independently.
		local drifting = activator:GetAttribute("Drifting") == true
			or (ctx ~= nil and ctx.act ~= nil and ctx.act.drift == true)
		local admin = isAdminCaster(ownerId)
		local mothership = drifting and admin and not forced
		if RunService:IsStudio() then
			Log.printf("[UFO] cast — Drifting attr=%s act.drift=%s admin=%s -> mothership=%s",
				tostring(activator:GetAttribute("Drifting")),
				tostring(ctx and ctx.act and ctx.act.drift),
				tostring(admin),
				tostring(mothership))
		end
		if mothership then
			local sp = CONFIG.Special
			local found = Targeting.findAll(activator, {
				abilityId = "UFO",
				minStuds = CONFIG.MinStuds,
				maxStuds = sp.Radius,
				allyFilter = "enemy",
				requireLineOfSight = false,
				limit = sp.MaxTargets,
			})
			local targetKarts: { Model } = {}
			for _, t in found do
				table.insert(targetKarts, t.kart)
				playHover(t.body, sp.LevitateDuration + CONFIG.VisualLinger, CONFIG.HoverVolume, skinId)
			end
			playHover(actBody, sp.EntryTime + sp.LevitateDuration + CONFIG.VisualLinger, CONFIG.HoverVolume, skinId)

			-- FIXED world anchor, detached from the caster: over the pack's centroid if there is one,
			-- else a point in FRONT of the caster so the drop-in is squarely in view (kart forward is
			-- -Body.RightVector in this game, not LookVector).
			local anchor: Vector3
			if #targetKarts > 0 then
				local sum = Vector3.zero
				for _, kart in targetKarts do
					sum += Karts.getPos(kart) or casterPos()
				end
				anchor = sum / #targetKarts
			else
				local cf = Karts.getCFrame(activator) or actBody.CFrame
				local fwd = Vector3.new(-cf.RightVector.X, 0, -cf.RightVector.Z)
				fwd = if fwd.Magnitude > 1e-3 then fwd.Unit else Vector3.new(0, 0, 1)
				anchor = casterPos() + fwd * sp.FrontOffset
			end
			runMothership(scope, skinId, anchor, targetKarts)
			scope:CleanAfter(sp.EntryTime + sp.LevitateDuration + exitTime + CONFIG.VisualLinger + 0.5)
			return
		end

		local targets: { Model } = {}
		for _, kart in (if forced then { forced } else readTargetKarts(activator)) do
			if Karts.getBody(kart) then table.insert(targets, kart) end
		end

		if #targets > 0 then
			-- One saucer per enemy in range. Every one of them drops in over the CASTER and then flies to
			-- its own mark, so a cast on three karts reads as a squadron launching rather than as three
			-- hulls blinking into existence across the map.
			for _, kart in targets do
				local flight = planApproach(casterPos(), Karts.getPos(kart) or casterPos(), launchSpeed(activator))
				-- Held for the flight: the hover bed belongs to a saucer overhead, and at cast it is still
				-- sat over the caster. Re-resolved on arrival so it rides the body the victim has THEN.
				task.delay(CONFIG.EntryTime + flight.dur + CONFIG.Lock.Time + CONFIG.Lock.Grace, function()
					local body = if kart.Parent then Karts.getBody(kart) else nil
					if body and isHeld(kart) then
						playHover(body, CONFIG.LevitateDuration + CONFIG.VisualLinger, CONFIG.HoverVolume, skinId)
					end
				end)
				local function live(): Vector3?
					return if kart.Parent and Karts.getBody(kart) then Karts.getPos(kart) else nil
				end
				runSaucer(scope, skinId, live, casterPos, CONFIG.Lock.Time + CONFIG.LevitateDuration, 0, flight, casterSpeed, function()
					return kart.Parent ~= nil and isHeld(kart)
				end)
			end
			scope:CleanAfter(CONFIG.EntryTime + CONFIG.Approach.MaxTime + CONFIG.Lock.Time + CONFIG.LevitateDuration + exitTime + CONFIG.VisualLinger + 0.5)
		else
			-- Nobody near: one saucer drops in over the caster and loiters, locking onto the first enemy
			-- to enter range; if none does, it climbs back out and vanishes.
			playHover(actBody, CONFIG.HoverWaitDuration + CONFIG.LevitateDuration + CONFIG.VisualLinger, CONFIG.HoverVolume, skinId)
			local locked: Model? = nil
			local function scan(): Vector3?
				if locked and locked.Parent and Karts.getBody(locked) then
					return Karts.getPos(locked)
				end
				locked = nil
				local found = Targeting.findAll(activator, {
					abilityId = "UFO",
					minStuds = CONFIG.MinStuds,
					maxStuds = CONFIG.MaxStuds,
					allyFilter = "enemy",
					requireLineOfSight = false,
					limit = 1,
				})
				local t = found[1]
				if t then
					locked = t.kart
					return Karts.getPos(t.kart)
				end
				return nil
			end
			runSaucer(scope, skinId, scan, casterPos, CONFIG.Lock.Time + CONFIG.LevitateDuration, CONFIG.HoverWaitDuration, nil, casterSpeed, function()
				return locked ~= nil and (locked :: Model).Parent ~= nil and isHeld(locked :: Model)
			end)
			scope:CleanAfter(CONFIG.EntryTime + CONFIG.HoverWaitDuration + CONFIG.Approach.MaxTime + CONFIG.Lock.Time + CONFIG.LevitateDuration + exitTime + CONFIG.VisualLinger + 0.5)
		end
	end,

	-- Garage preview: the AUTHORED saucer, spinning over the kart and beaming it up with its own
	-- tractor beams + emitters. It holds a FIXED world spot so the kart visibly rises INTO the beam.
	Preview = function(kart, kit, _ctx)
		local body = Karts.getBody(kart)
		if not body then return end

		local PREVIEW_LIFE = 4.5
		local RISE, FALL = 0.6, 0.7
		local LIFT = CONFIG.Lift * 0.5

		local scope = Scope.new()
		local skinId = Karts.getSkin(kart, "UFO")
		local lk = lookFor(skinId)
		local authored = loadAuthoredSaucer(lk.PreviewScale, skinId, lk)
		local saucer: Model = authored or buildSaucer(lk)

		-- Hover off the authored beams' reach; the mockup has no beams of its own, so it keeps the
		-- procedural beam + ring.
		local hover, beam, ring
		if authored then
			hover = beamReach(saucer) * CONFIG.PreviewHoverScale * lk.HoverScale
		else
			hover = lk.HoverAbove
			beam = newPart("Beam", Vector3.new(lk.BeamWidth, lk.BeamWidth, 1), lk.BeamColor, lk.BeamTransparency)
			beam.Parent = MatchScene.localVfxParent()
			ring = newPart("Ring", Vector3.new(0.4, lk.BeamWidth * 2.4, lk.BeamWidth * 2.4), lk.BeamColor, 0.3)
			ring.Shape = Enum.PartType.Cylinder
			ring.Parent = MatchScene.localVfxParent()
			scope:Add(beam)
			scope:Add(ring)
			CollectionService:AddTag(beam, "AbilityPreviewFX")
			CollectionService:AddTag(ring, "AbilityPreviewFX")
			VFX.burstSphere(body.Position + Vector3.new(0, hover, 0), lk.BeamColor, 2, 10, 0.5)
		end
		saucer.Parent = MatchScene.localVfxParent()
		scope:Add(saucer)
		CollectionService:AddTag(saucer, "AbilityPreviewFX") -- PreviewKit.TAG: wiped on the next preview

		-- Captured once: the saucer parks above the kart's REST spot, so the lift closes the gap.
		local ufoPos = body.Position + Vector3.new(0, hover, 0)
		local spin = 0
		local t0 = os.clock()

		-- ExitFlyOff skins don't just vanish at the end of the clip: as the kart is set back down the
		-- hull banks and blasts out ACROSS the frame. Lateral, not along the kart's forward axis — the
		-- preview is framed head-on (HOLD_FACING), so forward would fly it straight at the camera.
		local flyOff = lk.ExitFlyOff == true
		local departAt = PREVIEW_LIFE - FALL
		local diameter = hullDiameter(saucer)
		local look = body.CFrame.LookVector
		local exitDir = Vector3.new(look.X, 0, look.Z)
		exitDir = if exitDir.Magnitude > 1e-3 then exitDir.Unit else Vector3.new(1, 0, 0)
		local beamsCut = false
		local clipLife = if flyOff then departAt + CONFIG.FlyOffTime else PREVIEW_LIFE
		local hoverSound = playHover(body, clipLife, CONFIG.HoverVolume, skinId)
		if hoverSound then
			-- Still parented to the kart (so it rides the lift), but full-volume well past wherever the
			-- garage camera sits — the preview must always be audible, however far out the showroom is.
			hoverSound.RollOffMinDistance = 250
		end

		scope:Connect(RunService.Heartbeat, function(dt: number)
			if not (saucer.Parent and body.Parent) then
				scope:Clean() -- the next preview's tag-wipe took our parts
				return
			end
			spin += lk.SpinRad * dt
			local el = os.clock() - t0
			local posNow: Vector3
			local tilt: CFrame? = nil
			if flyOff and el > departAt then
				local e = math.clamp((el - departAt) / CONFIG.FlyOffTime, 0, 1)
				local sr
				-- Short travel: the garage showroom has walls, and the camera pans after it — at full
				-- reach it clears the frame before the pan has started.
				posNow, tilt, sr = flyOffPose(ufoPos, exitDir, diameter, e, 0.32)
				spin += sr * dt
				if not beamsCut and e >= FLY_OFF.ChargeFrac then
					beamsCut = true
					setSaucerBeams(saucer, false)
				end
				setSaucerFade(saucer, math.max(0, (e - 0.8) / 0.2))
				-- Hand the hull's real position to the camera: the garage shot is camera-LOCAL and has no
				-- way to know where the ship went, so a hand-timed pan just swings at empty sky. Released
				-- before the end, not on the last frame — the camera needs room to ease off the track
				-- while the hull is still fading, or the return reads as a cut.
				kit.aim(if e < 0.7 then posNow else nil)
			else
				-- Eased drop-in from PreviewEntryHeight above the park spot, settling with a slight overshoot.
				local a = easeOutBack(math.clamp(el / CONFIG.EntryTime, 0, 1))
				posNow = ufoPos + Vector3.new(0, CONFIG.PreviewEntryHeight * (1 - a), 0)
			end
			poseSaucer(saucer, posNow, spin, authored ~= nil, lk, tilt)
			if not (beam and ring) then return end
			if tilt then
				beam.Transparency = 1
				ring.Transparency = 1
				return
			end
			local c = body.Position
			local len = math.max(0.2, (posNow - c).Magnitude)
			beam.Size = Vector3.new(lk.BeamWidth, lk.BeamWidth, len)
			beam.CFrame = CFrame.lookAt((posNow + c) * 0.5, c)
			ring.CFrame = CFrame.new(c) * CFrame.Angles(0, 0, math.rad(90))
		end)

		-- Abduction: rise into the beam, hang there helpless (bob + slow yaw + sway), then set down.
		kit.anim(PREVIEW_LIFE, function(_, el)
			local t
			if el < RISE then
				t = el / RISE
			elseif el < PREVIEW_LIFE - FALL then
				t = 1
			else
				t = math.max(0, 1 - (el - (PREVIEW_LIFE - FALL)) / FALL)
			end
			t = t * t * (3 - 2 * t)
			local bob = math.sin(el * 4) * 0.6 * t
			return CFrame.new(0, LIFT * t + bob, 0)
				* CFrame.Angles(0, math.rad(45) * el * t, math.rad(7) * math.sin(el * 3) * t)
		end)

		scope:Add(function()
			kit.aim(nil)
		end)
		scope:CleanAfter(clipLife)
	end,
}
