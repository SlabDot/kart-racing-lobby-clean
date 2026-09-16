--!strict
--@title: GunnerService
--[[@description:
	Back-seat RPG rider (/gunner <player>, AdminCommands). The target loses their kart, is welded to
	the caller's NpcMountSit seat with a rocket launcher, and gets a fire button that sends one rocket
	out the back on a cooldown. A prototype for a future gamemode.

	Server-authoritative: `rides` is the only thing that decides whether a shot happens. The rider's
	AIM is the one client-supplied value, clamped here and re-published as attributes on the rider so
	every client poses them the same way -- angles, never permission.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local StarterPlayer = game:GetService("StarterPlayer")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local MatchLayer = require(Shared.MatchLayer)
local Karts = require(Shared.Abilities.Util.Karts)
local RocketLauncher = require(Shared.Abilities.Util.RocketLauncher)
local GunnerConfig = require(ReplicatedStorage.Config.GunnerConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local KartService = require(ServerScriptService.Services.KartService.Main)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local GunnerService = {}

type Ride = { riderId: number, lastShot: number, aimYaw: number, aimPitch: number, stay: boolean }

-- What a caller may vary about a ride. `stay` is the duo gamemode's: the rider is IN a match, so
-- dropping the ride must not pivot them home mid-race — the match owns where they end up.
export type MountOptions = { stay: boolean?, notice: string? }
local rides: { [number]: Ride } = {} -- driverId -> ride
local riderToDriver: { [number]: number } = {} -- the authority for "may this player fire?"

local function playerOf(userId: number): Player?
	local p = Players:GetPlayerByUserId(userId)
	return if p and p.Parent == Players then p else nil
end

local function hrpOf(character: Model?): BasePart?
	local hrp = character and character:FindFirstChild("HumanoidRootPart")
	return if hrp and hrp:IsA("BasePart") then hrp :: BasePart else nil
end

-- A rider whose kart was DRAWN has no character at all: PlayerRider stows the real body for as long
-- as one is drawn, and destroyKart is what hands it back -- a frame or two later, via LoadCharacter.
local CHARACTER_WAIT = 5

local function waitForCharacter(rider: Player): Model?
	local deadline = os.clock() + CHARACTER_WAIT
	while true do
		local character = rider.Character
		if character and hrpOf(character) then
			return character
		end
		if rider.Parent ~= Players or os.clock() >= deadline then
			return nil
		end
		task.wait(0.1)
	end
end

local function seatCFrame(kart: Model, body: BasePart): CFrame
	local att = kart:FindFirstChild(GunnerConfig.SeatAttach, true)
	local base = if att and att:IsA("Attachment") then (att :: Attachment).WorldCFrame else body.CFrame
	return base * CFrame.Angles(0, math.rad(GunnerConfig.SeatYawDeg), 0) + Vector3.new(0, GunnerConfig.SeatLiftStuds, 0)
end

local COLLIDE_ATTR = "_gunnerWasCollidable"

-- A welded passenger has to be non-physical. Their limbs hang off the back of the kart, which is
-- exactly where the DRIVER's chase camera probes for geometry every frame: a collidable body there
-- reels the lens in (occlusion) and shoves it up (the ground clamp), so picking up a gunner reads as
-- the driving camera breaking. CanQuery goes with it so ability casts don't stop on them either.
local function setPhantom(character: Model, on: boolean)
	for _, d in character:GetDescendants() do
		if not d:IsA("BasePart") then
			continue
		end
		if on then
			-- Snapshot ONCE. A second mount without a dismount in between would save the phantom's own
			-- false as the restore target, and the body never becomes solid again.
			if d:GetAttribute(COLLIDE_ATTR) == nil then
				d:SetAttribute(COLLIDE_ATTR, d.CanCollide)
			end
			d.CanCollide = false
			d.CanQuery = false
			d.Massless = true
		elseif typeof(d:GetAttribute(COLLIDE_ATTR)) == "boolean" then
			d.CanCollide = d:GetAttribute(COLLIDE_ATTR) :: boolean
			d.CanQuery = true
			d.Massless = false
			d:SetAttribute(COLLIDE_ATTR, nil)
		end
	end
end

local function weldRider(body: BasePart, character: Model, pose: CFrame): boolean
	local hrp = hrpOf(character)
	local hum = character:FindFirstChildOfClass("Humanoid")
	if not (hrp and hum) then
		return false
	end

	-- A humanoid welded to a kart is genuinely airborne, so the state machine reports Freefall and
	-- Animate loops the fall clip under the gunner pose. Same treatment RocketLauncher gives the NPC
	-- on this seat; PlatformStand doesn't suppress an Animator track (KartDriverMount's warning is
	-- about the built-in SIT pose, which comes from the state machine).
	hum.PlatformStand = true
	hum.EvaluateStateMachine = false
	hum.Sit = false
	hum.WalkSpeed = 0
	hum.JumpPower = 0
	hum.AutoRotate = false
	local animate = character:FindFirstChild("Animate")
	if animate and animate:IsA("BaseScript") then
		(animate :: BaseScript).Disabled = true
	end

	setPhantom(character, true)
	hrp.Anchored = false
	hrp.CFrame = pose

	-- Part0 is the BODY, not the seat: a Weld needs a BasePart, so the seat pose folds into C0.
	local weld = Instance.new("Weld")
	weld.Name = GunnerConfig.WeldName
	weld.Part0 = body
	weld.Part1 = hrp
	weld.C0 = body.CFrame:Inverse() * pose
	weld.C1 = CFrame.new()
	weld.Parent = body
	return true
end

-- The ability's own launcher model, so the rider carries the same prop (and the same RocketAmmoSpawn
-- muzzle every client fires from) as the NPC gunner.
local function giveLauncher(character: Model)
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local abilityAssets = assets and assets:FindFirstChild("AbilityAssets")
	local ability = abilityAssets and abilityAssets:FindFirstChild(GunnerConfig.LauncherAbility)
	local models = ability and ability:FindFirstChild("Models")
	local source = models and models:FindFirstChild(GunnerConfig.LauncherModel)
	if not (source and source:IsA("Model")) then
		warn(`[GunnerService] AbilityAssets/{GunnerConfig.LauncherAbility}/Models/{GunnerConfig.LauncherModel} missing`)
		return
	end

	local anchorPart: BasePart?
	local place: CFrame
	local mount = character:FindFirstChild(GunnerConfig.MountAttach, true)
	if mount and mount:IsA("Attachment") and mount.Parent and mount.Parent:IsA("BasePart") then
		anchorPart = mount.Parent :: BasePart
		place = (mount :: Attachment).WorldCFrame
	else
		local hand = character:FindFirstChild("RightHand")
			or character:FindFirstChild("Right Arm")
			or character:FindFirstChild("UpperTorso")
			or hrpOf(character)
		if not (hand and hand:IsA("BasePart")) then
			return
		end
		anchorPart = hand :: BasePart
		place = (hand :: BasePart).CFrame * GunnerConfig.HandOffset
	end

	local launcher = source:Clone()
	launcher.Name = "GunnerLauncher"
	local rot = GunnerConfig.LauncherRotDeg
	place = place * CFrame.Angles(math.rad(rot.X), math.rad(rot.Y), math.rad(rot.Z))
	if launcher.PrimaryPart then
		launcher:PivotTo(place)
	else
		launcher:MoveTo(place.Position)
	end
	launcher.Parent = character

	for _, d in launcher:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = false
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			local w = Instance.new("WeldConstraint")
			w.Name = GunnerConfig.WeldName
			w.Part0 = anchorPart
			w.Part1 = d
			w.Parent = d
		end
	end
end

local function stripRide(character: Model?)
	if not character then
		return
	end
	setPhantom(character, false)
	local hrp = hrpOf(character)
	if hrp then
		for _, j in hrp:GetJoints() do
			if j:IsA("Weld") and j.Name == GunnerConfig.WeldName then
				j:Destroy()
			end
		end
		hrp.Anchored = false
	end
	local launcher = character:FindFirstChild("GunnerLauncher")
	if launcher then
		launcher:Destroy()
	end
	-- Animate back BEFORE the state machine, so the first state it lands in is one it's listening for.
	local animate = character:FindFirstChild("Animate")
	if animate and animate:IsA("BaseScript") then
		(animate :: BaseScript).Disabled = false
	end
	local hum = character:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.AutoRotate = true
		hum.PlatformStand = false
		hum.EvaluateStateMachine = true
		-- From StarterPlayer, not the engine default: this place ships CharacterWalkSpeed 35.
		hum.WalkSpeed = StarterPlayer.CharacterWalkSpeed
		hum.JumpPower = StarterPlayer.CharacterJumpPower
	end
end

function GunnerService.riderOf(driverId: number): number?
	local ride = rides[driverId]
	return if ride then ride.riderId else nil
end

-- The inverse of riderOf: whose kart is this player riding on, if any. `/gunner ride` made both
-- directions reachable, so "am I in a ride" needs both halves to be askable.
function GunnerService.driverOf(riderId: number): number?
	return riderToDriver[riderId]
end

function GunnerService.dismount(driverId: number): boolean
	local ride = rides[driverId]
	if not ride then
		return false
	end
	rides[driverId] = nil
	riderToDriver[ride.riderId] = nil

	local driver = playerOf(driverId)
	if driver then
		driver:SetAttribute(GunnerConfig.DriverAttr, nil)
	end

	local rider = playerOf(ride.riderId)
	if rider then
		rider:SetAttribute(GunnerConfig.RiderAttr, nil)
		stripRide(rider.Character)
		Network:FireClient(GunnerConfig.StateRemote, rider, { mounted = false })
		-- They gave up a kart to get on, so don't drop them onto a moving track. A ride the caller
		-- owns the aftermath of (duo: the match re-seats or re-karts them) opts out.
		if not ride.stay then
			pcall(function()
				Import("LobbySpawnService").returnToLobby(rider)
			end)
		end
	end
	return true
end

function GunnerService.mount(driver: Player, rider: Player, opts: MountOptions?): (boolean, string?)
	if not GunnerConfig.Enabled then
		return false, "the gunner is disabled"
	end
	if driver == rider then
		return false, "you can't ride your own kart"
	end

	local driverKart = Karts.findByOwner(driver.UserId)
	if not driverKart then
		return false, `{driver.Name} has no kart to ride on`
	end
	local riderKart = Karts.findByOwner(rider.UserId)

	-- Exact equality, so training can't reach into a live race and pull a racer out of it.
	local riderLayer = if riderKart then Karts.layer(riderKart) else MatchLayer.viewLayer(rider)
	if Karts.layer(driverKart) ~= riderLayer then
		return false, `{rider.Name} is not where you are (different match)`
	end

	GunnerService.dismount(driver.UserId)
	local previous = riderToDriver[rider.UserId]
	if previous then
		GunnerService.dismount(previous)
	end

	-- Unconditional, and BEFORE the character is read: destroyKart is the one restore path for a
	-- stowed body, and it runs for a kartless player too. Reading rider.Character any earlier is what
	-- made every duo gunner fail -- Match stows its members at Selection, gunner included.
	KartService:DespawnFor(rider)
	local character = waitForCharacter(rider)
	if not character then
		return false, `{rider.Name} has no character loaded`
	end

	-- Re-read: the despawn yields while a stowed rider is handed a body, and the kart can go in the gap.
	driverKart = Karts.findByOwner(driver.UserId)
	local body = if driverKart then Karts.getBody(driverKart) else nil
	if not (driverKart and body) then
		return false, `{driver.Name} has no kart to ride on`
	end

	if not weldRider(body, character, seatCFrame(driverKart, body)) then
		return false, "couldn't weld the rider to the seat"
	end
	giveLauncher(character)

	rides[driver.UserId] = {
		riderId = rider.UserId,
		lastShot = 0,
		aimYaw = 0,
		aimPitch = 0,
		stay = opts ~= nil and opts.stay == true,
	}
	riderToDriver[rider.UserId] = driver.UserId
	driver:SetAttribute(GunnerConfig.DriverAttr, rider.UserId)
	rider:SetAttribute(GunnerConfig.RiderAttr, driver.UserId)
	Network:FireClient(GunnerConfig.StateRemote, rider, {
		mounted = true,
		driverId = driver.UserId,
		notice = (opts and opts.notice)
			or `You're the gunner on {driver.Name}'s kart — aim with the mouse, FIRE (or F) to shoot`,
	})
	return true
end

-- Where the gunner is pointing, for the clients that pose them. Addressed the same way a shot is --
-- the match layer that can see the kart -- and sent UNRELIABLY, because only the newest heading means
-- anything and a resent stale one is worse than a dropped one. This is the whole reason the ride can
-- be on: as two replicated player attributes it was every client in the server, at AimSendHz, whether
-- or not they could see the ride at all. The rider is skipped: their own aim is what they are already
-- posing from, and a round trip behind it would fight their hand.
local function relayAim(rider: Player, ride: Ride)
	local kart = Karts.findByOwner(riderToDriver[rider.UserId] or 0)
	local layer = if kart then Karts.layer(kart) else ""
	for _, p in Players:GetPlayers() do
		if p ~= rider and MatchLayer.hears(layer, MatchLayer.viewLayer(p)) then
			Network:FireClient(GunnerConfig.AimRelayRemote, p, rider.UserId, ride.aimYaw, ride.aimPitch)
		end
	end
end

-- Same reach as AbilityService's own broadcast, so a rocket in one arena isn't drawn in another.
local function broadcastShot(driverId: number, ride: Ride)
	local kart = Karts.findByOwner(driverId)
	local layer = if kart then Karts.layer(kart) else ""
	local payload = {
		driverId = driverId,
		riderId = ride.riderId,
		aimYaw = ride.aimYaw,
		aimPitch = ride.aimPitch,
	}
	for _, p in Players:GetPlayers() do
		if MatchLayer.hears(layer, MatchLayer.viewLayer(p)) then
			Network:FireClient(GunnerConfig.ShotRemote, p, payload)
		end
	end
	-- Same aim math as GunnerAim.dirOf: yaw off the kart's flat rear, then pitch.
	local cf = Karts.getCFrame(kart)
	local back = if cf then Vector3.new(cf.RightVector.X, 0, cf.RightVector.Z) else Vector3.zero
	if back.Magnitude > 1e-3 then
		local horiz = CFrame.fromAxisAngle(Vector3.yAxis, ride.aimYaw):VectorToWorldSpace(back.Unit)
		local dir = (horiz * math.cos(ride.aimPitch) + Vector3.yAxis * math.sin(ride.aimPitch)).Unit
		RocketLauncher.fireBotShot(driverId, dir, GunnerConfig.Shot)
	end
end

-- The rider's own ride, or nil if they aren't in one. The only thing that decides whether a client
-- may aim or fire -- the payloads below are angles, never permission.
local function rideOf(rider: Player): (Ride?, number?)
	local driverId = riderToDriver[rider.UserId]
	local ride = if driverId then rides[driverId] else nil
	if ride and ride.riderId == rider.UserId then
		return ride, driverId
	end
	return nil, nil
end

-- Yaw WRAPS (the gunner traverses all the way round, as the tank turret does), pitch clamps to the
-- arc a body welded to the seat could plausibly reach.
local function takeAim(ride: Ride, rider: Player, yaw: any, pitch: any)
	local y, p = tonumber(yaw), tonumber(pitch)
	if not y or not p or y ~= y or p ~= p then
		return
	end
	ride.aimYaw = (y + math.pi) % (2 * math.pi) - math.pi
	ride.aimPitch = math.clamp(p, math.rad(GunnerConfig.MinPitchDeg), math.rad(GunnerConfig.MaxPitchDeg))
	relayAim(rider, ride)
end

local function onAim(rider: Player, aimYaw: any, aimPitch: any)
	local ride = rideOf(rider)
	if ride then
		takeAim(ride, rider, aimYaw, aimPitch)
	end
end

local function onFire(rider: Player, aimYaw: any, aimPitch: any)
	local ride, driverId = rideOf(rider)
	if not (ride and driverId) then
		return
	end
	-- The aim the trigger was pulled on, not whatever the throttled stream last landed: at 12 Hz a
	-- shot fired mid-sweep would otherwise leave along an aim up to a frame-and-a-half stale.
	takeAim(ride, rider, aimYaw, aimPitch)
	local now = os.clock()
	if now - ride.lastShot < GunnerConfig.Cooldown - GunnerConfig.CooldownGrace then
		return
	end
	-- The rocket is fired FROM the kart, so a missing one is a teardown we missed, not a shot.
	if not Karts.findByOwner(driverId) then
		GunnerService.dismount(driverId)
		return
	end
	ride.lastShot = now
	broadcastShot(driverId, ride)
end

-- Any ride `userId` is part of, from either seat. Collected first: dismount mutates `rides`.
-- Public because leaving a match is a second exit from a ride: without it the leaver keeps the
-- rider weld and PlatformStand, and the only other dismount runs off a roster they are no longer on.
function GunnerService.dropRidesFor(userId: number)
	local drivers: { number } = {}
	if rides[userId] then
		table.insert(drivers, userId)
	end
	local asRider = riderToDriver[userId]
	if asRider then
		table.insert(drivers, asRider)
	end
	for _, id in drivers do
		GunnerService.dismount(id)
	end
end

function GunnerService:Init()
	Network.getRemoteEvent(GunnerConfig.StateRemote)
	Network.getRemoteEvent(GunnerConfig.FireRemote)
	Network.getRemoteEvent(GunnerConfig.ShotRemote)
	Network.getRemoteEvent(GunnerConfig.AimRemote)
	Network.getUnreliableEvent(GunnerConfig.AimRelayRemote)
end

function GunnerService:Start()
	-- Flood guard only; the cooldown above is the real gate.
	local fireLimit = RateLimit.New(6)
	Network.OnServerEvent(GunnerConfig.FireRemote):Connect(function(player, aimYaw, aimPitch)
		if fireLimit:CheckRate(player) then
			onFire(player, aimYaw, aimPitch)
		end
	end)

	local aimLimit = RateLimit.New(GunnerConfig.AimRate)
	Network.OnServerEvent(GunnerConfig.AimRemote):Connect(function(player, aimYaw, aimPitch)
		if aimLimit:CheckRate(player) then
			onAim(player, aimYaw, aimPitch)
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		GunnerService.dropRidesFor(player.UserId)
	end)

	-- A respawn hands the rider a fresh character with no weld and no launcher, so the ride is over
	-- in every way except the bookkeeping.
	local function watch(player: Player)
		PlayerConns.track(player, player.CharacterAdded:Connect(function()
			GunnerService.dropRidesFor(player.UserId)
		end))
	end
	for _, p in Players:GetPlayers() do
		watch(p)
	end
	Players.PlayerAdded:Connect(watch)

	-- Nothing else reports the driver's kart going away (match teardown, despawn, leaving training).
	task.spawn(function()
		while true do
			task.wait(1)
			local stale: { number } = {}
			for driverId in rides do
				if not Karts.findByOwner(driverId) then
					table.insert(stale, driverId)
				end
			end
			for _, id in stale do
				GunnerService.dismount(id)
			end
		end
	end)
end

return GunnerService
