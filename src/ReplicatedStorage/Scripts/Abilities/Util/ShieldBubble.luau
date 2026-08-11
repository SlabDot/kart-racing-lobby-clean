--!strict
--@title: Abilities.Util.ShieldBubble
--[[@description:
	Bubble shell for Shield -- one authored dome (a single mesh, or a folder of tiles) that fits
	itself to the kart, since templates run 10-20 studs long and Giant/Mini rescale them mid-race.
	A still shell welds to the Body and costs nothing per frame; see the follow tiers in spawn().
	spawn() is the in-race shell; preview() is the garage variant, which welds nothing and so
	can scale out as well as in.
]]

local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Assets = require(script.Parent:WaitForChild("Assets"))
local Karts = require(script.Parent:WaitForChild("Karts"))

local ShieldBubble = {}

local KART_PROBE_TAG = "KartProbe"

-- Authored hexagon transparency; the reveal and shimmer both tween against this.
local BASE_TRANSPARENCY = 0.67
local SHIMMER_TRANSPARENCY = 0.3
-- Shell inner face vs the kart's footprint radius. Below 1.0 the wheel corners kiss the
-- shell, which is the snug look -- raise it if a kart starts poking through.
local FIT_PADDING = 0.92
-- Ceiling on the fitted radius at kart scale 1, with headroom over the widest measured kart
-- (Kart7_RoadHog, 11.0 studs centre to corner).
local MAX_FIT_RADIUS = 13

local GROW_TIME = 0.26
local GROW_FROM = 0.5
local REVEAL_TIME = 0.3
local FADE_TIME = 0.28

-- Shaped skins whose crystals telescope out after the membrane forms (see driveEmerge).
local EMERGE_TIME = 0.4
local EMERGE_STAGGER = 0.35

local SHIMMER_INTERVAL = 0.16
local SHIMMER_COUNT = 5

-- IMPACT (something hit the shield and was refused)
local IMPACT_TIME = 0.45 -- how long the ripple takes to cross the shell
local IMPACT_SWELL = 0.09 -- peak extra scale, as a fraction
local IMPACT_FLASH = 0.05 -- transparency a tile flashes to as the wave passes it
local IMPACT_COOLDOWN = 0.07 -- an AoE lands on every tile at once; one ripple is enough

-- Particles are emitted into WORLD space unless locked, so at racing speed a 1-second particle ends up
-- a hundred studs behind the kart and the shell drags a comet tail. Locked, they ride the shell. The
-- break burst deliberately unlocks first: an explosion should stay where it happened.
local function lockParticles(root: Instance, locked: boolean)
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") and d:GetAttribute("WorldSpace") ~= true then
			d.LockedToPart = locked
		end
	end
end

-- COLOUR SKINS -------------------------------------------------------------------------------------
-- The shell is one authored model shared by every skin, so a colour skin recolours the per-cast
-- CLONE in place rather than shipping a duplicate model -- the SlimeThrow_Tomato route. lookFor()
-- stands the tint DOWN the moment a skin authors its own Skins/<id>/VFX/Bubble, because that art is
-- meant to win outright (the same way rigTint switches off once real art exists).
export type BubbleLook = {
	Tile: Color3, -- hexagon colour
	Material: Enum.Material?, -- tile material; Neon reads as hotter, denser energy
	Particle: Color3?, -- emitter / beam / spark colour (defaults to Tile)
	Rest: number?, -- resting hexagon transparency (defaults to BASE_TRANSPARENCY)
}

local LOOKS: { [string]: BubbleLook } = {
	Shield_Crimson = {
		Tile = Color3.fromRGB(255, 58, 48),
		Material = Enum.Material.Neon,
		Rest = 0.55, -- a hotter dome sits a touch more solid than the cool glass default
	},
}

local function lookFor(skinId: string?): BubbleLook?
	if not skinId then
		return nil
	end
	local look = LOOKS[skinId]
	if not look then
		return nil
	end
	if Assets.has("Shield", "Skins/" .. skinId .. "/VFX/Bubble") then
		return nil -- the skin authored its own shell; let that art speak for itself
	end
	return look
end

local function applyLook(model: Model, hexes: { BasePart }, look: BubbleLook?)
	if not look then
		return
	end
	for _, p in hexes do
		p.Color = look.Tile
		if look.Material then
			p.Material = look.Material
		end
	end
	Assets.recolourVFX(model, { look.Particle or look.Tile })
end

local function restTransparency(look: BubbleLook?): number
	return if look and look.Rest then look.Rest else BASE_TRANSPARENCY
end

-- IDLE ANIMATION ----------------------------------------------------------------------------------
-- A shaped skin can carry number attributes to bring its shell alive: SpinSpeed (deg/sec turntable),
-- PulseAmp/PulseSpeed (a breathing scale), WobbleAmp/WobbleSpeed (a soft nod), BobAmp/BobSpeed (a
-- vertical hover), FloatAmp/FloatSpeed (per-`Orbiter` drift along the shell's up axis). All optional;
-- a shell with none rides the kart's own rotation and sits still on it.
type Anim = { spin: number?, pAmp: number, pSpd: number, wAmp: number, wSpd: number, bAmp: number, bSpd: number, fAmp: number, fSpd: number }

local function readAnim(model: Instance): Anim
	local function num(name: string): number?
		local v = model:GetAttribute(name)
		return if typeof(v) == "number" then v else nil
	end
	local spin = num("SpinSpeed")
	return {
		spin = if spin and spin ~= 0 then math.rad(spin) else nil,
		pAmp = num("PulseAmp") or 0,
		pSpd = num("PulseSpeed") or 0,
		wAmp = num("WobbleAmp") or 0,
		wSpd = num("WobbleSpeed") or 0,
		bAmp = num("BobAmp") or 0,
		bSpd = num("BobSpeed") or 0,
		fAmp = num("FloatAmp") or 0,
		fSpd = num("FloatSpeed") or 0,
	}
end

local function animated(a: Anim): boolean
	return a.spin ~= nil or a.pAmp > 0 or a.wAmp > 0 or a.bAmp > 0 or a.fAmp > 0
end

-- Extra rotation for elapsed time `el`: turntable spin + a two-axis wobble that never repeats cleanly.
local function animRot(a: Anim, el: number): CFrame
	local cf = CFrame.identity
	if a.spin then
		cf = cf * CFrame.Angles(0, a.spin * el, 0)
	end
	if a.wAmp > 0 then
		cf = cf * CFrame.Angles(math.sin(el * a.wSpd) * a.wAmp, 0, math.cos(el * a.wSpd * 0.7) * a.wAmp * 0.6)
	end
	return cf
end

-- An animated shell tracks the kart's POSITION only. Inheriting its rotation made the ring flick and
-- jiggle every time the kart turned or hit a ramp; held level it reads as its own object orbiting the
-- kart. A still shell keeps the kart's full CFrame -- it welds and rides the bodywork.
local function ringBase(cf: CFrame, isAnim: boolean): CFrame
	return if isAnim then CFrame.new(cf.Position) else cf
end

-- World-vertical hover offset (studs) for elapsed `el`, scaled to the fitted shell.
local function animBob(a: Anim, el: number, scale: number): number
	return if a.bAmp > 0 then math.sin(el * a.bSpd) * a.bAmp * scale else 0
end

-- Rest pose of each `Orbiter` sub-model in the UNSCALED shell's own space -- capture before any
-- ScaleTo or the offsets come back pre-scaled. Empty for most skins.
type Orbiter = { model: Model, rest: CFrame }

local function orbitersOf(model: Model): { Orbiter }
	local out: { Orbiter } = {}
	local toLocal = model:GetPivot():Inverse()
	for _, d in model:GetDescendants() do
		if d:IsA("Model") and d.Name == "Orbiter" then
			local m = d :: Model
			table.insert(out, { model = m, rest = toLocal * m:GetPivot() })
		end
	end
	return out
end

-- Each orbiter keeps its authored angle to the kart and only drifts along the shell's up axis: a
-- panel held in formation reads as a shield, the same panel rotating on its own axis reads as debris.
-- Positioned absolutely off `base` every frame so repeated ScaleTo can't accumulate drift into it.
local function floatOrbiters(model: Model, orbiters: { Orbiter }, a: Anim, el: number, base: CFrame)
	if a.fAmp <= 0 then
		return
	end
	-- GetScale, not the caller's fit factor: the rest poses were captured unscaled, so they have to
	-- ride whatever ScaleTo has actually been applied this frame.
	local scale = model:GetScale()
	for i, o in orbiters do
		local rise = math.sin(el * a.fSpd + i * 2.1) * a.fAmp
		o.model:PivotTo(base * CFrame.new((o.rest.Position + Vector3.yAxis * rise) * scale) * o.rest.Rotation)
	end
end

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

-- The pieces the reveal / shimmer / impact ripple act on. Named for the original shell, which really
-- was a folder of 148 hexagon tiles; a shell is now just as likely to be ONE mesh.
--
-- No Hexagons folder = take every VISIBLE part in the model. The transparency test is load-bearing,
-- not a tidy-up: a shell is built around invisible structure (the weld root, an emitter mount), and
-- the reveal drives whatever it is handed from 1 to the rest transparency -- so sweeping an invisible
-- part would MAKE it visible, hanging a solid 33-stud box around the kart.
local function hexagonsOf(model: Model): { BasePart }
	local out: { BasePart } = {}
	local folder = model:FindFirstChild("Hexagons")
	if folder then
		for _, p in folder:GetChildren() do
			if p:IsA("BasePart") then
				table.insert(out, p)
			end
		end
		return out
	end
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") and d.Transparency < 1 then
			table.insert(out, d)
		end
	end
	return out
end

-- Smallest hexagon distance from the shell centre = the clearance the kart must fit
-- inside. Measured off the clone rather than hardcoded so a re-exported model still fits.
local function innerRadius(centre: Vector3, hexes: { BasePart }): number
	local r = math.huge
	for _, p in hexes do
		local d = (p.Position - centre).Magnitude
		-- A one-piece membrane sits ON the centre, so its distance is 0 and fitScale would
		-- divide by it: its own half-extent is the clearance the kart has to fit inside.
		r = math.min(r, if d < 1e-2 then math.min(p.Size.X, p.Size.Y, p.Size.Z) * 0.5 else d)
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

-- Weld (JointInstance), NOT WeldConstraint: Model:ScaleTo rescales a Weld's C0 but not a
-- WeldConstraint's captured offset, so the grow and the impact swell would leave every tile at its
-- full-size offset while the parts themselves scaled. Same reason BalloonRig welds its props.
-- `under` overrides where the joint is parented. It matters: Model:ScaleTo rescales the C0 of every
-- Weld beneath the model, which is what keeps the shell's own joints correct through the grow -- but
-- is exactly wrong for the joint tying the shell to the KART, whose C0 is measured from the body.
local function weldJoint(parent: BasePart, child: BasePart, under: Instance?): Weld
	local w = Instance.new("Weld")
	w.Part0 = parent
	w.Part1 = child
	w.C0 = parent.CFrame:Inverse() * child.CFrame
	w.Parent = under or child
	return w
end

-- Collapse the shell into ONE anchored assembly rooted on `root`, so moving it is a single CFrame
-- write instead of ~150. prepare() anchors every part, and a PivotTo on an all-anchored model
-- rewrites each of their CFrames individually -- which on the base shell (148 MeshParts) was the
-- most expensive thing any ability does per frame, paid once per shielded kart, bots included.
--
-- The cost is that welded children resolve on the PHYSICS step, which lands after this frame is
-- drawn, so the tiles trail the root by one frame (~4 studs at racing pace, constant, and less the
-- higher the framerate). That is a better artifact than the alternative -- a time-throttled pivot
-- lags by a whole interval AND jitters -- and the shell does not need to be frame-exact.
--
-- NOT used on a shell with Crystal / Orbiter sub-models: those are ScaleTo'd and PivotTo'd
-- individually per frame, and a Weld parented inside one of them is a descendant of it, so that
-- sub-model's own ScaleTo would rescale a C0 measured from the shell root and fling the piece.
local function weldShell(model: Model, root: BasePart)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") and d ~= root then
			d.Anchored = false
			weldJoint(root, d)
		end
	end
	root.Anchored = true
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
-- Put the model's PIVOT on the middle of the visible shell.
--
-- Everything downstream measures from the pivot: the clearance radius the fit divides by, the point
-- the shell is centred on the kart's chassis, the origin the reveal sweeps out from, and the point
-- ScaleTo grows about. All of that assumed the authored root sits in the middle of the dome, which is
-- an assumption about ART, and art does not have to honour it -- the current shell's mesh sits 20
-- studs above its root part, which as a "radius" made the fit 24% too small and hung the dome that
-- far over the kart's roof.
--
-- Fixed here rather than in the model so a re-export can put the root wherever is convenient. Uses
-- PivotOffset, so GetPivot/PivotTo/ScaleTo all pick it up for free and no geometry moves.
local function recentrePivot(model: Model, tiles: { BasePart })
	local root = model.PrimaryPart
	if not root or #tiles == 0 then return end
	local min, max = tiles[1].Position, tiles[1].Position
	for _, p in tiles do
		min = min:Min(p.Position - p.Size * 0.5)
		max = max:Max(p.Position + p.Size * 0.5)
	end
	root.PivotOffset = CFrame.new(root.CFrame:PointToObjectSpace((min + max) * 0.5))
end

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
	recentrePivot(clone, hexes)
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
-- Measured off the CHASSIS (Karts.chassisBounds), never the raw bounding box: anything else an
-- ability had already parented into the kart -- balloons riding a dozen studs over the roof most of
-- all -- was being fitted around, which is where the giant shells came from.
function ShieldBubble.fitScale(kart: Model, authoredInner: number?): number
	local _, kartSize = Karts.chassisBounds(kart)
	local half = kartSize * 0.5
	local fitRadius = math.max(Vector3.new(half.X, 0, half.Z).Magnitude, half.Y * 1.05)
	-- Backstop, in kart-scale units so Giant/Mini still fit honestly: no measurement, however
	-- contaminated, may put a dome bigger than a kart could plausibly be around a racer.
	fitRadius = math.min(fitRadius, MAX_FIT_RADIUS * math.max(kart:GetScale(), 0.05))
	return (fitRadius * FIT_PADDING) / (authoredInner or ShieldBubble.AUTHORED_INNER_RADIUS)
end

local nextRigId = 0

-- One shell per owner: a re-cast (or a force-cast) tears the previous one down first so
-- two shells can never share a body.
local activeByOwner: { [number]: () -> () } = {}
-- The live shell's impact handler, so a blocked hit can reach the shell that blocked it.
local impactByOwner: { [number]: (Vector3?) -> () } = {}

-- Something hit `ownerId`'s shield and was refused. `dir` is the WORLD direction the hit came from;
-- without one the ripple starts at the nose. No-ops when that owner has no shell up, so a caller never
-- has to know whether the visual exists.
function ShieldBubble.impact(ownerId: number, dir: Vector3?)
	local fn = impactByOwner[ownerId]
	if fn then
		fn(dir)
	end
end

-- Returns false when the authored asset is missing/malformed so the caller can fall
-- back to its procedural bubble.
function ShieldBubble.spawn(ownerId: number, kart: Model, body: BasePart, skinId: string?, duration: number): boolean
	local model, shell, hexes = resolve(skinId)
	if not model or not shell then
		return false
	end

	local prevEnd = activeByOwner[ownerId]
	if prevEnd then prevEnd() end

	-- endShell only fades the previous shell out (Debris destroys it a beat later), so on a spammed
	-- re-cast it is still parented under the kart when fitScale runs -- and each cast would then size
	-- itself off the last one's inflated bounding box, growing without bound. Clear any leftover shell
	-- outright first, the same guard preview()/showpiece() use.
	for _, d in kart:GetDescendants() do
		if d:IsA("Model") and d.Name == "Bubble" then
			d:Destroy()
		end
	end

	-- Centre on the kart's visual middle, not the body part's origin.
	local scale = ShieldBubble.fitScale(kart, innerRadius(model:GetPivot().Position, hexes))
	local localCentre = body.CFrame:Inverse() * (Karts.chassisBounds(kart)).Position
	local ordered = sweepOrder(hexes, model:GetPivot().Position, -body.CFrame.RightVector)

	local look = lookFor(skinId)
	applyLook(model, hexes, look)
	local restT = restTransparency(look)

	for _, p in hexes do
		p.Transparency = 1
	end
	model.Parent = body

	-- HOW THE SHELL FOLLOWS THE KART. Three tiers, cheapest first:
	--
	--   welded to the BODY  -- a still shell keeps the kart's full CFrame (see ringBase), which is
	--     exactly what a weld does, so it rides the bodywork for free and the render bind stops
	--     writing a pose at all. Same thing BalloonRig does for its sustained props.
	--   welded to its own ROOT -- an ANIMATED shell spins/bobs relative to the kart, so it needs a
	--     pose every frame; welding its pieces to the root makes that ONE CFrame write.
	--   neither -- a shell with Crystal / Orbiter sub-models drives those individually, so it stays
	--     all-anchored on Model:PivotTo and leans on the distance LOD instead.
	--
	-- Both welded tiers cost a frame of lag: welded parts re-solve on the PHYSICS step, which lands
	-- after this frame is drawn. That is ~4 studs at racing pace and constant, against a pivot that
	-- rewrote every part in the model every frame -- 150 of them on the old hexagon shell.
	nextRigId += 1
	local bindName = "ShieldBubbleGrow_" .. nextRigId
	local startT = os.clock()
	local grown = false

	local anim = readAnim(model)
	local isAnim = animated(anim)

	-- Crystals telescope out of the membrane once it has formed: each is its own sub-model pivoted at
	-- its base, so scaling it from ~0 grows it OUTWARD from the shell instead of from its middle.
	local emergers: { Model } = {}
	for _, d in model:GetDescendants() do
		if d:IsA("Model") and d.Name == "Crystal" then
			local c = d :: Model
			table.insert(emergers, c)
			c:ScaleTo(0.02)
		end
	end
	local orbiters = orbitersOf(model)
	local grownClock = 0

	-- Rigid = every piece holds still relative to the others, so the whole shell can be one assembly.
	-- False for a Crystal (telescopes) or an Orbiter (floats on its own): both are driven by their own
	-- per-frame ScaleTo/PivotTo, which a weld rooted on the shell would fight (see weldShell).
	local rigid = #emergers == 0 and #orbiters == 0
	-- NOT welded to the kart Body, though it looks like the obvious next step. A body weld removes
	-- exactly ONE CFrame write per frame on top of what the root weld already saves (150 -> 1), and
	-- charges two real costs for it: the shell re-solves on the physics step so it trails the kart by
	-- a frame, and its pose becomes the weld's C0 -- which has to be re-derived against the root's
	-- moving offset every time the grow or an impact swell rescales the shell. Get that wrong by the
	-- scaled offset and the dome parks under the kart, which is exactly what happened. One write a
	-- frame is not worth owning that.
	-- Offset from the shell's ROOT to the middle of its visible geometry, in the root's own space.
	-- MEASURED off the parts rather than read from PivotOffset: the root does not have to sit in the
	-- middle of the dome (this shell's mesh is 20 studs above its root), and every way of tracking
	-- that offset indirectly has to stay in step with ScaleTo. Measuring is immune to all of it.
	local function visibleCentreWorld(): Vector3
		local mn, mx = hexes[1].Position, hexes[1].Position
		for _, p in hexes do
			mn = mn:Min(p.Position - p.Size * 0.5)
			mx = mx:Max(p.Position + p.Size * 0.5)
		end
		return (mn + mx) * 0.5
	end
	-- Same offset expressed against the MODEL PIVOT, which is what PivotTo actually moves. Kept
	-- separate from the root-relative one because the two differ by PivotOffset, and relying on that
	-- being what we think it is, is precisely what put the dome under the kart.
	local function centreFromPivot(): Vector3
		return model:GetPivot():PointToObjectSpace(visibleCentreWorld())
	end
	local function centreLocal(): Vector3
		return shell.CFrame:PointToObjectSpace(visibleCentreWorld())
	end
	if rigid then
		weldShell(model, shell)
	end

	-- IMPACT. A hit sends a ring of light across the shell FROM the side it came from and kicks the
	-- whole thing out a fraction — together they read as the bubble taking the blow, rather than as the
	-- attack simply not working. `hitPulse` decays in the render bind, which already owns ScaleTo.
	local hitPulse = 0
	local lastImpact = 0
	local function doImpact(dir: Vector3?)
		local nowClock = os.clock()
		if nowClock - lastImpact < IMPACT_COOLDOWN then
			return -- an AoE refuses on every tile in one tick; one ripple says it
		end
		lastImpact = nowClock
		hitPulse = 1
		burstEmitters(model)

		-- Ordered by how far round the shell each tile is from the contact point, so the flash travels
		-- outward from where it was struck instead of lighting the whole dome at once.
		local from = if dir and dir.Magnitude > 1e-3 then -dir.Unit else -body.CFrame.RightVector
		local centre = model:GetPivot().Position
		local keyed: { { part: BasePart, key: number } } = {}
		for _, p in hexes do
			local d = p.Position - centre
			local key = if d.Magnitude < 1e-3 then 0 else math.acos(math.clamp(d.Unit:Dot(from), -1, 1))
			table.insert(keyed, { part = p, key = key })
		end
		table.sort(keyed, function(a, b)
			return a.key < b.key
		end)
		for i, e in keyed do
			task.delay(IMPACT_TIME * 0.6 * ((i - 1) / math.max(#keyed, 1)), function()
				if e.part.Parent then
					TweenService:Create(
						e.part,
						TweenInfo.new(IMPACT_TIME * 0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out, 0, true),
						{ Transparency = IMPACT_FLASH }
					):Play()
				end
			end)
		end
	end
	impactByOwner[ownerId] = doImpact

	-- Model:ScaleTo rewrites the Size AND CFrame of all ~150 MeshParts, so calling it on a value that
	-- has not moved is the single most expensive no-op in this file -- and once the membrane is out it
	-- does not move except during an impact swell. Every shielded kart on screen was paying it per
	-- frame, alongside its balloon rig and everything else bound at Camera+5.
	local lastScale = -1
	local scaleChanged: (() -> ())? = nil
	local function scaleShell(s: number)
		if math.abs(s - lastScale) > 1e-4 then
			lastScale = s
			model:ScaleTo(s)
			-- ScaleTo scales the root's PivotOffset too, and the welded write below is built from it.
			if scaleChanged then scaleChanged() end
		end
	end

	-- BEHIND THE CAMERA is free for either path: a shield on a kart you are not looking at costs
	-- nothing to leave where it is, because the pose written on the frame it comes back into view is
	-- absolute and lands it in exactly the right place. Generous margin so nothing pops at the edge.
	local PIVOT_VIS_DOT = -0.35
	-- The distance tiers below only apply to an UNWELDED shell (one with crystals or orbiters), where
	-- a move is still ~75 part writes. They cost a visible TRAIL -- a throttled shell lags its kart by
	-- up to speed x interval, ~8.5 studs per 30Hz step at racing pace, and the shell is fitted snug
	-- (FIT_PADDING 0.92) -- so the near tier stays tight. A welded shell is one write and skips all of
	-- this; it is already as cheap as a move can be.
	local PIVOT_LOD_NEAR = 100
	local PIVOT_LOD_MID = 300
	local PIVOT_LOD_FAR = 700
	local PIVOT_NEAR_INTERVAL = 1 / 60
	local PIVOT_MID_INTERVAL = 1 / 30
	local PIVOT_FAR_INTERVAL = 1 / 15
	local PIVOT_DISTANT_INTERVAL = 1 / 10
	local PIVOT_LOD_CHECK = 0.25
	local lastPivotCheckAt = 0
	local lastPivotAt = -math.huge
	local pivotInterval = 0
	local lastPivotWritten: CFrame? = nil

	-- Whether this frame may pay for a pivot at all. Gates floatOrbiters too: each orbiter is its
	-- own PivotTo, so a throttled frame has no business paying for those either.
	local function pivotDue(now: number, at: Vector3): boolean
		local cam = workspace.CurrentCamera
		if cam then
			local camCF = cam.CFrame
			local toShell = at - camCF.Position
			local d = toShell.Magnitude
			if d > 1e-3 and toShell.Unit:Dot(camCF.LookVector) < PIVOT_VIS_DOT then
				return false -- behind us
			end
			-- A rigid shell is a single write, so there is nothing left worth throttling -- run it
			-- every frame and let the visibility test above be the whole LOD.
			if rigid then
				lastPivotAt = now
				return true
			end
			-- Distance itself only re-tiers a few times a second; it cannot change fast enough to
			-- matter and the magnitude above is already paid.
			if now - lastPivotCheckAt >= PIVOT_LOD_CHECK then
				lastPivotCheckAt = now
				pivotInterval = if d <= PIVOT_LOD_NEAR
					then PIVOT_NEAR_INTERVAL
					elseif d <= PIVOT_LOD_MID then PIVOT_MID_INTERVAL
					elseif d <= PIVOT_LOD_FAR then PIVOT_FAR_INTERVAL
					else PIVOT_DISTANT_INTERVAL
			end
		else
			pivotInterval = 0
		end
		if pivotInterval > 0 and now - lastPivotAt < pivotInterval then
			return false
		end
		lastPivotAt = now
		return true
	end

	-- On a rigid shell the whole thing is one assembly, so a pose is ONE part write and the engine
	-- carries the rest. Placing the root at `pivot * -centreLocal` puts the visible middle on `pivot`,
	-- which is what every caller of this actually means. Cached; scaleShell re-measures it.
	local shellPivotInv = CFrame.new(-centreLocal())
	scaleChanged = function()
		shellPivotInv = CFrame.new(-centreLocal())
		-- The scale moved the tiles relative to the root, so the last written pose no longer
		-- describes where they are; force the next frame to write rather than dedupe against it.
		lastPivotWritten = nil
	end

	-- ...and even a due frame skips the write when nothing moved: a kart parked on the grid through
	-- the countdown, or sitting in the lobby, holds one pose for seconds at a time.
	local function pivotShell(pivot: CFrame)
		local lp = lastPivotWritten
		if lp
			and (pivot.Position - lp.Position).Magnitude < 1e-3
			and pivot.RightVector:Dot(lp.RightVector) > 0.999999
			and pivot.UpVector:Dot(lp.UpVector) > 0.999999
		then
			return
		end
		lastPivotWritten = pivot
		if rigid then
			shell.CFrame = pivot * shellPivotInv
		else
			model:PivotTo(pivot)
		end
	end

	local emergeSettled = false
	local function driveEmerge(el2: number)
		if emergeSettled then return end
		local n = math.max(#emergers, 1)
		for i, c in emergers do
			local delay = (i - 1) / n * EMERGE_STAGGER
			local raw = math.clamp((el2 - delay) / EMERGE_TIME, 0, 1)
			local e = TweenService:GetValue(raw, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
			local breathe = if raw >= 1 and anim.pAmp > 0 then 1 + math.sin(el2 * anim.pSpd + i) * anim.pAmp else 1
			c:ScaleTo(math.max(0.02, e * breathe))
		end
		-- Fully out and not breathing: nothing left to drive, so stop rescaling every crystal.
		emergeSettled = anim.pAmp <= 0 and el2 >= EMERGE_TIME + EMERGE_STAGGER
	end

	RunService:BindToRenderStep(bindName, Enum.RenderPriority.Camera.Value + 5, function(dt)
		if not model.Parent or not body.Parent then
			RunService:UnbindFromRenderStep(bindName)
			return
		end
		local el = os.clock() - startT
		local rot = if isAnim then animRot(anim, el) else CFrame.identity
		-- Decays toward 0 over IMPACT_TIME; while it is up the whole shell rides a fraction bigger.
		if hitPulse > 0 then
			hitPulse = math.max(0, hitPulse - dt / IMPACT_TIME)
		end
		local t = el / GROW_TIME
		if t >= 1 then
			if not grown then
				grown = true
				grownClock = os.clock()
			end
			-- Re-applied every frame rather than once at grow: the impact swell rides on top of it.
			scaleShell(scale * (1 + hitPulse * IMPACT_SWELL))
			driveEmerge(os.clock() - grownClock)
			local base = ringBase(body.CFrame * CFrame.new(localCentre), isAnim)
			local pivot = (base + Vector3.new(0, animBob(anim, el, scale), 0)) * rot
			if pivotDue(os.clock(), base.Position) then
				pivotShell(pivot)
				floatOrbiters(model, orbiters, anim, el, pivot)
			end
			return
		end
		-- Membrane grow: back-ease overshoot so it snaps out rather than inflating linearly. Crystals
		-- stay retracted (driveEmerge starts only once the membrane is up) so they read as bursting out.
		local e = TweenService:GetValue(t, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
		scaleShell(scale * (GROW_FROM + (1 - GROW_FROM) * e))
		local pivot = ringBase(body.CFrame * CFrame.new(localCentre), isAnim) * rot
		if pivotDue(os.clock(), pivot.Position) then
			pivotShell(pivot)
			floatOrbiters(model, orbiters, anim, el, pivot)
		end
		for _, c in emergers do
			c:ScaleTo(0.02)
		end
	end)

	lockParticles(model, true)
	setEffectsEnabled(model, true)
	burstEmitters(model)
	sweepTo(ordered, REVEAL_TIME, restT)

	local ended = false
	local function endShell()
		if ended then return end
		ended = true
		if activeByOwner[ownerId] == endShell then
			activeByOwner[ownerId] = nil
		end
		if impactByOwner[ownerId] == doImpact then
			impactByOwner[ownerId] = nil
		end
		RunService:UnbindFromRenderStep(bindName)
		if not model.Parent then return end
		-- Break beat: one last burst off the model's own emitters, then stop the continuous
		-- ones. Emit() particles live out their lifetime regardless. Unlocked first so the break
		-- scatters where it happened instead of being dragged along by a kart that is still moving.
		lockParticles(model, false)
		burstEmitters(model)
		setEffectsEnabled(model, false)
		sweepTo(ordered, FADE_TIME, 1, true)
		-- sweepTo only fades the reveal tiles; a shaped skin's shards hang off them and would pop out
		-- when Debris strikes. Fade every part so the whole shell dissolves together.
		if isAnim then
			for _, d in model:GetDescendants() do
				if d:IsA("BasePart") then
					TweenService:Create(d, TweenInfo.new(FADE_TIME), { Transparency = 1 }):Play()
				end
			end
		end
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

	local bbCF = Karts.chassisBounds(kart)
	local scale = ShieldBubble.fitScale(kart, innerRadius(model:GetPivot().Position, hexes))
	local ordered = sweepOrder(hexes, model:GetPivot().Position, -bbCF.RightVector)

	local look = lookFor(skinId)
	applyLook(model, hexes, look)

	local orbiters = orbitersOf(model)
	for _, p in hexes do
		p.Transparency = 1
	end
	model:ScaleTo(scale * GROW_FROM)
	model:PivotTo(bbCF)
	model.Parent = kart

	setEffectsEnabled(model, true)
	burstEmitters(model)
	sweepTo(ordered, REVEAL_TIME, restTransparency(look))

	local ended = false
	local fadeAt = math.max(GROW_TIME, duration - FADE_TIME)
	local startT = os.clock()

	local anim = readAnim(model)
	local isAnim = animated(anim)
	local emergers: { Model } = {}
	for _, d in model:GetDescendants() do
		if d:IsA("Model") and d.Name == "Crystal" then
			local c = d :: Model
			table.insert(emergers, c)
			c:ScaleTo(0.02)
		end
	end
	local function driveEmerge(el2: number)
		local n = math.max(#emergers, 1)
		for i, c in emergers do
			local delay = (i - 1) / n * EMERGE_STAGGER
			local raw = math.clamp((el2 - delay) / EMERGE_TIME, 0, 1)
			local e = TweenService:GetValue(raw, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
			local breathe = if raw >= 1 and anim.pAmp > 0 then 1 + math.sin(el2 * anim.pSpd + i) * anim.pAmp else 1
			c:ScaleTo(math.max(0.02, e * breathe))
		end
	end

	task.spawn(function()
		while model.Parent do
			local el = os.clock() - startT
			if el >= duration then
				break
			end
			if el < GROW_TIME then
				local e = TweenService:GetValue(el / GROW_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
				model:ScaleTo(scale * (GROW_FROM + (1 - GROW_FROM) * e))
				for _, c in emergers do
					c:ScaleTo(0.02)
				end
			elseif el >= fadeAt then
				-- Implode as the tiles peel off, so it reads as collapsing rather than blinking out.
				local f = (el - fadeAt) / math.max(duration - fadeAt, 1e-3)
				model:ScaleTo(scale * (1 - 0.25 * f))
				for _, c in emergers do
					c:ScaleTo(math.max(0.02, 1 - f))
				end
				if not ended then
					ended = true
					burstEmitters(model)
					setEffectsEnabled(model, false)
					sweepTo(ordered, FADE_TIME, 1, true)
				end
			else
				driveEmerge(el - GROW_TIME)
			end
			if isAnim then
				local pivot = (ringBase(bbCF, true) + Vector3.new(0, animBob(anim, el, scale), 0)) * animRot(anim, el)
				model:PivotTo(pivot)
				floatOrbiters(model, orbiters, anim, el, pivot)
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
	local bbCF = Karts.chassisBounds(kart)
	local orbiters = orbitersOf(model)
	model:ScaleTo(ShieldBubble.fitScale(kart, innerRadius(model:GetPivot().Position, hexes)))
	model:PivotTo(bbCF)
	applyLook(model, hexes, lookFor(skinId))
	for _, p in hexes do
		p.Transparency = SHOWPIECE_TRANSPARENCY
	end
	model.Parent = kart

	-- Inert by default (see above), but an animated skin turntables + breathes even at rest -- a shaped
	-- shell reads as jewellery you want to see turning while you browse. Crystals sit fully out (no
	-- emerge beat here -- this one is a static display). Ends itself when the caller clears the model.
	local anim = readAnim(model)
	if animated(anim) then
		local scale = ShieldBubble.fitScale(kart, innerRadius(model:GetPivot().Position, hexes))
		local emergers: { Model } = {}
		for _, d in model:GetDescendants() do
			if d:IsA("Model") and d.Name == "Crystal" then
				table.insert(emergers, d :: Model)
			end
		end
		local startT = os.clock()
		local conn: RBXScriptConnection
		conn = RunService.RenderStepped:Connect(function()
			if not model.Parent then
				conn:Disconnect()
				return
			end
			local el = os.clock() - startT
			if anim.pAmp > 0 then
				for i, c in emergers do
					c:ScaleTo(1 + math.sin(el * anim.pSpd + i) * anim.pAmp)
				end
			end
			local pivot = (ringBase(bbCF, true) + Vector3.new(0, animBob(anim, el, scale), 0)) * animRot(anim, el)
			model:PivotTo(pivot)
			floatOrbiters(model, orbiters, anim, el, pivot)
		end)
	end

	return model
end

return ShieldBubble
