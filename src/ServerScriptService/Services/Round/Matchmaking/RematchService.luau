--@title: RematchService
--[[@description:
	The win screen's "play again" vote. One session per live match, opened by MatchManager with the
	roster it launched: each human member votes, and when every one of them still in the server has,
	the same match — same mode, same teams, same AI fill — is relaunched once the old one has
	finished tearing down.

	Deliberately NOT a re-queue. A rematch is "these people, again", and the pad stations run modes
	(1v1v1) that the Play menu's MatchModes list has no row for, so a trip back through the queues
	could not express half the matches this server runs. Relaunching also sidesteps the queue's
	own gate: a player still holds MatchId all through PostRace, which is exactly when the button
	is on screen, so a join request fired from there is rejected before it reaches a queue.

	Remotes:
		RematchVote   (C->S)  { want: boolean }
		RematchStatus (S->C)  { active, count, total, mine }  -- active=false ends the session
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchLog = Import("MatchLog")

local RematchService = {}

-- Let the old match's teardown finish landing everyone in the lobby before the next one grabs them:
-- teardown pivots players home off a deferred thread, and spawning them onto a fresh grid inside that
-- beat puts the kart where the pivot is about to be.
local RELAUNCH_DELAY = 2

type Session = {
	id: string,
	userIds: { number },
	modeId: string?,
	teamSize: number?,
	teams: { { number } },
	bots: number?,
	botTeamIds: { string }?,
	votes: { [number]: boolean },
}

local sessions: { [string]: Session } = {}
local sessionOf: { [number]: string } = {} -- userId -> matchId, so a vote needs no client-supplied id

local function isHere(userId: number): Player?
	local p = Players:GetPlayerByUserId(userId)
	return if p and p.Parent == Players then p else nil
end

-- Everyone the vote is waiting on: the launched roster minus whoever has since left. Recomputed
-- rather than stored, so a quitter lowers the bar instead of stranding the players still watching
-- the screen on a total they can never reach.
local function present(session: Session): { Player }
	local out: { Player } = {}
	for _, uid in session.userIds do
		local p = isHere(uid)
		if p then
			table.insert(out, p)
		end
	end
	return out
end

local function tally(session: Session): (number, number)
	local here = present(session)
	local count = 0
	for _, p in here do
		if session.votes[p.UserId] then
			count += 1
		end
	end
	return count, #here
end

local function sendStatus(session: Session, p: Player, count: number, total: number)
	Network:FireClient("RematchStatus", p, {
		active = true,
		count = count,
		total = total,
		mine = session.votes[p.UserId] == true,
	})
end

local function broadcast(session: Session)
	local count, total = tally(session)
	for _, p in present(session) do
		sendStatus(session, p, count, total)
	end
end

-- Tell ONE player what their vote really is. The client flips its button optimistically so the press
-- answers on the frame it happened, which is a lie the moment a press does not land — and a player
-- whose button reads "not voted" while the server has them down as voted gets pulled into a rematch
-- they think they declined.
local function resync(player: Player)
	local matchId = sessionOf[player.UserId]
	local session = matchId and sessions[matchId]
	if not session then
		return
	end
	local count, total = tally(session)
	sendStatus(session, player, count, total)
end

-- Everyone still here wants it. A lone survivor counts: a solo match against AI fill is a match, and
-- refusing to restart it would make the button dead for exactly the player with nobody to wait on.
local function unanimous(session: Session): boolean
	local count, total = tally(session)
	return total > 0 and count == total
end

local function relaunch(session: Session)
	-- Lazy: MatchLaunch -> MatchManager -> here, so requiring it at the top is a require cycle.
	local MatchLaunch = Import("MatchLaunch")

	local players: { Player } = {}
	local voted: { [number]: boolean } = {}
	for _, p in present(session) do
		if session.votes[p.UserId] then
			table.insert(players, p)
			voted[p.UserId] = true
		end
	end
	if #players == 0 then
		return
	end

	-- Keep the sides they just played. A team emptied by leavers is dropped rather than sent in short,
	-- which is what turns a 2v2 whose pair quit into a clean 1v1.
	local teams: { { number } } = {}
	for _, team in session.teams do
		local kept: { number } = {}
		for _, uid in team do
			if voted[uid] then
				table.insert(kept, uid)
			end
		end
		if #kept > 0 then
			table.insert(teams, kept)
		end
	end

	MatchLog.event(session.id, "rematch → relaunching with %d player(s)", #players)
	MatchLaunch.start({
		players = players,
		teams = teams,
		modeId = session.modeId or "rematch",
		teamSize = session.teamSize or #players,
		bots = session.bots,
		botTeamIds = session.botTeamIds,
		runHere = true, -- these matches ran as lobby arenas; a rematch stays where the players are
	}, function(ok, reason)
		if not ok then
			warn(string.format("[RematchService] rematch of %s failed for %d player(s): %s",
				session.id, #players, tostring(reason)))
		end
	end)
end

-- Called by MatchManager as it starts a match, with the party it launched.
function RematchService.open(matchId: string, players: { Player }, opts: {
	modeId: string?,
	teamSize: number?,
	teams: { { number } },
	bots: number?,
	botTeamIds: { string }?,
})
	local userIds: { number } = {}
	for _, p in players do
		table.insert(userIds, p.UserId)
		sessionOf[p.UserId] = matchId
	end
	local session: Session = {
		id = matchId,
		userIds = userIds,
		modeId = opts.modeId,
		teamSize = opts.teamSize,
		teams = opts.teams,
		bots = opts.bots,
		botTeamIds = opts.botTeamIds,
		votes = {},
	}
	sessions[matchId] = session
	-- Sent at launch, not at the win screen: the client has to know a session exists (and how many it
	-- is waiting on) before it draws the button, or it falls back to the "nothing to replay" variant —
	-- which is the static "Rematch 0/1" that showed up in every mode.
	broadcast(session)
end

-- Called by MatchManager once the match has fully torn down (MatchId cleared, arena slot freed).
function RematchService.close(matchId: string)
	local session = sessions[matchId]
	if not session then
		return
	end
	sessions[matchId] = nil
	for _, uid in session.userIds do
		if sessionOf[uid] == matchId then
			sessionOf[uid] = nil
		end
	end
	for _, p in present(session) do
		Network:FireClient("RematchStatus", p, { active = false })
	end
	if unanimous(session) then
		task.delay(RELAUNCH_DELAY, function()
			relaunch(session)
		end)
	end
end

local function onVote(player: Player, payload: any)
	local matchId = sessionOf[player.UserId]
	local session = matchId and sessions[matchId]
	if not session then
		return
	end
	local want = type(payload) == "table" and payload.want == true
	if (session.votes[player.UserId] == true) == want then
		resync(player) -- already agreed here but not on their screen, or we would not have been asked
		return
	end
	session.votes[player.UserId] = if want then true else nil
	broadcast(session)
end

function RematchService:Init()
	Network.getRemoteEvent("RematchVote")
	Network.getRemoteEvent("RematchStatus")
end

function RematchService:Start()
	-- 2/s: the button is a toggle a player can drum on, and every accepted press writes to every
	-- other member's screen.
	local voteLimit = RateLimit.New(2)
	Network.OnServerEvent("RematchVote"):Connect(function(player, payload)
		if voteLimit:CheckRate(player) then
			onVote(player, payload)
		else
			resync(player) -- a press we drop must not leave their button stuck on the opposite state
		end
	end)

	-- A leaver lowers `total` for everyone still watching, and can be the press the vote was waiting
	-- on — so the survivors have to be told, not left reading a stale count.
	Players.PlayerRemoving:Connect(function(player)
		local matchId = sessionOf[player.UserId]
		local session = matchId and sessions[matchId]
		sessionOf[player.UserId] = nil
		if not session then
			return
		end
		-- Dropped from the roster, NOT left to present() to filter out: PlayerRemoving fires while the
		-- player is still parented to Players, so a filter still counts them here and `total` would
		-- never fall — the survivors would sit forever on a number only the quitter could complete.
		local i = table.find(session.userIds, player.UserId)
		if i then
			table.remove(session.userIds, i)
		end
		session.votes[player.UserId] = nil
		broadcast(session)
	end)
end

return RematchService
