--!strict
--@title: PlayerRider
--[[@description:
	A human driver's body, drawn by every client instead of replicated -- the same deal bots already
	get (Training/DummyRider + Controllers/Match/BotRiderController). The account's real avatar is
	published ONCE into ReplicatedStorage.BotRigs and the kart carries only the Rider* contract, so a
	foreign match costs a name rather than a rig.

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

-- Players whose real character we took away, so restore() only ever hands one back to someone we
-- took it from -- a player dying mid-race also has no character, and must not be double-loaded.
local stowed: { [Player]: true } = {}

-- Accounts whose avatar is built or being built. Not the folder: a build that is still yielding has
-- published nothing yet, and a second spawn in that window must not start a second one.
local warming: { [number]: boolean } = {}

function PlayerRider.enabled(): boolean
	return workspace:GetAttribute(ENABLED_ATTR) ~= false
end

-- The Wingman route, same as BotIdentity.buildRig: CreateHumanoidModelFromDescription is the only
-- call that returns a JOINTED rig, and every driver clip in this game is R15. Yields twice (the
-- description fetch and the build), which is the whole reason this is warmed at join.
-- Both calls are rate limited, and a refusal used to cost this player their rider for the session.
local WEB_ATTEMPTS = 3

local function webCall<T>(label: string, fn: () -> T): T?
	for attempt = 1, WEB_ATTEMPTS do
		local ok, result = pcall(fn)
		if ok and result then
			return result
		end
		if attempt == WEB_ATTEMPTS then
			warn(string.format("[PlayerRider] %s failed %d times: %s", label, attempt, tostring(result)))
		else
			task.wait(0.4 * attempt)
		end
	end
	return nil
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
	if built and built:IsA("Model") and built:FindFirstChild("HumanoidRootPart") then
		return built
	elseif built then
		(built :: Instance):Destroy()
	end
	return nil
end

-- Build + publish this account's avatar off the caller's thread. Idempotent, and cheap after the
-- first call: DummyRider's folder is the cache.
function PlayerRider.warm(player: Player)
	if not PlayerRider.enabled() then
		return
	end
	local userId = player.UserId
	if userId <= 0 or warming[userId] then
		return
	end
	if DummyRider.isPublished(userId) then
		return
	end
	warming[userId] = true
	task.spawn(function()
		local rig = buildRig(userId)
		if rig then
			DummyRider.publishAvatar(rig, userId)
			rig:Destroy() -- publish clones; the source is ours to drop
		end
		if workspace:GetAttribute("Kart_AvatarLog") == true then
			print(string.format("[PlayerRider] %s (%d): %s", player.Name, userId,
				if rig then "avatar published" else "NO avatar -- falls back to the real character"))
		end
		-- Cleared either way. A failed fetch (offline, rate-limited) leaves nothing published and
		-- PlayerRider.seat falls through to the real character, which is the pre-flag behaviour.
		warming[userId] = nil
	end)
end

--- Will this player's rider be DRAWN when their kart spawns? Asked before the kart exists, by callers
--- deciding whether the real body is still needed (Match claims its members a whole vote + selection
--- before the grid). Answering wrong in the optimistic direction strands a racer with no body AND no
--- seat weld, so this is the published avatar, not just the flag.
function PlayerRider.canDraw(player: Player): boolean
	return PlayerRider.enabled() and player.UserId > 0 and DummyRider.isPublished(player.UserId)
end

-- Stamp the kart so every client seats this player itself. False = not ours to draw (flag off, or the
-- avatar never published), and the caller should mount the real character instead.
function PlayerRider.seat(kart: Model, kartId: string, player: Player): boolean
	if not PlayerRider.enabled() then
		return false
	end
	if not DummyRider.isPublished(player.UserId) then
		PlayerRider.warm(player) -- next spawn gets it; this one wears the real body
		return false
	end
	DummyRider.seat(kart, kartId, nil, nil, nil, player.UserId)
	return true
end

-- "Is this kart's driver DRAWN rather than welded?" Read off the kart, not the flag, so a mixed grid
-- (an avatar that never published falls back to the real body) answers per kart. The seat watchdog
-- asks: a drawn rider has no seat weld by design, and striking on its absence resets the player.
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
	DummyRider.unpublish(userId)
end

return PlayerRider
