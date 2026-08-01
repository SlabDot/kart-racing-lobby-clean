--@title: BounceBallController
--[[@description:
	Client kick for the training knock-props: the bouncy BallsToBounce (BounceBallService) and
	the Box/Barrel/Cone/Wheel props (InteractiblePropService). The kart sim runs locally and the server
	hands a nearby prop's network ownership to this player (stamping `KnockOwner` + a kind tag).
	Each frame, for props this player owns that the local kart is touching, we set the prop's
	velocity outward — applied on the owning client, so it's instant and replicates up, and the
	kind's impact sound plays on the same frame.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Scripts")
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local SoundKit = require(Shared:WaitForChild("SoundKit"))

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
}

local PROFILES: { Profile } = {
	{ tag = "KnockBall", contactMargin = 4, transfer = 1.25, base = 38, maxSpeed = 200, up = 0.12, maxUp = 55, hitBoost = 25, maxSpin = 30,
	  sound = "Ball Hit", soundId = "rbxassetid://97013191587260", volume = 1, bounce = 22 },
	{ tag = "KnockBox", contactMargin = 3, transfer = 1.1, base = 30, maxSpeed = 170, up = 0.05, maxUp = 28, hitBoost = 15, maxSpin = 14,
	  sound = "Crate Hit", soundId = "rbxassetid://81629588521032", volume = 0.45, bounce = 32 },
	{ tag = "KnockBarrel", contactMargin = 3, transfer = 1.2, base = 32, maxSpeed = 185, up = 0.05, maxUp = 26, hitBoost = 16, maxSpin = 26,
	  sound = "Barrel Hit", soundId = "rbxassetid://127217916118875", volume = 0.45, bounce = 30 },
	{ tag = "KnockCone", contactMargin = 3, transfer = 1.1, base = 28, maxSpeed = 150, up = 0.03, maxUp = 20, hitBoost = 14, maxSpin = 16,
	  sound = "Traffic Cone Hit", soundId = "rbxassetid://95895084690102", volume = 0.45, bounce = 34 },
	{ tag = "KnockWheel", contactMargin = 3, transfer = 1.25, base = 34, maxSpeed = 190, up = 0.06, maxUp = 30, hitBoost = 16, maxSpin = 34,
	  sound = "Wheel Hit", soundId = "rbxassetid://110398254079899", volume = 0.4, bounce = 28,
	  spinSound = "Wheel Spin", spinSoundId = "rbxassetid://86342160093649" },
}

-- Impact SFX. Kick strength picks the volume and a little pitch scatter keeps a prop bouncing down a
-- straight from machine-gunning the same clip. The rolloff is overridden because the default inverse
-- curve is already down to a third by the time the sound reaches a camera sitting behind the kart.
local SOUND_GAP = 0.14
local SOUND_FULL_BOOST = 45 -- a hit this hard plays at the authored volume
local SOUND_MIN_VOLUME = 0.6
local ROLL_MIN = 30 -- full volume out to here: roughly where the chase camera sits
local ROLL_MAX = 320

-- SOUND_GAP is per PROP, which only stops one prop hitting twice. Driving through a row of boxes is
-- one prop each, so it stacked the SAME clip N deep — that reads as one very loud hit, not as N.
-- So the CLIP is capped too: MAX_VOICES starts inside VOICE_WINDOW, each one quieter than the last,
-- so a pile-up thickens instead of just getting louder. Past ROLL_MAX the clip is inaudible anyway;
-- culling there stops props being knocked around the far side of the map spending the budget.
local VOICE_WINDOW = 0.2
local MAX_VOICES = 3
local VOICE_FALLOFF = 0.6 -- applied per voice already sounding

local lastKartPos: Vector3? = nil
local hitAt = setmetatable({}, { __mode = "k" }) :: any
local lastVel = setmetatable({}, { __mode = "k" }) :: any
local voices: { [string]: { number } } = {}

local function playHit(prop: BasePart, p: Profile, boost: number)
	local now = os.clock()
	if now - (hitAt[prop] or 0) < SOUND_GAP then
		return
	end
	local cam = workspace.CurrentCamera
	if cam and (prop.Position - cam.CFrame.Position).Magnitude > ROLL_MAX then
		return
	end
	local recent = voices[p.sound]
	if not recent then
		recent = {}
		voices[p.sound] = recent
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
	hitAt[prop] = now
	local s = SoundKit.get(p.sound) or SoundKit.fromId(p.soundId)
	s.Volume *= p.volume
		* math.clamp(boost / SOUND_FULL_BOOST, SOUND_MIN_VOLUME, 1)
		* VOICE_FALLOFF ^ stacked
	s.PlaybackSpeed *= 0.95 + math.random() * 0.12
	s.RollOffMode = Enum.RollOffMode.Linear
	s.RollOffMinDistance = ROLL_MIN
	s.RollOffMaxDistance = ROLL_MAX
	s.Parent = prop
	s:Play()
	Debris:AddItem(s, 5)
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

local function kick(prop: BasePart, p: Profile, kartPos: Vector3, kartReach: number, kartVel: Vector3, kartLook: Vector3)
	local propPos = prop.Position
	local radius = math.max(prop.Size.X, prop.Size.Y, prop.Size.Z) / 2
	local away = Vector3.new(propPos.X - kartPos.X, 0, propPos.Z - kartPos.Z)
	if away.Magnitude > radius + kartReach + p.contactMargin then
		return
	end
	-- Vertical band: don't re-kick a prop flying overhead (avoids mid-air jitter).
	if math.abs(propPos.Y - kartPos.Y) > radius + kartReach then
		return
	end

	local horiz = Vector3.new(kartVel.X, 0, kartVel.Z)
	local speed = horiz.Magnitude
	local dir: Vector3
	if away.Magnitude > 0.1 then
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

	local desired = math.clamp(speed * p.transfer + p.base, 0, p.maxSpeed)
	local current = prop.AssemblyLinearVelocity
	local outward = current:Dot(dir)
	if desired <= outward then
		return
	end
	local boost = desired - outward
	local newVel = current + dir * boost
	local upY = math.clamp(newVel.Y + desired * p.up, -p.maxUp, p.maxUp)
	prop.AssemblyLinearVelocity = Vector3.new(newVel.X, upY, newVel.Z)
	-- Tumble/roll only on a real whack — overwriting spin every frame fought the physics. Same test
	-- gates the impact sound: leaning on a prop keeps boost near zero, and only a hit should be heard.
	if boost > p.hitBoost then
		local spin = math.min(desired / math.max(radius, 1), p.maxSpin)
		prop.AssemblyAngularVelocity = Vector3.yAxis:Cross(dir) * spin
		playHit(prop, p, boost)
	end
end

function BounceBallController:Init() end

function BounceBallController:Start()
	RunService.Heartbeat:Connect(function(dt)
		local kart = localKart()
		local pos, vel, look, kartReach
		if kart then
			local pivot = kart:GetPivot()
			pos = pivot.Position
			vel = if lastKartPos and dt > 0 then (pos - lastKartPos) / dt else Vector3.zero
			lastKartPos = pos
			look = pivot.LookVector
			local extents = kart:GetExtentsSize()
			kartReach = math.max(extents.X, extents.Z) / 2
		else
			lastKartPos = nil
		end

		for _, profile in PROFILES do
			for _, prop in CollectionService:GetTagged(profile.tag) do
				if not prop:IsA("BasePart") then
					continue
				end
				-- Kicking needs our kart; hearing a prop bounce does not.
				if kart and prop:GetAttribute(OWNER_ATTR) == player.UserId then
					kick(prop, profile, pos, kartReach, vel, look)
				end
				checkBounce(prop, profile)
				updateSpin(prop, profile)
			end
		end
	end)
end

return BounceBallController
