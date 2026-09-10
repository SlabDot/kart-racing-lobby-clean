--@title: DuelService
--[[@description:
	Player-to-player 1v1 challenges from the profile card. One player challenges another in the same
	lobby server; on accept both are handed straight to MatchLaunch as a two-team "1v1" party that runs
	in THIS server, with no pad, no queue and no teleport in between.

	Eligibility is re-checked on ACCEPT, not just on send: an invite lives for CHALLENGE_TTL seconds,
	and either side can walk into the garage, a queue ticket or a match in that time.

	Remotes:
		DuelChallengeRequest  (C->S) { targetUserId }
		DuelChallenged        (S->C) { fromUserId, fromName }
		DuelChallengeResponse (C->S) { fromUserId, accept, pressed }
		DuelChallengeResult   (S->C) { state = "sent"|"declined"|"unavailable"|"blocked"|"failed", name }
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local MatchLayer = require(Shared.MatchLayer)
local Zones = require(Shared.Zones)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchService = Import("MatchService")
local MatchLaunch = Import("MatchLaunch")
local MatchmakingService = Import("MatchmakingService")
local LobbyQueueService = Import("LobbyQueueService")

local MODE_ID = "1v1"
local CHALLENGE_TTL = 45

local DuelService = {}

-- pending[targetId] = { [challengerId] = expiresAt }
local pending: { [number]: { [number]: number } } = {}

local function fire(userId: number, remote: string, payload: any)
	local p = Players:GetPlayerByUserId(userId)
	if p then
		Network:FireClient(remote, p, payload)
	end
end

-- Free to be dropped into a match right now: standing in the lobby world, not already committed to
-- one through a pad, the Play menu or an arena they're driving in.
local function isFree(player: Player?): boolean
	if not player then
		return false
	end
	local zone = player:GetAttribute(Zones.ATTR)
	if type(zone) == "string" and not Zones.isLobbySide(zone) then
		return false
	end
	local matchId = player:GetAttribute("MatchId")
	if MatchLayer.isMatch(matchId) then
		return false
	end
	if MatchmakingService.HasTicket(player.UserId) then
		return false
	end
	-- On a reserved server whose match is still being assembled everyone here is already spoken for.
	if MatchService:HostedMatchPending() then
		return false
	end
	-- Mid-onboarding, on EITHER side of the challenge: this gate is asked about the challenger and the
	-- target, so a stranger cannot pull a first-timer out of the beats they are being walked through
	-- any more than the first-timer can walk out of them.
	if Import("LobbyGuideService").holdingRace(player) then
		return false
	end
	-- Standing in a pad queue counts as committed too: Zones.isLobbySide is true for Zone.Queue, so
	-- without this a duel could be accepted out from under a station that is already counting down.
	return not LobbyQueueService.IsCommitted(player.UserId)
end

local function onChallenge(player: Player, payload: any)
	if type(payload) ~= "table" or typeof(payload.targetUserId) ~= "number" then
		return
	end
	local targetId = math.floor(payload.targetUserId)
	if targetId == player.UserId then
		return
	end
	local target = Players:GetPlayerByUserId(targetId)
	-- Turned 1v1s off in Settings: refused here, so the target never sees the popup at all. The
	-- attribute is stamped by SettingsService from their saved prefs, not sent by anyone's client.
	if target and target:GetAttribute("DuelsBlocked") then
		fire(player.UserId, "DuelChallengeResult", { state = "blocked", name = target.DisplayName })
		return
	end
	if not (target and isFree(target) and isFree(player)) then
		fire(player.UserId, "DuelChallengeResult", { state = "unavailable", name = target and target.DisplayName })
		return
	end

	pending[targetId] = pending[targetId] or {}
	pending[targetId][player.UserId] = os.clock() + CHALLENGE_TTL
	fire(targetId, "DuelChallenged", { fromUserId = player.UserId, fromName = player.DisplayName })
	fire(player.UserId, "DuelChallengeResult", { state = "sent", name = target.DisplayName })
end

local function onResponse(player: Player, payload: any)
	if type(payload) ~= "table" or typeof(payload.fromUserId) ~= "number" then
		return
	end
	local fromId = math.floor(payload.fromUserId)
	local bucket = pending[player.UserId]
	local expires = bucket and bucket[fromId]
	if bucket then
		bucket[fromId] = nil
	end
	if not expires or os.clock() > expires then
		return
	end

	local challenger = Players:GetPlayerByUserId(fromId)
	if payload.accept ~= true then
		if payload.pressed == true then
			fire(fromId, "DuelChallengeResult", { state = "declined", name = player.DisplayName })
		end
		return
	end
	if not (challenger and isFree(challenger) and isFree(player)) then
		fire(player.UserId, "DuelChallengeResult", { state = "unavailable", name = challenger and challenger.DisplayName })
		fire(fromId, "DuelChallengeResult", { state = "unavailable", name = player.DisplayName })
		return
	end

	-- Both sides are dropped from every other pending challenge: they're about to be in a match, and
	-- an accept landing a second later would try to launch them out of it.
	pending[player.UserId] = nil
	pending[fromId] = nil

	MatchLaunch.start({
		players = { challenger, player },
		teams = { { fromId }, { player.UserId } },
		modeId = MODE_ID,
		teamSize = 1,
		-- Never a reserved server: a 1v1 is two people who found each other HERE, and teleporting them
		-- out costs both a loading screen and empties the lobby they were standing in.
		runHere = true,
	}, function(ok, reason)
		if ok then
			return
		end
		warn(`[DuelService] 1v1 launch failed ({tostring(reason)})`)
		fire(fromId, "DuelChallengeResult", { state = "failed" })
		fire(player.UserId, "DuelChallengeResult", { state = "failed" })
	end)
end

function DuelService:Init()
	Network.getRemoteEvent("DuelChallengeRequest")
	Network.getRemoteEvent("DuelChallenged")
	Network.getRemoteEvent("DuelChallengeResponse")
	Network.getRemoteEvent("DuelChallengeResult")
end

function DuelService:Start()
	-- Per second, and lower than the party invite's: this one puts a popup on someone else's screen
	-- AND can yank them out of the lobby, so spamming it costs the target more than it costs the sender.
	local challengeLimit = RateLimit.New(1)
	local responseLimit = RateLimit.New(4)
	Network.OnServerEvent("DuelChallengeRequest"):Connect(function(player, payload)
		if challengeLimit:CheckRate(player) then
			onChallenge(player, payload)
		end
	end)
	Network.OnServerEvent("DuelChallengeResponse"):Connect(function(player, payload)
		if responseLimit:CheckRate(player) then
			onResponse(player, payload)
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		pending[player.UserId] = nil
		for _, bucket in pending do
			bucket[player.UserId] = nil
		end
	end)
end

return DuelService
