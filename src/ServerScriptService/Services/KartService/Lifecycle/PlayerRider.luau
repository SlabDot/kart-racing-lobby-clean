--!strict
--@title: PlayerRider
--[[@description:
	A human driver's body, drawn by every client instead of replicated -- the same deal bots already
	get (Training/DummyRider + Controllers/Match/BotRiderController). The account's real avatar is
	published ONCE (DummyRider sends it only to the clients that can see it) and the kart carries only
	the Rider* contract, so a foreign match costs a name rather than a rig.

	Behind `Kart_LocalRiders` (workspace attribute), ON unless set false: with it off nothing here runs
	and DriverMount welds the real character in as before.

	Pure helper: no Init/Start. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchLayer = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("MatchLayer"))
local Zones = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Zones"))
local KartPlacement = require(ReplicatedStorage.Scripts.Kart.Util.KartPlacement)

local Import = require(script:FindFirstAncestor("Services").Import)
local DummyRider = Import("DummyRider")
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local PlayerRider = {}

local ENABLED_ATTR = "Kart_LocalRiders"

-- Where a parked kart goes. Same spot the bot skeleton uses (Lifecycle/Spawn): above
-- FallenPartsDestroyHeight and outside every arena slot band.
local PARK_AT = CFrame.new(-150000, 500, -150000)

-- How long Match holds the grid for an avatar still building; past it the racer gets the stand-in.
PlayerRider.AVATAR_WAIT = 8

-- A failed build keeps retrying in the background, and a stand-in rider is swapped out when one lands.
local RETRY_ROUNDS = 5
local RETRY_GAP = 20

-- Players whose real character we took away, so restore() only ever hands one back to someone we
-- took it from -- a player dying mid-race also has no character, and must not be double-loaded.
local stowed: { [Player]: true } = {}

-- Accounts whose avatar is built or being built. Not the folder: a build that is still yielding has
-- published nothing yet, and a second spawn in that window must not start a second one.
local warming: { [number]: boolean } = {}

local standInKarts: { [Player]: Model } = {}
local standInBuilding = false

function PlayerRider.enabled(): boolean
	return workspace:GetAttribute(ENABLED_ATTR) ~= false
end

-- The Wingman route, same as BotIdentity.buildRig: CreateHumanoidModelFromDescription is the only
-- call that returns a JOINTED rig, and every driver clip in this game is R15. Yields twice (the
-- description fetch and the build), which is the whole reason this is warmed at join.
-- Both calls are rate limited, and a refusal used to cost this player their rider for the session.
local WEB_ATTEMPTS = 4

local function webCall<T>(label: string, fn: () -> T): T?
	for attempt = 1, WEB_ATTEMPTS do
		local ok, result = pcall(fn)
		if ok and result then
			return result
		end
		if attempt == WEB_ATTEMPTS then
			warn(string.format("[PlayerRider] %s failed %d times: %s", label, attempt, tostring(result)))
		else
			task.wait(attempt)
		end
	end
	return nil
end

local function jointed(rig: Instance?): boolean
	return rig ~= nil and rig:IsA("Model") and rig:FindFirstChild("HumanoidRootPart") ~= nil
end

local function buildRig(userId: number): Model?
	local desc = webCall("description for " .. userId, function()
		return Players:GetHumanoidDescriptionFromUserId(userId)
	end)
	if not desc then
		return nil
	end
	local built = webCall("rig build for " .. userId, function()
		return Players:CreateHumanoidModelFromDescription(desc, Enum.HumanoidRigType.R15)
	end)
	if jointed(built) then
		return built :: Model
	elseif built then
		(built :: Instance):Destroy()
	end
	return nil
end

-- A default blocky body, built once. Needs no account, so it is the one rig that is always obtainable.
local function buildStandIn()
	if standInBuilding or DummyRider.hasStandIn() then
		return
	end
	standInBuilding = true
	task.spawn(function()
		local built = webCall("stand-in rig", function()
			return Players:CreateHumanoidModelFromDescription(Instance.new("HumanoidDescription"), Enum.HumanoidRigType.R15)
		end)
		if jointed(built) then
			DummyRider.publishStandIn(built :: Model)
		end
		if built then
			(built :: Instance):Destroy()
		end
		standInBuilding = false
	end)
end

-- Synchronous: a spawn cannot wait for buildStandIn, so borrow any authored rig if it has not landed.
local function standIn(): string?
	if DummyRider.hasStandIn() then
		return DummyRider.STAND_IN
	end
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local rigs = assets and assets:FindFirstChild("Rigs")
	for _, d in if rigs then rigs:GetDescendants() else {} do
		if jointed(d) and d:FindFirstChildOfClass("Humanoid") then
			return DummyRider.publishStandIn(d :: Model)
		end
	end
	return nil
end

local function swapIn(player: Player)
	local kart = standInKarts[player]
	standInKarts[player] = nil
	if kart and kart.Parent and kart:GetAttribute(KartPlacement.RIDER_ATTR) == DummyRider.STAND_IN then
		kart:SetAttribute(KartPlacement.RIDER_ATTR, DummyRider.avatarName(player.UserId))
	end
end

-- Build + publish this account's avatar off the caller's thread. Idempotent, and cheap after the
-- first call: DummyRider's folder is the cache.
function PlayerRider.warm(player: Player)
	if not PlayerRider.enabled() then
		return
	end
	buildStandIn()
	local userId = player.UserId
	if userId <= 0 or warming[userId] then
		return
	end
	if DummyRider.isPublished(userId) then
		return
	end
	warming[userId] = true
	task.spawn(function()
		for round = 1, RETRY_ROUNDS do
			local rig = buildRig(userId)
			if rig then
				DummyRider.publishAvatar(rig, userId)
				rig:Destroy() -- publish clones; the source is ours to drop
				swapIn(player)
				break
			end
			if round == RETRY_ROUNDS or player.Parent ~= Players then
				warn(`[PlayerRider] {player.Name} ({userId}): no avatar after {round} rounds, keeps the stand-in`)
				break
			end
			task.wait(RETRY_GAP)
		end
		if workspace:GetAttribute("Kart_AvatarLog") == true then
			print(string.format("[PlayerRider] %s (%d): %s", player.Name, userId,
				if DummyRider.isPublished(userId) then "avatar published" else "NO avatar -- stand-in"))
		end
		warming[userId] = nil
	end)
end

--- Yields until this player's avatar is published, its build gives up, or AVATAR_WAIT runs out.
function PlayerRider.awaitAvatar(player: Player)
	local deadline = os.clock() + PlayerRider.AVATAR_WAIT
	while warming[player.UserId] and not DummyRider.isPublished(player.UserId) and os.clock() < deadline do
		task.wait(0.25)
	end
end

--- Will this player's rider be DRAWN when their kart spawns? Asked before the kart exists, by callers
--- deciding whether the real body is still needed. Wrong in the optimistic direction strands a racer
--- with no body AND no seat weld, so it asks for a rig that actually exists.
function PlayerRider.canDraw(player: Player): boolean
	return PlayerRider.enabled() and (DummyRider.isPublished(player.UserId) or standIn() ~= nil)
end

-- Stamp the kart so every client seats this player itself: their avatar, else the stand-in until it
-- lands. False only when no rig exists at all, and the caller mounts the real character instead.
function PlayerRider.seat(kart: Model, kartId: string, player: Player): boolean
	if not PlayerRider.enabled() then
		return false
	end
	if DummyRider.isPublished(player.UserId) then
		standInKarts[player] = nil
		DummyRider.seat(kart, kartId, nil, nil, nil, player.UserId)
		return true
	end
	PlayerRider.warm(player)
	local body = standIn()
	if not body then
		warn(`[PlayerRider] {player.Name}: no avatar and no stand-in rig, welding the real character`)
		return false
	end
	standInKarts[player] = kart
	DummyRider.seatAvatar(kart, body)
	return true
end

-- "Is this kart's driver DRAWN rather than welded?" Read off the kart, not the flag, so a mixed grid
-- answers per kart. The seat watchdog asks: a drawn rider has no seat weld by design, and striking on
-- its absence resets the player.
function PlayerRider.isDrawn(kart: Model?): boolean
	return KartPlacement.isDrawn(kart)
end

-- Take the real character off the map. Only ever called once seat() has stamped the kart, so what
-- the player sees in the seat is the drawn rig. The character is the ONLY thing holding a player
-- kart inside the arena's streaming region -- DriverMount welds it to the seat, so parking the kart
-- would drag a replicated body 150k studs out with it. Removing it is what makes park() possible.
function PlayerRider.stow(player: Player): boolean
	local character = player.Character
	if not character then
		return false
	end
	stowed[player] = true
	player.Character = nil
	character:Destroy()
	return true
end

-- Hand it back. Called from destroyKart, the one choke point every exit funnels through: lobby
-- returns, deaths, kart swaps, match teardown. A no-op for anyone we never stowed.
function PlayerRider.restore(player: Player)
	if not stowed[player] then
		return
	end
	stowed[player] = nil
	if player.Parent == Players and not player.Character then
		-- Guarded: `Parent == Players` is still true THROUGHOUT PlayerRemoving, so a leaver reaches here
		-- and LoadCharacter throws "player not in world" -- which would otherwise abort whatever exit
		-- path called us. The leave route drops the stow record first (Main's PlayerRemoving) so this
		-- normally never runs for a leaver at all; this is the belt.
		local ok, err = pcall(function()
			player:LoadCharacter()
		end)
		if not ok then
			warn(`[PlayerRider] LoadCharacter refused for {player.Name}: {err}`)
		end
	end
end

-- The payoff. With no character welded in, a player kart is what a thin bot kart already is: Lua
-- state plus a pose broadcast, whose server part exists for cast filters and the octree rather than
-- for placement. Parked, it leaves every co-located match's streaming region, so a spectator stops
-- receiving foreign karts at all. Match layers only -- a free-roam or training kart is seen by
-- distance, and parking one would hide it from everybody.
function PlayerRider.park(kart: Model)
	if not PlayerRider.isDrawn(kart) then
		return
	end
	local layer = kart:GetAttribute(MatchLayer.KART_ATTR)
	if typeof(layer) == "string" and MatchLayer.isMatch(layer) then
		kart:PivotTo(PARK_AT)
	end
end

-- BELT AND BRACES for the one failure that cannot be walked off: a player back in the lobby with no
-- body. destroyKart covers every ORDERLY exit, but it is a kart teardown -- and the thing that must
-- be true is about the PLAYER, not their kart. MatchId clearing is what "left the match" actually
-- means, and the server writes it for every route out (race end, abandon, teleport, admin), so this
-- catches a despawn that never ran as well as one that ran too early.
--
-- restore() is a no-op for anyone we did not stow, so this is free for everyone else.
function PlayerRider.watch(player: Player)
	PlayerConns.track(player, player:GetAttributeChangedSignal(MatchLayer.KART_ATTR):Connect(function()
		if not MatchLayer.isMatch(MatchLayer.kartLayer(player)) then
			PlayerRider.restore(player)
		end
	end))
	PlayerConns.track(player, player:GetAttributeChangedSignal(Zones.ATTR):Connect(function()
		if player:GetAttribute(Zones.ATTR) == Zones.Zone.Lobby then
			PlayerRider.restore(player)
		end
	end))
end

function PlayerRider.release(player: Player)
	local userId = player.UserId
	warming[userId] = nil
	stowed[player] = nil
	standInKarts[player] = nil
	DummyRider.unpublish(userId)
end

return PlayerRider
