--@title: RematchService
--[[@description:
	The win screen's "play again" vote. One session per live match, opened by MatchManager with the
	roster it launched. Each human member votes, and once the old match has finished tearing down the
	people who accepted go again — same mode, same sides, same AI fill, a full fresh cycle (map vote,
	loadout, race).

	A decline is a DROP, not a veto. Whoever hasn't accepted by then just isn't in the next match and
	stays in the lobby, exactly like someone who quit; requiring everyone meant one idle player killed
	the button for a whole lobby. So the vote resolves three ways:
	  * two sides survive  -> relaunch with them (a 2v2 whose pair declined becomes a clean 1v1)
	  * one side survives  -> nobody to race, so they go on the QUEUE for the same mode as a group and
	                          land in the hub with the searching banner up (the 1v1 case: neither queue
	                          path adds bots, so a lone accepter can never restart anything)
	  * nobody accepted    -> everyone to the lobby, silently

	A match nobody accepted then gets ONE more offer, in the lobby: the roster is standing in the hub
	together anyway, so LobbyHUD.Replay carries the same vote for 45s and relaunches once everyone
	still there has pressed it. It closes the moment fewer than two of them remain.

	Deliberately NOT a re-queue. A rematch is "these people, again", and the pad stations run modes
	(1v1v1) that the Play menu's MatchModes list has no row for, so a trip back through the queues
	could not express half the matches this server runs. Relaunching also sidesteps the queue's
	own gate: a player still holds MatchId all through PostRace, which is exactly when the button
	is on screen, so a join request fired from there is rejected before it reaches a queue.

	Remotes:
		RematchVote   (C->S)  { want: boolean }
		RematchStatus (S->C)  { active, count, total, mine, lobby }  -- active=false ends the session
		                      lobby=true is the post-match LobbyHUD.Replay offer, not the win screen
		                      on the closing packet, the accepters also get
		                      outcome = "relaunch" | "requeue" (what their press turned into)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local MatchLayer = require(Shared.MatchLayer)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchLog = Import("MatchLog")
local BotFill = require(script.Parent.BotFill)

local RematchService = {}

-- Let the old match's teardown finish landing everyone in the lobby before the next one grabs them:
-- teardown pivots players home off a deferred thread, and spawning them onto a fresh grid inside that
-- beat puts the kart where the pivot is about to be.
local RELAUNCH_DELAY = 2

-- THE SAME OFFER, MOVED TO THE LOBBY. A match nobody accepted on the win screen leaves its roster
-- standing in the hub together, so the button follows them there (LobbyHUD.Replay) for a window.
-- Long enough to walk back and read it; short enough that a reserved server's idle return -- which
-- waits on `pending` -- is not held open by a lobby that has stopped caring.
local LOBBY_WINDOW = 45
local LOBBY_POLL = 2

type Session = {
	id: string,
	userIds: { number },
	modeId: string?,
	teamSize: number?,
	teams: { { number } },
	bots: number?,
	botTeamIds: { string }?,
	votes: { [number]: boolean },
	lobby: boolean?, -- the post-match lobby offer rather than the win screen's
	deadline: number?,
}

-- Matches whose rematch was accepted and is on its way (the RELAUNCH_DELAY window plus the launch
-- itself). Read by MatchHost, which otherwise cannot tell "nobody wanted one" from "the next one
-- has not started" and holds a finished server open for the whole idle window either way.
local relaunching: { [string]: boolean } = {}
local sessions: { [string]: Session } = {}
local sessionOf: { [number]: string } = {} -- userId -> matchId, so a vote needs no client-supplied id

local function isHere(userId: number): Player?
	local p = Players:GetPlayerByUserId(userId)
	return if p and p.Parent == Players then p else nil
end

-- Nothing else has claimed this player since they voted. Lazy requires: both of these reach
-- MatchLaunch -> MatchManager -> here.
local function claimable(player: Player): boolean
	local matchId = player:GetAttribute("MatchId")
	if MatchLayer.isMatch(matchId) then
		return false
	end
	if Import("MatchmakingService").HasTicket(player.UserId) then
		return false
	end
	return not Import("LobbyQueueService").IsCommitted(player.UserId)
end

-- Everyone the vote is waiting on: the launched roster minus whoever has since left. Recomputed
-- rather than stored, so a quitter lowers the bar instead of stranding the players still watching
-- the screen on a total they can never reach.
local function present(session: Session): { Player }
	local out: { Player } = {}
	for _, uid in session.userIds do
		local p = isHere(uid)
		-- In the lobby window a member who has since queued or taken another match is GONE from the
		-- count, not a press the rest of the party waits on.
		if p and (not session.lobby or claimable(p)) then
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
		lobby = session.lobby == true,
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

-- Who is actually coming back, and the sides they take. A decline is a DROP, not a veto: whoever has
-- not accepted by the time the match tears down simply isn't in the next one, exactly like someone
-- who quit. Requiring everyone made one idle player enough to kill the button for a whole lobby.
-- Teams are the ones they just played minus everyone missing; a side emptied that way is dropped
-- rather than sent in short, which is what turns a 2v2 whose pair declined into a clean 1v1.
local function accepted(session: Session): ({ Player }, { { number } })
	local players: { Player } = {}
	local voted: { [number]: boolean } = {}
	for _, p in present(session) do
		-- An accepter is loose in the lobby for the relaunch delay, holding no MatchId and no ticket,
		-- so nothing stops them queueing or accepting a duel in the meantime. Whatever claimed them
		-- first keeps them; the rematch goes on without them.
		if session.votes[p.UserId] and claimable(p) then
			table.insert(players, p)
			voted[p.UserId] = true
		end
	end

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
	return players, teams
end

-- A race needs opposition: two surviving sides, or AI fill to be the other one. Neither queue path
-- adds bots (MatchmakingService wants `teamSize * teamCount` humans, the pads hand their team
-- straight to MatchLaunch), so `bots` is 0 for every match a player can actually reach — which makes
-- the one accepter of a 1v1 the case this rules out, and the reason for the queue fallback below.
local function viable(session: Session, teams: { { number } }): boolean
	return #teams >= 2 or (session.bots or 0) > 0
end

local function relaunch(session: Session, players: { Player }, teams: { { number } })
	-- Lazy: MatchLaunch -> MatchManager -> here, so requiring it at the top is a require cycle.
	local MatchLaunch = Import("MatchLaunch")

	-- The AI fill is re-shaped around whoever ACCEPTED rather than replayed: a 3v3 that two humans
	-- declined out of would otherwise come back as one player against five bots. Same cap as the queue
	-- fill (MatchmakingConfig.MaxBotsPerHuman), and the sides are pinned because a survivor keeps the
	-- team they raced on.
	local teamSize = session.teamSize or #players
	local bots, botTeamIds = session.bots, session.botTeamIds
	if (session.bots or 0) > 0 then
		local sizes: { number } = {}
		for _, side in teams do
			table.insert(sizes, #side)
		end
		-- The shape the session RAN, which the surviving sides alone no longer describe: a side that
		-- lost every human is gone from `teams` but its bots still name it.
		local sides = #teams
		for _, tag in (session.botTeamIds or {}) do
			sides = math.max(sides, tonumber(string.match(tag, "%d+")) or 0)
		end
		local shape = BotFill.shape(sizes, sides, teamSize, true)
		if shape then
			teamSize = shape.teamSize
			botTeamIds = BotFill.teamIds(shape, function(i)
				return if teams[i] then #teams[i] else 0
			end)
			bots = #botTeamIds
			MatchLog.event(session.id, "rematch → %s with %d bot(s)", BotFill.label(shape), bots)
		end
	end

	MatchLog.event(session.id, "rematch → relaunching with %d player(s)", #players)
	for _, p in players do
		Import("Analytics").funnel(p, "Match", "Requeued")
	end
	MatchLaunch.start({
		players = players,
		teams = teams,
		-- The REAL mode, not a "rematch" label: it is what the next session requeues on if that one
		-- fails to fill, and it lands in Analytics as the match's mode either way.
		modeId = session.modeId,
		teamSize = teamSize,
		bots = if bots and bots > 0 then bots else nil,
		botTeamIds = if bots and bots > 0 then botTeamIds else nil,
		runHere = true, -- stays where the players are unless the bot fill reaches TravelAtBots
	}, function(ok, reason)
		if not ok then
			warn(string.format("[RematchService] rematch of %s failed for %d player(s): %s",
				session.id, #players, tostring(reason)))
		end
	end)
end

-- Accepted a rematch that can't form. Their press meant "again", so hand them to the queue for the
-- same mode as one group rather than dropping them in the lobby with nothing: they land in the hub
-- with the searching banner up, cancelable like any other queue.
local function requeue(session: Session, players: { Player }): boolean
	local MatchmakingService = Import("MatchmakingService")
	local modeId = session.modeId
	if type(modeId) ~= "string" then
		return false
	end
	local ok = MatchmakingService.EnqueueGroup(players, modeId, "lobby")
	if ok then
		for _, p in players do
			Import("Analytics").funnel(p, "Match", "Requeued")
		end
	end
	MatchLog.event(session.id, "rematch → %d player(s) requeued for %s (%s)",
		#players, modeId, if ok then "queued" else "not queueable")
	return ok
end

local function finishLobby(session: Session, coming: { [number]: boolean }?)
	if sessions[session.id] ~= session then
		return
	end
	sessions[session.id] = nil
	for _, uid in session.userIds do
		if sessionOf[uid] == session.id then
			sessionOf[uid] = nil
		end
	end
	-- Straight off the roster, not through present(): someone who queued out of the window is filtered
	-- from the count but still has the button on their screen waiting to be told it is over.
	for _, uid in session.userIds do
		local p = isHere(uid)
		if p then
			Network:FireClient("RematchStatus", p, {
				active = false,
				lobby = true,
				outcome = if coming and coming[uid] then "relaunch" else nil,
			})
		end
	end
end

-- The lobby offer settles only when EVERYONE still standing has pressed it. There is no teardown beat
-- to resolve it at the way the win screen has, and going on the first two accepters would drop the
-- pair still reaching for the button.
local function startLobby(session: Session): boolean
	local players, teams = accepted(session)
	if #players < 2 or not viable(session, teams) then
		return false
	end
	local coming: { [number]: boolean } = {}
	for _, p in players do
		coming[p.UserId] = true
	end
	finishLobby(session, coming)
	relaunching[session.id] = true
	relaunch(session, players, teams)
	relaunching[session.id] = nil
	return true
end

local function watchLobby(session: Session)
	task.spawn(function()
		local shown = #present(session)
		while sessions[session.id] == session do
			task.wait(LOBBY_POLL)
			if sessions[session.id] ~= session then
				return
			end
			local count, total = tally(session)
			-- A party of one has nothing to replay, so the button goes rather than sitting at 1/1.
			if total < 2 or os.clock() >= (session.deadline or 0) then
				finishLobby(session, nil)
				return
			end
			if count == total then
				startLobby(session)
				return
			end
			-- A leaver lowers the total on everyone else's button, and nothing else in the window
			-- notices them going: a vote already broadcasts itself.
			if total ~= shown then
				shown = total
				broadcast(session)
			end
		end
	end)
end

-- Nobody took the win screen's offer and the match is gone: the roster is about to be standing in the
-- lobby together, so make the same offer there. Opened a beat late so teardown has landed everyone and
-- `claimable` reads their lobby state rather than the match they are still being pivoted out of.
local function openLobby(old: Session)
	task.delay(RELAUNCH_DELAY, function()
		if sessions[old.id] then
			return
		end
		local session: Session = {
			id = old.id,
			userIds = old.userIds,
			modeId = old.modeId,
			teamSize = old.teamSize,
			teams = old.teams,
			bots = old.bots,
			botTeamIds = old.botTeamIds,
			votes = {},
			lobby = true,
			deadline = os.clock() + LOBBY_WINDOW,
		}
		local here = present(session)
		if #here < 2 then
			return
		end
		local roster: { number } = {}
		for _, p in here do
			table.insert(roster, p.UserId)
			sessionOf[p.UserId] = session.id
		end
		session.userIds = roster
		sessions[session.id] = session
		broadcast(session)
		watchLobby(session)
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

-- Step 13 belongs to the moment the offer REACHES the player, which is the win screen -- not `open`,
-- which runs at launch. Logged there it landed before steps 5-12, and Roblox auto-completes earlier
-- steps, so every queued match reported 100% conversion through RaceFinish. Called from Match's phase
-- chokepoint on PostRace; a match with no session (the tutorial) offers nothing and logs nothing.
function RematchService.offer(matchId: string)
	local session = sessions[matchId]
	if not session then
		return
	end
	for _, uid in session.userIds do
		local player = isHere(uid)
		if player then
			Import("Analytics").funnel(player, "Match", "RematchOffered")
		end
	end
end

-- One player walking off the win screen (Leave). Same effect a quitter has — the bar drops by one —
-- except they are still in the server, so `present` would keep counting them and hold everyone else
-- on a total they can never reach.
function RematchService.drop(player: Player)
	local matchId = sessionOf[player.UserId]
	local session = matchId and sessions[matchId]
	if not session then
		return
	end
	local index = table.find(session.userIds, player.UserId)
	if not index then
		return
	end
	table.remove(session.userIds, index)
	session.votes[player.UserId] = nil
	sessionOf[player.UserId] = nil
	Network:FireClient("RematchStatus", player, { active = false })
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

	local players, teams = accepted(session)
	local going = if #players > 0 then (if viable(session, teams) then "relaunch" else "requeue") else nil

	-- `outcome` is only ever sent to the players it happened to: everyone else is on their way to the
	-- lobby and has nothing to be told.
	local coming: { [number]: boolean } = {}
	for _, p in players do
		coming[p.UserId] = true
	end
	for _, p in present(session) do
		Network:FireClient("RematchStatus", p, { active = false, outcome = if coming[p.UserId] then going else nil })
	end

	if not going then
		openLobby(session)
		return
	end
	relaunching[matchId] = true
	task.delay(RELAUNCH_DELAY, function()
		-- Re-decided rather than reusing the roster above: someone can quit inside this window, and a
		-- 1v1 that lost half of itself has to fall through to the queue instead of launching a race
		-- with one car on the grid.
		local goingPlayers, goingTeams = accepted(session)
		if #goingPlayers > 0 then
			if viable(session, goingTeams) then
				relaunch(session, goingPlayers, goingTeams)
			else
				requeue(session, goingPlayers)
			end
		end
		relaunching[matchId] = nil
	end)
end

-- Is a rematch actually coming? True from the moment a finished match is found to have takers
-- until the race they asked for has been launched or requeued.
function RematchService.pending(): boolean
	if next(relaunching) ~= nil then
		return true
	end
	for _, session in sessions do
		if session.lobby then
			return true
		end
	end
	return false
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
	if session.lobby then
		local count, total = tally(session)
		if total >= 2 and count == total then
			startLobby(session)
		end
	end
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
