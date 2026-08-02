--!strict
--@title: TankCannonService
--[[@description:
	The Tank kart's built-in cannon: a driver sitting in Kart7_Tank presses the fire key and the
	turret puts a rocket downrange, on its own cooldown and independent of the ability slots.

	Server-authoritative in the same shape as GunnerService: the client sends an empty remote, and
	whether a shot happens is decided here from the kart the server spawned. Nothing about the shot
	-- muzzle, target, direction -- is client-supplied; every client re-derives it from replicated
	state off the broadcast.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local MatchLayer = require(Shared.MatchLayer)
local Karts = require(Shared.Abilities.Util.Karts)
local TankCannonConfig = require(ReplicatedStorage.Config.TankCannonConfig)

local TankCannonService = {}

local lastShot: { [number]: number } = {} -- driverId -> os.clock() of their last cannon shot

-- The kart the server spawned is the eligibility test: a player only drives Kart7_Tank if
-- KartShopService let them equip a skin their profile owns.
local function cannonKartOf(player: Player): Model?
	local kart = Karts.findByOwner(player.UserId)
	return if kart and kart.Name == TankCannonConfig.Model then kart else nil
end

-- Same reach as AbilityService's own broadcast, so a shell fired in one arena isn't drawn in another.
local function broadcastShot(driverId: number, kart: Model, aimYaw: number)
	local layer = Karts.layer(kart)
	for _, p in Players:GetPlayers() do
		if MatchLayer.shares(layer, MatchLayer.viewLayer(p)) then
			Network:FireClient(TankCannonConfig.ShotRemote, p, { driverId = driverId, aimYaw = aimYaw })
		end
	end
end

-- The ONE client-supplied value in this whole path, because a camera direction exists only on its
-- own client. Clamped to the turret's own arc, so the worst a forged aim buys is a shot anywhere
-- inside the cone the driver could legitimately have pointed at -- never out of the tank's back.
local YAW_LIMIT = math.rad(TankCannonConfig.YawLimitDeg)
local function sanitizeAim(value: any): number
	if type(value) ~= "number" or value ~= value then
		return 0
	end
	return math.clamp(value, -YAW_LIMIT, YAW_LIMIT)
end

local function onFire(player: Player, aimYaw: any)
	local kart = cannonKartOf(player)
	if not kart then
		return
	end
	local now = os.clock()
	local previous = lastShot[player.UserId]
	if previous and now - previous < TankCannonConfig.Cooldown - TankCannonConfig.CooldownGrace then
		return
	end
	lastShot[player.UserId] = now
	broadcastShot(player.UserId, kart, sanitizeAim(aimYaw))
end

function TankCannonService:Init()
	Network.getRemoteEvent(TankCannonConfig.FireRemote)
	Network.getRemoteEvent(TankCannonConfig.ShotRemote)
end

function TankCannonService:Start()
	local fireLimit = RateLimit.New(TankCannonConfig.FireRate)
	Network.OnServerEvent(TankCannonConfig.FireRemote):Connect(function(player, aimYaw)
		if fireLimit:CheckRate(player) then
			onFire(player, aimYaw)
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		lastShot[player.UserId] = nil
	end)
end

return TankCannonService
