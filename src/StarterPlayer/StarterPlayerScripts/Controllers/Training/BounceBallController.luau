--@title: BounceBallController
--[[@description:
	Client kick for the training knock-props: the bouncy BallsToBounce (BounceBallService) and
	the Box/Barrel/Cone/Wheel props (InteractiblePropService). The kart sim runs locally and the server
	hands a nearby prop's network ownership to this player (stamping `KnockOwner` + a kind tag).
	Each frame, for props this player owns that the local kart is touching, we set the prop's
	velocity outward — applied on the owning client, so it's instant and replicates up, and the
	kind's impact sound plays on the same frame.

	Scoped to the player's match layer (training set, or one arena's props), and asleep entirely
	outside a karting zone — the same props exist in every live arena on the server.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Scripts")
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))
local SoundKit = require(Shared:WaitForChild("SoundKit"))
local Karts = require(Shared:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Karts"))

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local PlayerState = Import("PlayerState")
local DriftRepel = Import("DriftRepel")
local Conns = Import("Conns")

local BounceBallController = {}

local player = Players.LocalPlayer

local OWNER_ATTR = "KnockOwner"
local KART_OWNER_ATTR = "OwnerUserId"

type Profile = {
	tag: string,
	contactMargin: number, -- studs of slop on top of (prop radius + kart reach)
	transfer: number, -- prop leaves at this multiple of kart speed
	base: number, -- min outward speed so even a slow nudge moves it
	maxSpeed: number,
	up: number, -- fraction of the kick added upward (hop)
	maxUp: number,
	hitBoost: number, -- min boost before we add tumble spin AND play the impact
	maxSpin: number, -- rad/s cap on the tumble
	sound: string, -- SoundLibrary name (SoundManifest.LIBRARY, folder "Props")
	soundId: string, -- same asset, for a place whose library hasn't been materialized
	volume: number, -- scales the authored library level; every Props clip is authored hot (1.2)
	bounce: number, -- studs/sec of velocity change (wall, floor, another prop) that counts as a hit
	spinSound: string?, -- looped cue held while the prop is still spinning (tyres)
	spinSoundId: string?,
	-- Second layer played on OUR OWN kick only: what the KART hit, over the top of what the prop did.
	-- A prop that costs the driver speed has to sound like a collision, not like litter.
	crashSound: string?,
	crashSoundId: string?,
	crashVolume: number?,
}

local PROFILES: { Profile } = {
	{ tag = "KnockBall", contactMargin = 4, transfer = 1.25, base = 38, maxSpeed = 200, up = 0.12, maxUp = 55, hitBoost = 25, maxSpin = 30,
	  sound = "Ball Hit", soundId = "rbxassetid://97013191587260", volume = 0.65, bounce = 22 },
	{ tag = "KnockBox", contactMargin = 3, transfer = 1.1, base = 30, maxSpeed = 170, up = 0.05, maxUp = 28, hitBoost = 15, maxSpin = 14,
	  sound = "Crate Hit", soundId = "rbxassetid://81629588521032", volume = 0.2, bounce = 32 },
	{ tag = "KnockBarrel", contactMargin = 3, transfer = 1.2, base = 32, maxSpeed = 185, up = 0.05, maxUp = 26, hitBoost = 16, maxSpin = 26,
	  sound = "Barrel Hit", soundId = "rbxassetid://127217916118875", volume = 0.2, bounce = 30 },
	{ tag = "KnockCone", contactMargin = 3, transfer = 1.1, base = 28, maxSpeed = 150, up = 0.03, maxUp = 20, hitBoost = 14, maxSpin = 16,
	  sound = "Traffic Cone Hit", soundId = "rbxassetid://95895084690102", volume = 0.2, bounce = 34 },
	-- The one prop that does NOT fly: it takes barely half the kart's speed with it and drops. Weight
	-- reads off how far a prop travels, and the kick writes velocity outright -- density never enters it.
	{ tag = "KnockSign", contactMargin = 3, transfer = 0.55, base = 14, maxSpeed = 80, up = 0.03, maxUp = 14, hitBoost = 10, maxSpin = 9,
	  sound = "Barrel Hit", soundId = "rbxassetid://127217916118875", volume = 0.35, bounce = 26,
	  crashSound = "Car Bump", crashSoundId = "rbxassetid://137582423207576", crashVolume = 0.55 },
	{ tag = "KnockWheel", contactMargin = 3, transfer = 1.25, base = 34, maxSpeed = 190, up = 0.06, maxUp = 30, hitBoost = 16, maxSpin = 34,
	  sound = "Wheel Hit", soundId = "rbxassetid://110398254079899", volume = 0.18, bounce = 28,
	  spinSound = "Wheel Spin", spinSoundId = "rbxassetid://86342160093649" },
}

-- Impact SFX. Kick strength picks the volume and a little pitch scatter keeps a prop bouncing down a
-- straight from machine-gunning the same clip. The rolloff is overridden because the default inverse
-- curve is already down to a third by the time the sound reaches a camera sitting behind the kart.
local SOUND_GAP = 0.14
local SOUND_FULL_BOOST = 45 -- a hit this hard plays at the authored volume
local SOUND_MIN_VOLUME = 0.3
local ROLL_MIN = 20 -- full volume out to here: just inside the chase camera
local ROLL_MAX = 180

-- SOUND_GAP is per PROP, which only stops one prop hitting twice. Driving through a row of boxes is
-- one prop each, so it stacked the SAME clip N deep — that reads as one very loud hit, not as N.
-- So the CLIP is capped too: MAX_VOICES starts inside VOICE_WINDOW, each one quieter than the last,
-- so a pile-up thickens instead of just getting louder. Past ROLL_MAX the clip is inaudible anyway;
-- culling there stops props being knocked around the far side of the map spending the budget.
local VOICE_WINDOW = 0.2
local MAX_VOICES = 2
local VOICE_FALLOFF = 0.45 -- applied per voice already sounding

local lastKartPos: Vector3? = nil
local hitAt = setmetatable({}, { __mode = "k" }) :: any
local crashAt = setmetatable({}, { __mode = "k" }) :: any
local lastVel = setmetatable({}, { __mode = "k" }) :: any
local voices: { [string]: { number } } = {}

local function playClip(prop: BasePart, gate: any, name: string, id: string, volume: number)
	local now = os.clock()
	if now - (gate[prop] or 0) < SOUND_GAP then
		return
	end
	local cam = workspace.CurrentCamera
	if cam and (prop.Position - cam.CFrame.Position).Magnitude > ROLL_MAX then
		return
	end
	local recent = voices[name]
	if not recent then
		recent = {}
		voices[name] = recent
	end
	for i = #recent, 1, -1 do
		if now - recent[i] > VOICE_WINDOW then
			table.remove(recent, i)
		end
	end
	if #recent >= MAX_VOICES then
		return
	end
	local stacked = #recent
	table.insert(recent, now)
	gate[prop] = now
	local s = SoundKit.get(name) or SoundKit.fromId(id)
	s.Volume *= volume * VOICE_FALLOFF ^ stacked
	s.PlaybackSpeed *= 0.95 + math.random() * 0.12
	s.RollOffMode = Enum.RollOffMode.Linear
	s.RollOffMinDistance = ROLL_MIN
	s.RollOffMaxDistance = ROLL_MAX
	s.Parent = prop
	s:Play()
	Debris:AddItem(s, 5)
end

local function playHit(prop: BasePart, p: Profile, boost: number)
	playClip(prop, hitAt, p.sound, p.soundId,
		p.volume * math.clamp(boost / SOUND_FULL_BOOST, SOUND_MIN_VOLUME, 1))
end

-- The kart's half of the impact, laid over the prop's own clip. Not volume-scaled by the kick: a
-- sign is only ever hit at driving speed, and the cue is what tells the driver where the speed went.
local function playCrash(prop: BasePart, p: Profile)
	if p.crashSound then
		playClip(prop, crashAt, p.crashSound, p.crashSoundId :: string, p.crashVolume or 0.5)
	end
end

-- A bounce is a sharp change in the prop's velocity that no kick of ours explains: off a wall, the
-- floor, or another prop. Read off the REPLICATED velocity rather than a Touched event, so it also
-- covers props another player is knocking around, and so rolling (a gradual change) stays silent.
-- playHit's own gap is what keeps the recoil frame after our own kick from sounding twice.
local function checkBounce(prop: BasePart, p: Profile)
	local v = prop.AssemblyLinearVelocity
	local prev = lastVel[prop]
	lastVel[prop] = v
	if prev and (v - prev).Magnitude >= p.bounce then
		playHit(prop, p, (v - prev).Magnitude)
	end
end

-- Spin loop (tyres): a knocked wheel keeps rolling long after the impact, and silence while it does
-- reads as the prop being fake. Volume + pitch ride the spin rate, so it winds down as the wheel does.
local SPIN_MIN = 6 -- rad/s under which the wheel counts as stopped
local SPIN_FULL = 26 -- rad/s at which the loop plays at its authored level
local SPIN_RANGE = 260

local spinLoops = setmetatable({}, { __mode = "k" }) :: any
local spinBase = setmetatable({}, { __mode = "k" }) :: any

local function stopSpin(prop: BasePart)
	local loop = spinLoops[prop]
	if loop then
		spinLoops[prop] = nil
		loop:Destroy()
	end
end

local function updateSpin(prop: BasePart, p: Profile)
	if not p.spinSound then
		return
	end
	local spin = prop.AssemblyAngularVelocity.Magnitude
	if spin < SPIN_MIN then
		stopSpin(prop)
		return
	end
	local loop = spinLoops[prop]
	if not loop then
		loop = SoundKit.get(p.spinSound) or SoundKit.fromId(p.spinSoundId :: string)
		loop.Looped = true
		loop.RollOffMode = Enum.RollOffMode.Linear
		loop.RollOffMinDistance = ROLL_MIN
		loop.RollOffMaxDistance = SPIN_RANGE
		loop.Parent = prop
		loop:Play()
		spinLoops[prop] = loop
		spinBase[loop] = loop.Volume
	end
	local a = math.clamp((spin - SPIN_MIN) / (SPIN_FULL - SPIN_MIN), 0, 1)
	loop.Volume = (spinBase[loop] or 1) * a
	loop.PlaybackSpeed = 0.85 + 0.5 * a
end

local function localKart(): Model?
	return MatchScene.findByOwner(player.UserId)
end

-- Bodywork only, and re-measured rarely: GetExtentsSize counted whatever an ability had parented
-- into the kart, so a raised shield shell tripled the reach and props flew off from studs away.
-- Cached in the kart's OWN frame (pivot offset + half extents) so it rides a kart that is moving and
-- turning between refreshes.
local reachKart: Model? = nil
local reachOffset = Vector3.zero
local reachHalf = Vector3.zero
local reachAt = 0
local REACH_REFRESH = 0.25

local function footprintOf(kart: Model, pivot: CFrame): (Vector3, Vector3)
	local now = os.clock()
	if kart ~= reachKart or now - reachAt > REACH_REFRESH then
		reachKart = kart
		reachAt = now
		local cf, half = Karts.chassisFootprint(kart)
		reachOffset = pivot:PointToObjectSpace(cf.Position)
		reachHalf = half
	end
	return reachOffset, reachHalf
end

-- Half-extent of a prop, cached: this is read for every owned prop every frame purely to reject
-- the ones nowhere near the kart, and a prop's Size doesn't move. Weak keys, so a destroyed prop
-- drops out on its own.
local radiusCache: { [BasePart]: number } = (setmetatable({}, { __mode = "k" }) :: any)

local function radiusOf(prop: BasePart): number
	local r = radiusCache[prop]
	if not r then
		local s = prop.Size
		r = math.max(s.X, s.Y, s.Z) / 2
		radiusCache[prop] = r
	end
	return r
end

-- Raise a prop's OUTWARD speed to `desired` and leave the rest of its velocity alone, so a prop
-- already leaving faster than that is untouched: pushing every frame fought the physics.
local function shove(prop: BasePart, p: Profile, dir: Vector3, desired: number): number
	local current = prop.AssemblyLinearVelocity
	local outward = current:Dot(dir)
	if desired <= outward then
		return 0
	end
	local boost = desired - outward
	local newVel = current + dir * boost
	local upY = math.clamp(newVel.Y + desired * p.up, -p.maxUp, p.maxUp)
	prop.AssemblyLinearVelocity = Vector3.new(newVel.X, upY, newVel.Z)
	-- Tumble/roll only on a real whack — overwriting spin every frame fought the physics. Same test
	-- gates the impact sound: leaning on a prop keeps boost near zero, and only a hit should be heard.
	if boost > p.hitBoost then
		local spin = math.min(desired / math.max(radiusOf(prop), 1), p.maxSpin)
		prop.AssemblyAngularVelocity = Vector3.yAxis:Cross(dir) * spin
		playHit(prop, p, boost)
	end
	return boost
end

local function kick(prop: BasePart, p: Profile, kartPos: Vector3, kartBox: CFrame, kartHalf: Vector3, kartVel: Vector3, kartLook: Vector3)
	local propPos = prop.Position
	local radius = radiusOf(prop)
	local outer = math.max(kartHalf.X, kartHalf.Z)
	-- Squared reject before anything else: most props are nowhere near the kart, and the two
	-- Magnitude calls this replaces were the whole per-prop cost for them. Round the LONGEST axis,
	-- so it only ever rejects props the box test would have rejected anyway.
	local ax = propPos.X - kartPos.X
	local az = propPos.Z - kartPos.Z
	local awayDist2 = ax * ax + az * az
	local reach = radius + outer + p.contactMargin
	if awayDist2 > reach * reach then
		return
	end
	-- Vertical band: don't re-kick a prop flying overhead (avoids mid-air jitter).
	if math.abs(propPos.Y - kartPos.Y) > radius + outer then
		return
	end
	-- ...and now the shape it actually has: a prop level with the kart's flank is a hit, the same
	-- prop the same distance off its side is the kart driving past it.
	if Karts.flatGap(kartBox, kartHalf, propPos) > radius + p.contactMargin then
		return
	end

	local away = Vector3.new(ax, 0, az)
	local horiz = Vector3.new(kartVel.X, 0, kartVel.Z)
	local speed = horiz.Magnitude
	local dir: Vector3
	if awayDist2 > 0.01 then
		dir = away.Unit
	elseif speed > 0.1 then
		dir = horiz.Unit
	else
		dir = Vector3.new(kartLook.X, 0, kartLook.Z)
		if dir.Magnitude < 0.1 then
			return
		end
		dir = dir.Unit
	end

	-- The crash rides the KICK, never the drift field: driving into a sign is a collision, sweeping
	-- one out of the way mid-slide is not.
	if shove(prop, p, dir, math.clamp(speed * p.transfer + p.base, 0, p.maxSpeed)) > p.hitBoost then
		playCrash(prop, p)
	end
end

-- Drift field: while the local kart is powersliding, props inside the box around it are thrown out
-- of it whether or not the bodywork ever touches them (DriftRepel owns the reach and the strength).
local function repel(prop: BasePart, p: Profile, kartPos: Vector3)
	local dir, desired = DriftRepel.field(kartPos, prop.Position, radiusOf(prop))
	if dir then
		shove(prop, p, dir, math.min(desired, p.maxSpeed))
	end
end

-- Membership is maintained off the tag signals rather than re-read per frame: GetTagged allocates a
-- fresh array per call AND returns every arena's props (a race map carries 40-50, and every live
-- match holds its own clone), so the frame cost grew with matches this player cannot even see.
--
-- Props are bucketed by MATCH LAYER, the same scoping the server registers them under: a prop inside
-- an arena clone answers to that arena's match, everything else (the training set) is free-roam. Only
-- the bucket for the layer the local player is actually in is ever walked, and outside a karting zone
-- the Heartbeat is disconnected entirely.
local buckets: { [string]: { BasePart } } = {}
local propLayer: { [BasePart]: string } = {}
local propSlot: { [BasePart]: number } = {}
local propProfile: { [BasePart]: Profile } = {}
local owned: { [BasePart]: Profile } = {}
local ownerConn: { [BasePart]: RBXScriptConnection } = {}
local pendingConn: { [Instance]: RBXScriptConnection } = {}
local lastPos: { [BasePart]: Vector3 } = {}

local active: { BasePart }? = nil
local activeLayer: string? = nil

local function bucketFor(layer: string): { BasePart }
	local b = buckets[layer]
	if not b then
		b = {}
		buckets[layer] = b
	end
	return b
end

-- Every free-roam layer is ONE bucket, keyed by this, because the training set reads as "" or
-- "training" depending on whether its folder is stamped, and both mean the same set of props.
local FREE_ROAM = "*free"

-- Same walk the server's layerOf does: MapInstance stamps an arena clone with its match id before
-- parenting it, so the answer is settled by the time a prop's tag replicates.
local function layerOf(inst: Instance): string
	local node: Instance? = inst
	while node and node ~= workspace do
		local v = node:GetAttribute(MatchLayer.KART_ATTR)
		if typeof(v) == "string" and v ~= "" then
			return if MatchLayer.isMatch(v) then v else FREE_ROAM
		end
		node = node.Parent
	end
	return FREE_ROAM
end

local function removeFromBucket(part: BasePart)
	local layer = propLayer[part]
	local i = propSlot[part]
	if not layer or not i then
		return
	end
	local list = buckets[layer]
	local last = #list
	local moved = list[last]
	list[i] = moved
	propSlot[moved] = i
	list[last] = nil
end

local function rebucket(part: BasePart)
	if not propSlot[part] then
		return
	end
	local layer = layerOf(part)
	if layer == propLayer[part] then
		return
	end
	removeFromBucket(part)
	local list = bucketFor(layer)
	table.insert(list, part)
	propLayer[part] = layer
	propSlot[part] = #list
end

local track: (Instance, Profile) -> ()

local function untrack(prop: Instance)
	local pending = pendingConn[prop]
	if pending then
		pending:Disconnect()
		pendingConn[prop] = nil
	end
	local part = prop :: BasePart
	removeFromBucket(part)
	stopSpin(part)
	propLayer[part] = nil
	propSlot[part] = nil
	propProfile[part] = nil
	owned[part] = nil
	lastPos[part] = nil
	lastVel[part] = nil
	local conn = ownerConn[part]
	if conn then
		conn:Disconnect()
		ownerConn[part] = nil
	end
end

-- Tagged instances also sit in map templates and ability assets; only what is in the world can be
-- driven into. A template that is later cloned into Workspace fires its own added signal, but a part
-- that is parented in after being tagged does not, hence the one-shot retry.
function track(prop: Instance, profile: Profile)
	if not prop:IsA("BasePart") or propSlot[prop] then
		return
	end
	if not prop:IsDescendantOf(workspace) then
		if not pendingConn[prop] then
			pendingConn[prop] = prop.AncestryChanged:Connect(function()
				if prop:IsDescendantOf(workspace) then
					local conn = pendingConn[prop]
					pendingConn[prop] = nil
					if conn then
						conn:Disconnect()
					end
					track(prop, profile)
				end
			end)
		end
		return
	end

	local layer = layerOf(prop)
	local list = bucketFor(layer)
	table.insert(list, prop)
	propLayer[prop] = layer
	propSlot[prop] = #list
	propProfile[prop] = profile

	local function syncOwner()
		owned[prop] = if prop:GetAttribute(OWNER_ATTR) == player.UserId then profile else nil
	end
	ownerConn[prop] = Conns.instance(prop, prop:GetAttributeChangedSignal(OWNER_ATTR):Connect(syncOwner))
	syncOwner()
	-- An arena the server drops reaches this client as Parent = nil with the tag still on: the
	-- tag-removed signal never fires for it, so the ledgers only empty from here. Re-tracking parks
	-- the prop back on the wait-for-Workspace watch in case the same instance returns.
	Conns.onRelease(prop, function()
		untrack(prop)
		track(prop, profile)
	end)
	-- Replication does not promise the arena's MatchId has landed by the time the prop's tag does,
	-- and a prop that resolved free-roam by a frame would never answer to its own match again.
	task.defer(rebucket, prop)
end

-- A prop that has not moved since the last sample is asleep: nothing can have bounced, so skip both
-- assembly-velocity reads (the expensive half). Out of earshot the same is true of the audio, which
-- is all the passive pass does.
local PASSIVE_HZ = 30
local WAKE_EPS = 0.01
local passiveAcc = 0

local heartbeat: RBXScriptConnection? = nil

local function step(dt: number)
	local list = active
	if not list then
		return
	end

	local kart = localKart()
	if kart then
		local pivot = kart:GetPivot()
		local pos = pivot.Position
		local vel = if lastKartPos and dt > 0 then (pos - lastKartPos) / dt else Vector3.zero
		lastKartPos = pos
		local kartOffset, kartHalf = footprintOf(kart, pivot)
		local kartBox = pivot * CFrame.new(kartOffset)
		local look = pivot.LookVector
		local drifting = DriftRepel.active(kart)
		for prop, profile in owned do
			if prop.Parent then
				if drifting then
					repel(prop, profile, pos)
				end
				kick(prop, profile, pos, kartBox, kartHalf, vel, look)
			end
		end
	else
		lastKartPos = nil
		reachKart = nil -- the cache pins a destroyed kart otherwise: nothing re-measures once it's gone
	end

	passiveAcc += dt
	if passiveAcc < 1 / PASSIVE_HZ then
		return
	end
	passiveAcc = 0

	local cam = workspace.CurrentCamera
	local camPos = if cam then cam.CFrame.Position else nil
	for _, prop in list do
		local pos = prop.Position
		local prev = lastPos[prop]
		lastPos[prop] = pos
		if prev and (pos - prev).Magnitude <= WAKE_EPS and not spinLoops[prop] then
			continue
		end
		if camPos and (pos - camPos).Magnitude > ROLL_MAX then
			stopSpin(prop)
			lastVel[prop] = nil
			continue
		end
		local profile = propProfile[prop]
		if profile then
			checkBounce(prop, profile)
			updateSpin(prop, profile)
		end
	end
end

-- Which props this player can touch or hear. Racing or watching a race: that match's arena only.
-- Training: the free-roam set. Lobby-side: none — the training ground is a layer of its own precisely
-- so the lobby neither sees nor hears it.
local function layerToWatch(): string?
	local zone = PlayerState.get()
	local Zone = PlayerState.Zone
	if zone == Zone.Match or zone == Zone.Spectate then
		local view = MatchLayer.viewLayer(player)
		return if MatchLayer.isMatch(view) then view else nil
	elseif zone == Zone.Training then
		return FREE_ROAM
	end
	return nil
end

local function refreshActive()
	local want = layerToWatch()
	if want == activeLayer then
		return
	end
	activeLayer = want

	if active then
		for _, prop in active do
			stopSpin(prop)
			lastVel[prop] = nil
			lastPos[prop] = nil
		end
	end
	active = if want then bucketFor(want) else nil
	passiveAcc = 0

	if active and not heartbeat then
		heartbeat = RunService.Heartbeat:Connect(step)
	elseif not active and heartbeat then
		heartbeat:Disconnect()
		heartbeat = nil
		lastKartPos = nil
		reachKart = nil
	end
end

function BounceBallController:Init() end

function BounceBallController:Start()
	for _, profile in PROFILES do
		for _, prop in CollectionService:GetTagged(profile.tag) do
			track(prop, profile)
		end
		CollectionService:GetInstanceAddedSignal(profile.tag):Connect(function(prop)
			track(prop, profile)
		end)
		CollectionService:GetInstanceRemovedSignal(profile.tag):Connect(untrack)
	end

	PlayerState.Changed:Connect(refreshActive)
	player:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(refreshActive)
	refreshActive()
end

return BounceBallController
