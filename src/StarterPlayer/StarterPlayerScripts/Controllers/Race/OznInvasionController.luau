--!strict
--@title: OznInvasionController
--[[@description:
	The look of an OZN raid. OznInvasionService owns WHERE a bomb lands and WHEN -- two numbers per
	bomb -- and everything here is built from them on this machine: the saucers hunting the field, the
	tractor beam they hold on the spot they are about to hit, the ring closing on it, the crate and the
	boom.

	THE FLEET IS THE SERVER'S. Where a ship is decides who it locks and who it bombs, so its position
	arrives over the wire a few times a second and this smooths between -- it is not a flourish this
	machine invents. The ship a bomb came from is on the bomb's own row, so the beam comes out of the
	ship that actually dropped it.

	Three colours and nothing else: BLUE a ship on patrol, PURPLE it has locked someone, RED it has
	locked YOU -- outrun it. A bomb's ring is the same language: purple while it falls, red the moment
	it commits, with a second inner ring when the bomb is yours.

	Everything is posed off the synced clock, so a client that joined mid-fall draws the tail of it in
	the right place. Nothing here can change what the blast does -- the server does that at its own
	instant against its own positions.
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Config = Import("Config/OznConfig")
local Network = Import("Scripts/Network")
local MatchScene = Import("Scripts/MatchScene")
local MatchLayer = Import("Scripts/MatchLayer")
local CameraShake = Import("CameraShake")
local PerfMode = Import("PerfMode")
local SoundKit = Import("Scripts/SoundKit")
local NavArrow = Import("NavArrowController")

local Util = ReplicatedStorage.Scripts.Abilities.Util
local Assets = require(Util.Assets)
local VFX = require(Util.VFX)

local OznInvasionController = {}

local BOMB_ABILITY = "TNTDrop" -- the crate, the explosion and the boom are all its authored assets
local BOMB_MODEL = "Models/DefaultTNT"
local FALLBACK_BOOM_ID = "rbxassetid://138081500"
local BOOM_COLOR = Color3.fromRGB(255, 140, 30)
local BOOM_CORE = Color3.fromRGB(255, 90, 30)
local PEAK_STUDS = 34

local RING_START = 3.4 -- the ring opens this many times the blast radius and closes onto it
local RING_HEIGHT = 0.4
local RING_LIFT = 0.6 -- studs off the road, so it draws over the tarmac instead of z-fighting it
local INNER_LIFT = 0.9 -- your own bomb's second ring, drawn just over the first
local SHAKE_RANGE = 220
local SHAKE_MAX = 2.4
local MINE_SHAKE = 0.5 -- the tick when a bomb aimed at YOU commits
local SPIN = math.rad(120)
local HOVER_SOUND = "Sounds/Hovering"
local HOVER_ROLL_MIN = 70
local HOVER_ROLL_MAX = 420

local player = Players.LocalPlayer

-- A model's parts + their pose relative to its pivot, captured once. Everything that moves per frame
-- moves through here and out via one BulkMoveTo: PivotTo per model per frame is the write path
-- docs/performance.md exists to keep out of a race.
type Rig = { model: Model, parts: { BasePart }, offsets: { CFrame } }

type Saucer = {
	id: number,
	rig: Rig,
	pos: Vector3, -- what is drawn: eased toward `want`
	want: Vector3, -- ...which is the last position the server sent
	locked: number, -- the userId it has, or 0
	sound: Sound?,
	hum: number, -- the hover bed's authored level, so the range gate can put it back
	spot: BasePart?, -- the pool of light it holds on the road under it
	column: BasePart?,
	ground: Vector3?, -- last probe; nil until one lands
	probeAt: number,
}

type Bomb = {
	id: number,
	pos: Vector3,
	at: number,
	mine: boolean,
	ring: BasePart,
	inner: BasePart?,
	beam: BasePart,
	light: PointLight?,
	crate: Rig?,
	saucer: Saucer?,
	committed: boolean,
	boomed: boolean,
}

local live = false
local bombs: { [number]: Bomb } = {}
local bombCount = 0
local saucers: { Saucer } = {}
local conn: RBXScriptConnection? = nil
local lockedOnMe = false -- ...so the cue fires on the CHANGE, not once a frame while it has you
local hunting = false -- ships arrive long before they are dangerous; the warning belongs to the turn

-- An abduction in progress: which ship, whose kart, and the window it runs for. The beam is drawn from
-- the ship to the KART rather than to a fixed point, because the whole thing is that it follows you.
type Grab = { ship: number, uid: number, at: number, ends: number, beam: BasePart }
local grabs: { Grab } = {}
local moveParts: { BasePart } = {}
local moveCFs: { CFrame } = {}

local function vfxParent(): Instance
	return MatchScene.localVfxParent()
end

-- Everything this controller builds is CanQuery=false, so the ground probe only has to dodge the
-- karts -- without that a ship parked over the pack paints its spot on somebody's roof.
local probeParams = RaycastParams.new()
probeParams.FilterType = Enum.RaycastFilterType.Exclude

local function refreshProbeFilter()
	local kf = MatchScene.kartsFolder(MatchLayer.viewLayer(player))
	probeParams.FilterDescendantsInstances = if kf then { kf } else {}
end

local function rigOf(model: Model): Rig
	local pivot = model:GetPivot()
	local parts: { BasePart } = {}
	local offsets: { CFrame } = {}
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored, d.CanCollide, d.CanQuery, d.CanTouch = true, false, false, false
			table.insert(parts, d)
			table.insert(offsets, pivot:ToObjectSpace(d.CFrame))
		end
	end
	return { model = model, parts = parts, offsets = offsets }
end

local function queueRig(rig: Rig, cf: CFrame)
	for i, part in rig.parts do
		table.insert(moveParts, part)
		table.insert(moveCFs, cf * rig.offsets[i])
	end
end

local function hideRig(rig: Rig, hidden: boolean)
	for _, part in rig.parts do
		part.LocalTransparencyModifier = if hidden then 1 else 0
	end
end

-- A saucer, authored if the UFO ability's hull is there and a plain disc if it is not: the raid must
-- still read as a raid on a place whose assets never loaded.
local function buildSaucerModel(): Model
	local authored = Assets.get("UFO", "Models/UFO")
	if authored and authored:IsA("Model") and (authored :: Model).PrimaryPart then
		local saucer = authored :: Model
		saucer:ScaleTo(Config.SaucerScale)
		saucer.Parent = vfxParent()
		return saucer
	end
	if authored then
		authored:Destroy()
	end
	local model = Instance.new("Model")
	local hull = Instance.new("Part")
	hull.Shape = Enum.PartType.Cylinder
	hull.Size = Vector3.new(6, 46, 46)
	hull.CFrame = CFrame.Angles(0, 0, math.rad(90))
	hull.Color = Color3.fromRGB(58, 52, 86)
	hull.Material = Enum.Material.Metal
	hull.Parent = model
	local dome = Instance.new("Part")
	dome.Shape = Enum.PartType.Ball
	dome.Size = Vector3.new(20, 20, 20)
	dome.Color = Config.BeamColor
	dome.Material = Enum.Material.Neon
	dome.Transparency = 0.35
	dome.CFrame = CFrame.new(0, 4, 0)
	dome.Parent = model
	model.PrimaryPart = hull
	model.Parent = vfxParent()
	return model
end

local function buildSaucer(id: number, at: Vector3): Saucer
	local rig = rigOf(buildSaucerModel())
	local saucer: Saucer = {
		id = id, rig = rig, pos = at, want = at, locked = 0, sound = nil, hum = 0,
		spot = nil, column = nil, ground = nil, probeAt = 0,
	}
	-- The hover bed is half the answer to "I never noticed one was on me": it arrives before the ship
	-- is in shot, and it is spatial, so it says WHERE.
	local hum = Assets.get("UFO", HOVER_SOUND)
	if hum and hum:IsA("Sound") and rig.parts[1] then
		hum.Looped = true
		hum.RollOffMode = Enum.RollOffMode.Linear
		hum.RollOffMinDistance = HOVER_ROLL_MIN
		hum.RollOffMaxDistance = HOVER_ROLL_MAX
		hum.Parent = rig.parts[1]
		hum:Play()
		saucer.sound = hum
		saucer.hum = hum.Volume
	elseif hum then
		hum:Destroy()
	end
	-- The pool of light on the road under it, and the soft column feeding it. This is the answer to
	-- "I can see the ships but not where they are": at racing speed nobody looks up, and a blue spot
	-- sliding onto your line is a ship arriving.
	local spot = Instance.new("Part")
	spot.Shape = Enum.PartType.Cylinder
	spot.Color = Config.SpotColor
	spot.Material = Enum.Material.Neon
	spot.Transparency = Config.SpotTransparency
	spot.Anchored, spot.CanCollide, spot.CanQuery, spot.CanTouch = true, false, false, false
	spot.Size = Vector3.new(0.3, Config.SpotWidth, Config.SpotWidth)
	spot.Parent = vfxParent()
	saucer.spot = spot

	local column = Instance.new("Part")
	column.Shape = Enum.PartType.Cylinder
	column.Color = Config.SpotColor
	column.Material = Enum.Material.Neon
	column.Transparency = Config.SpotBeamTransparency
	column.Anchored, column.CanCollide, column.CanQuery, column.CanTouch = true, false, false, false
	column.Size = Vector3.new(1, Config.SpotBeamWidth, Config.SpotBeamWidth)
	column.Parent = vfxParent()
	saucer.column = column

	return saucer
end

local function showSpot(saucer: Saucer, shown: boolean)
	if saucer.spot then
		saucer.spot.LocalTransparencyModifier = if shown then 0 else 1
	end
	if saucer.column then
		saucer.column.LocalTransparencyModifier = if shown then 0 else 1
	end
end

local function destroySaucer(saucer: Saucer)
	if saucer.sound then
		saucer.sound:Destroy()
	end
	if saucer.spot then
		saucer.spot:Destroy()
	end
	if saucer.column then
		saucer.column:Destroy()
	end
	saucer.rig.model:Destroy()
end

local saucerById: { [number]: Saucer } = {}

-- The fleet as the server last described it. A ship it did not mention is gone; one it mentions for
-- the first time is built where it already is, not flown in from nowhere.
local function applyShips(rows: { any })
	local seen: { [number]: boolean } = {}
	for _, row in rows do
		local id = row.i
		if typeof(id) ~= "number" or typeof(row.p) ~= "Vector3" then
			continue
		end
		seen[id] = true
		local saucer: Saucer
		local known = saucerById[id]
		if known then
			saucer = known
		else
			saucer = buildSaucer(id, row.p)
			saucerById[id] = saucer
			table.insert(saucers, saucer)
		end
		saucer.want = row.p
		saucer.locked = if typeof(row.u) == "number" then row.u else 0
	end
	for i = #saucers, 1, -1 do
		local saucer = saucers[i]
		if not seen[saucer.id] then
			destroySaucer(saucer)
			saucerById[saucer.id] = nil
			table.remove(saucers, i)
		end
	end
end

local function ringPart(pos: Vector3, lift: number, colour: Color3): BasePart
	local ring = Instance.new("Part")
	ring.Shape = Enum.PartType.Cylinder
	ring.Color = colour
	ring.Material = Enum.Material.Neon
	ring.Transparency = 0.35
	ring.Anchored, ring.CanCollide, ring.CanQuery, ring.CanTouch = true, false, false, false
	ring.Size = Vector3.new(RING_HEIGHT, 1, 1)
	ring.CFrame = CFrame.new(pos + Vector3.yAxis * lift) * CFrame.Angles(0, 0, math.rad(90))
	ring.Parent = vfxParent()
	return ring
end

local function beamPart(): BasePart
	local beam = Instance.new("Part")
	beam.Shape = Enum.PartType.Cylinder
	beam.Color = Config.BeamColor
	beam.Material = Enum.Material.Neon
	beam.Transparency = Config.BeamTransparency
	beam.Anchored, beam.CanCollide, beam.CanQuery, beam.CanTouch = true, false, false, false
	beam.Size = Vector3.new(1, Config.BeamWidth, Config.BeamWidth)
	beam.Parent = vfxParent()
	return beam
end

-- Fire and smoke off the back of a falling crate, and the fuse you can hear coming. A bomb with no
-- trail is a box that happens to be moving; the trail is what makes the sky read as hostile.
local function dressCrate(part: BasePart)
	local att = Instance.new("Attachment")
	att.Parent = part
	local fire = Instance.new("ParticleEmitter")
	fire.Texture = "rbxasset://textures/particles/fire_main.dds"
	fire.Color = ColorSequence.new(Color3.fromRGB(255, 180, 60), Color3.fromRGB(255, 70, 30))
	fire.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.15),
		NumberSequenceKeypoint.new(1, 1),
	})
	fire.Lifetime = NumberRange.new(0.25, 0.5)
	fire.Rate = 55
	fire.Size = NumberSequence.new(3.2, 0.4)
	fire.Speed = NumberRange.new(2, 6)
	fire.SpreadAngle = Vector2.new(25, 25)
	fire.Acceleration = Vector3.new(0, 40, 0) -- upward: the crate is falling, so the trail streams behind
	fire.LightEmission = 0.75
	fire.Parent = att
	local smoke = Instance.new("ParticleEmitter")
	smoke.Texture = "rbxasset://textures/particles/smoke_main.dds"
	smoke.Color = ColorSequence.new(Color3.fromRGB(90, 80, 75), Color3.fromRGB(45, 40, 38))
	smoke.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.45),
		NumberSequenceKeypoint.new(1, 1),
	})
	smoke.Lifetime = NumberRange.new(0.5, 1.0)
	smoke.Rate = 22
	smoke.Size = NumberSequence.new(2, 7)
	smoke.Speed = NumberRange.new(1, 3)
	smoke.Acceleration = Vector3.new(0, 26, 0)
	smoke.Parent = att
end

local function buildCrate(pos: Vector3): Rig?
	local cam = workspace.CurrentCamera
	if cam and (pos - cam.CFrame.Position).Magnitude > Config.CrateRange then
		return nil -- a crate is a detail; at this range the ring and the beam are the whole read
	end
	local model = Assets.get(BOMB_ABILITY, BOMB_MODEL)
	if not (model and model:IsA("Model")) then
		if model then
			model:Destroy()
		end
		return nil
	end
	local crate = model :: Model
	crate:ScaleTo(Config.CrateScale)
	crate.Parent = vfxParent()
	local rig = rigOf(crate)
	if rig.parts[1] and not PerfMode.on() then
		dressCrate(rig.parts[1])
		local fuse = SoundKit.get("TNT Fuse")
		if fuse then
			fuse.RollOffMode = Enum.RollOffMode.Linear
			fuse.RollOffMinDistance = 40
			fuse.RollOffMaxDistance = 320
			fuse.Parent = rig.parts[1]
			fuse:Play()
		end
	end
	return rig
end

local function boom(pos: Vector3)
	local cf = CFrame.new(pos)
	local anchor = Instance.new("Part")
	anchor.Transparency = 1
	anchor.Size = Vector3.one
	anchor.Anchored, anchor.CanCollide, anchor.CanQuery, anchor.CanTouch = true, false, false, false
	anchor.CFrame = cf
	anchor.Parent = vfxParent()
	Debris:AddItem(anchor, 3)

	if not Assets.burstVFX(BOMB_ABILITY, "Explosion", cf) then
		VFX.burstSphere(pos, BOOM_COLOR, 1, PEAK_STUDS, 0.4)
	end
	-- The shockwave rides on TOP of the authored burst rather than standing in for it: a ring leaving
	-- the crater is what sells the size of one from a kart going past it.
	VFX.burstRing(pos, BOOM_CORE, 2, PEAK_STUDS * 1.6, 0.5)
	Assets.playSoundWithFallback(BOMB_ABILITY, "Boom", anchor, 0.6, FALLBACK_BOOM_ID, 0.6)

	if not PerfMode.on() then
		local flash = Instance.new("PointLight")
		flash.Color = BOOM_COLOR
		flash.Brightness = Config.FlashBrightness
		flash.Range = Config.FlashRange
		flash.Parent = anchor
		TweenService:Create(flash, TweenInfo.new(Config.FlashSeconds), { Brightness = 0 }):Play()

		-- The road remembers. A crater that vanishes with its own particles leaves a lap that looks
		-- exactly like the one before it.
		local scorch = Instance.new("Part")
		scorch.Shape = Enum.PartType.Cylinder
		scorch.Color = Config.ScorchColor
		scorch.Material = Enum.Material.Slate
		scorch.Anchored, scorch.CanCollide, scorch.CanQuery, scorch.CanTouch = true, false, false, false
		local width = Config.BlastRadius * 1.7
		scorch.Size = Vector3.new(0.3, width, width)
		scorch.Transparency = 0.25
		scorch.CFrame = CFrame.new(pos + Vector3.yAxis * 0.35) * CFrame.Angles(0, 0, math.rad(90))
		scorch.Parent = vfxParent()
		TweenService:Create(scorch, TweenInfo.new(Config.ScorchSeconds), { Transparency = 1 }):Play()
		Debris:AddItem(scorch, Config.ScorchSeconds + 0.5)
	end

	local cam = workspace.CurrentCamera
	if cam then
		local away = (pos - cam.CFrame.Position).Magnitude
		if away < SHAKE_RANGE then
			CameraShake.impulse(SHAKE_MAX * (1 - away / SHAKE_RANGE))
		end
	end
end

local function release(bomb: Bomb)
	bombs[bomb.id] = nil
	bombCount -= 1
	bomb.ring:Destroy()
	if bomb.inner then
		bomb.inner:Destroy()
	end
	bomb.beam:Destroy()
	if bomb.crate then
		bomb.crate.model:Destroy()
	end
end

-- The ship that dropped it is named on the row, so the beam comes out of the one that actually did --
-- guessing the nearest drew a light from a ship that was flying the other way.
local function shipOf(row: any): Saucer?
	local id = row.s
	return if typeof(id) == "number" then saucerById[id] else nil
end

local function addBomb(row: any)
	if typeof(row) ~= "table" or typeof(row.p) ~= "Vector3" or typeof(row.t) ~= "number" then
		return
	end
	local id = row.i
	if typeof(id) ~= "number" or bombs[id] then
		return
	end
	local mine = row.u == player.UserId
	local saucer = shipOf(row)
	local bomb: Bomb = {
		id = id,
		pos = row.p,
		at = row.t,
		mine = mine,
		ring = ringPart(row.p, RING_LIFT, Config.MarkColor),
		inner = if mine then ringPart(row.p, INNER_LIFT, Config.MarkColor) else nil,
		beam = beamPart(),
		light = nil,
		crate = buildCrate(row.p),
		saucer = saucer,
		committed = false,
		boomed = false,
	}
	bombs[id] = bomb
	bombCount += 1
end

local function stepSaucers(now: number, dt: number, eye: Vector3)
	local spin = CFrame.Angles(0, now * SPIN, 0)
	local alpha = 1 - math.exp(-dt / math.max(Config.ShipLerpTau, 1e-3))
	local taken = false
	for _, saucer in saucers do
		saucer.pos = saucer.pos:Lerp(saucer.want, alpha)
		local near = (saucer.pos - eye).Magnitude <= Config.SaucerRange
		hideRig(saucer.rig, not near)
		if saucer.sound then
			saucer.sound.Volume = if near then saucer.hum else 0
		end
		if near then
			queueRig(saucer.rig, CFrame.new(saucer.pos) * spin)
		end

		-- BLUE nobody, PURPLE somebody, RED you. The one thing a driver has to read off a ship is
		-- whether it is coming for THEM, and it has to be readable in a mirror at 200 studs a second.
		local mine = saucer.locked == player.UserId
		local colour = if saucer.locked == 0
			then Config.SpotColor
			elseif mine then Config.YouColor
			else Config.LockColor
		if mine then
			taken = true
		end
		local wantSpot = near and (saucer.pos - eye).Magnitude <= Config.SpotRange
		if wantSpot and now >= saucer.probeAt then
			saucer.probeAt = now + 1 / Config.SpotProbeHz
			local hit = workspace:Raycast(saucer.pos, Vector3.yAxis * -1200, probeParams)
			saucer.ground = if hit then hit.Position else nil
		end
		local ground = saucer.ground
		showSpot(saucer, wantSpot and ground ~= nil)
		if wantSpot and ground then
			-- The spot tracks the ship in X/Z every frame and only re-probes for its HEIGHT: a pool of
			-- light that steps a few times a second reads as broken, and the floor under a saucer does
			-- not move between probes.
			local at = Vector3.new(saucer.pos.X, ground.Y + 0.5, saucer.pos.Z)
			local spot = saucer.spot :: BasePart
			spot.Color = colour
			spot.CFrame = CFrame.new(at) * CFrame.Angles(0, 0, math.rad(90))
			local column = saucer.column :: BasePart
			column.Color = colour
			local len = saucer.pos.Y - at.Y
			if len > 1 then
				column.Size = Vector3.new(len, Config.SpotBeamWidth, Config.SpotBeamWidth)
				column.CFrame = CFrame.new(at:Lerp(saucer.pos, 0.5)) * CFrame.Angles(0, 0, math.rad(90))
			end
		end
	end

	-- Told on the CHANGE, both ways: a raid that shouts every frame it has you is noise, and one that
	-- never says it let go leaves you driving away from a ship that stopped caring.
	if taken ~= lockedOnMe then
		lockedOnMe = taken
		NavArrow.notify(if taken then "oznLocked" else "oznClear",
			if taken then Config.LockedLine else Config.ClearLine,
			if taken then Config.LockedBlurb else Config.ClearBlurb, Config.LockSeconds)
	end
end

local function addGrab(row: any)
	if typeof(row) ~= "table" or typeof(row.u) ~= "number" or typeof(row.e) ~= "number" then
		return
	end
	local beam = beamPart()
	beam.Color = Config.GrabColor
	table.insert(grabs, {
		ship = if typeof(row.s) == "number" then row.s else 0,
		uid = row.u,
		at = if typeof(row.t) == "number" then row.t else workspace:GetServerTimeNow(),
		ends = row.e,
		beam = beam,
	})
	if row.u == player.UserId then
		NavArrow.notify("oznGrab", Config.GrabLine, Config.GrabBlurb, Config.LockSeconds)
	end
end

local function stepGrabs(now: number)
	for i = #grabs, 1, -1 do
		local grab = grabs[i]
		local kart = MatchScene.findByOwner(grab.uid)
		local saucer = saucerById[grab.ship]
		if now >= grab.ends or not kart then
			grab.beam:Destroy()
			table.remove(grabs, i)
			continue
		end
		local to = kart:GetPivot().Position
		local from = if saucer then saucer.pos else to + Vector3.yAxis * Config.SaucerHeight
		local span = from - to
		local len = span.Magnitude
		if len <= 1 then
			continue
		end
		-- It widens as it takes hold, so the beat before the lift reads as the beam winding up rather
		-- than as a light that happened to be there.
		local a = math.clamp((now - grab.at) / math.max(Config.GrabWindUp, 1e-3), 0, 1)
		local w = Config.GrabBeamWidth * (0.35 + 0.65 * a)
		grab.beam.Size = Vector3.new(len, w, w)
		grab.beam.CFrame = CFrame.lookAt(to + span * 0.5, to) * CFrame.Angles(0, math.rad(90), 0)
		grab.beam.Transparency = 0.45 - 0.2 * a
	end
end

local function stepBombs(now: number)
	for _, bomb in bombs do
		local left = bomb.at - now
		if left <= 0 then
			if not bomb.boomed then
				bomb.boomed = true
				boom(bomb.pos)
			end
			release(bomb)
			continue
		end
		local a = math.clamp(1 - left / Config.FallSeconds, 0, 1) -- 0 at the drop, 1 at the impact
		if a >= Config.CommitAt and not bomb.committed then
			bomb.committed = true
			bomb.ring.Color = Config.CommitColor
			if bomb.inner then
				bomb.inner.Color = Config.CommitColor
				CameraShake.impulse(MINE_SHAKE) -- your own drop, at the moment it is too late to be subtle
			end
		end
		-- Closing until it commits, then held: a ring that keeps shrinking under the kart reads as a
		-- target still being aimed, and the last third is meant to be a decision already made.
		local close = math.min(a / Config.CommitAt, 1)
		local width = Config.BlastRadius * 2 * (RING_START - (RING_START - 1) * close)
		bomb.ring.Size = Vector3.new(RING_HEIGHT, width, width)
		bomb.ring.Transparency = 0.55 - 0.35 * a
		if bomb.inner then
			local inner = width * 0.55
			bomb.inner.Size = Vector3.new(RING_HEIGHT, inner, inner)
			bomb.inner.Transparency = 0.4 - 0.3 * a
		end

		local from = if bomb.saucer then (bomb.saucer :: Saucer).pos else bomb.pos + Vector3.yAxis * Config.SaucerHeight
		local span = from - bomb.pos
		local len = span.Magnitude
		if len > 1 then
			local w = Config.BeamWidth * (1 + (Config.BeamWidthGrow - 1) * a) * (if bomb.mine then 1.35 else 1)
			bomb.beam.Size = Vector3.new(len, w, w)
			bomb.beam.CFrame = CFrame.lookAt(bomb.pos + span * 0.5, bomb.pos) * CFrame.Angles(0, math.rad(90), 0)
			bomb.beam.Color = if bomb.committed then Config.CommitColor else Config.BeamColor
			bomb.beam.Transparency = Config.BeamTransparency - 0.25 * a
		end

		local crate = bomb.crate
		if crate then
			-- Accelerating, so it reads as falling rather than descending: the arrival is the fixed
			-- point and the early part of the trip is the slow half.
			local fall = a * a
			queueRig(crate, CFrame.new(from:Lerp(bomb.pos, fall)) * CFrame.Angles(now * 3, now * 2, 0))
		end
	end
end

-- Roblox draws few PointLights at once, so the nearest bombs get them and the rest do without.
local function stepLights(eye: Vector3)
	local ranked: { Bomb } = {}
	for _, bomb in bombs do
		table.insert(ranked, bomb)
	end
	table.sort(ranked, function(a, b)
		return (a.pos - eye).Magnitude < (b.pos - eye).Magnitude
	end)
	local budget = if PerfMode.on() then 0 else Config.MaxLights
	for i, bomb in ranked do
		local want = i <= budget
		if want and not bomb.light then
			local light = Instance.new("PointLight")
			light.Color = Config.BeamColor
			light.Range = Config.LightRange
			light.Brightness = 3
			light.Parent = bomb.ring
			bomb.light = light
		elseif not want and bomb.light then
			bomb.light:Destroy()
			bomb.light = nil
		end
		if bomb.light then
			bomb.light.Color = if bomb.committed then Config.CommitColor else Config.BeamColor
		end
	end
end

local function park()
	if conn and not live and bombCount == 0 then
		conn:Disconnect()
		conn = nil
	end
end

local function step(dt: number)
	local now = workspace:GetServerTimeNow()
	local cam = workspace.CurrentCamera
	local eye = if cam then cam.CFrame.Position else Vector3.zero

	table.clear(moveParts)
	table.clear(moveCFs)
	stepSaucers(now, dt, eye)
	stepBombs(now)
	stepGrabs(now)
	stepLights(eye)
	if #moveParts > 0 then
		workspace:BulkMoveTo(moveParts, moveCFs, Enum.BulkMoveMode.FireCFrameChanged)
	end
	park()
end

local function wake()
	if not conn then
		conn = RunService.RenderStepped:Connect(step)
	end
end

local function stop()
	live = false
	lockedOnMe = false
	hunting = false
	for _, bomb in bombs do
		bomb.boomed = true -- torn down, not landed: no bang for a raid that was called off
		release(bomb)
	end
	bombCount = 0
	for _, grab in grabs do
		grab.beam:Destroy()
	end
	table.clear(grabs)
	for _, saucer in saucers do
		destroySaucer(saucer)
	end
	table.clear(saucers)
	table.clear(saucerById)
	park()
end

local function start()
	if live then
		return
	end
	live = true
	lockedOnMe = false
	hunting = false
	refreshProbeFilter()
	wake() -- the fleet arrives on the wire; there is nothing to build up front
end

-- The raid is announced when it TURNS, not when the ships appear: they patrol overhead through the
-- lulls, and a warning that fires while nothing is hunting teaches people to ignore the next one.
local function setHunting(on: boolean)
	if hunting == on then
		return
	end
	hunting = on
	if on then
		NavArrow.notify("ozn", Config.Title, Config.Blurb, Config.BannerSeconds)
	end
end

function OznInvasionController:Init() end

function OznInvasionController:Start()
	Network.onClient(Config.Remote, function(payload: any)
		if typeof(payload) ~= "table" then
			return
		end
		if payload.live == false then
			stop()
			return
		end
		if payload.live == true then
			stop() -- a snapshot replaces whatever we were drawing; the raid may be another match's
			start()
			setHunting(payload.hunt == true)
			applyShips(payload.ships or {})
			for _, row in payload.bombs or {} do
				addBomb(row)
			end
			return
		end
		if not live then
			return
		end
		if typeof(payload.hunt) == "boolean" then
			setHunting(payload.hunt)
		end
		if payload.ships then
			applyShips(payload.ships)
		end
		if payload.bomb then
			addBomb(payload.bomb)
			wake()
		end
		if payload.grab then
			addGrab(payload.grab)
			wake()
		end
	end)
	Network:FireServer(Config.Remote) -- hello: whatever the match we are watching is already under
end

return OznInvasionController
