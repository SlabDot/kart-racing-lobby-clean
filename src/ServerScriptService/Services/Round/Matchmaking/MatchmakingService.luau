--@title: MatchmakingService
--[[@description:
	Menu-driven matchmaking (the Play menu's queues), parallel to the pad-based LobbyQueueService.
	A player picks a mode (1v1/2v2/…) and a channel and the client fires MatchmakeRequest:

		Lobby  — play right here, as a layer on the shared lobby map (no teleport).
		Global — cross-server for real: the group stands in this server's queue AND in the shared one
		         (GlobalQueue), so it can be matched with players in other lobby servers, and the match
		         it forms runs on a reserved server nobody was already on. Falls back to a Lobby start
		         when nothing travels (MatchesTravel off, or Studio) so it's testable.

	The channel is the only difference between them here: both hand the formed party to MatchLaunch,
	which owns the destination decision, the TeleportData and the reserve/teleport itself.

	Parties (PartyService) queue as ONE group, and the ticket belongs to the party rather than to
	whoever pressed: only the LEADER can join or leave a queue, the whole roster has to be free to come
	along, and the party only fits a mode whose teamSize can seat all of it (an oversized group would be
	dealt across both sides of its own match). Each player holds at most one ticket. Status flows back
	per player over MatchmakeStatus.

	BOT FILL: a queue that can't find humans doesn't wait forever. Once the longest-waiting group
	passes MatchmakingConfig.BotFillSeconds, everyone still queued starts NOW with AI racers in the
	empty seats (see docs/bots.md) — a 2v2 on a quiet server is a race, not a spinner.

	ONBOARDING: a player's first MatchmakingConfig.OnboardingMatches presses of Play don't wait at all.
	The group is forced onto the global channel and its bot-fill deadline is OnboardingBotFillSeconds
	(0 = now), so a newcomer's first races form instantly on their own reserved server against a field
	rolled to their rating rather than in front of an empty queue counter.

	Public per-player attributes (every client reads them, SearchPlateController draws them):
		QueueMode / QueueCount / QueueNeeded -- nil unless the player holds a ticket.

	Remotes:
		MatchmakeRequest (C->S)  { action = "join"|"leave", modeId, channel = "lobby"|"global" }
		MatchmakeStatus  (S->C)  { inQueue, modeId, channel, count, needed, state, botFillAt }
		                         -- state: "searching" | "starting" | "left" | "error"
		                         --   | "leader" (+name)               not yours to join/leave
		                         --   | "member" (+name, why)          a member can't come along
		                         --   | "party"  (+partySize,teamSize) too many of you for this mode
		                         --   | "ranked" (+name, why)         that member hasn't unlocked ranked
		                         -- botFillAt: server time the bot fill fires, so the client can run
		                         --   the countdown off one number instead of a status per second.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local MatchLayer = require(Shared.MatchLayer)
local MatchModes = require(Config.MatchModes)
local RankConfig = require(Config.RankConfig)
local MatchmakingConfig = require(Config.MatchmakingConfig)
local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchService = Import("MatchService")
local MatchLaunch = Import("MatchLaunch")
local BotFill = require(script.Parent.BotFill)
local GlobalQueue = require(script.Parent.GlobalQueue)
local SkillBand = require(script.Parent.SkillBand)
local PartyService = Import("PartyService")
local DataService = Import("DataService")
local Analytics = Import("Analytics")

local MatchmakingService = {}

-- `since` is when this group joined (workspace:GetServerTimeNow), which is what the bot-fill deadline
-- is measured from — the wait a player actually feels, not the wait since the queue last changed.
type Group = {
	members: { number },
	since: number,
	-- Seconds this group waits before it is filled with bots, and whether it is one of the onboarding
	-- groups above. Per GROUP rather than global because the two kinds queue side by side: a newcomer
	-- starting now must not drag a veteran's 30s wait forward with them, and vice versa.
	fillAfter: number,
	onboarding: boolean?,
	-- What the skill band rates this group at (SkillBand): the ranked tier, or a step of account level
	-- outside it. nil is unrated and races anybody.
	rating: number?,
	-- This group's row in the CROSS-SERVER queue (GlobalQueue), when it is on the global channel and
	-- a reserved destination is armed. nil on every other queue, and on all of them when the shared
	-- queue is unreachable — the local queue below is the whole of matchmaking again in that case.
	-- `dropped` is set the moment the group leaves this queue by any route, because publishing yields
	-- and the group can be launched while its own row is still being written.
	globalId: string?,
	dropped: boolean?,
}
type Ticket = { channel: string, modeId: string }

-- queues[channel.."|"..modeId] = ordered groups (parties or solos); ticket[userId] = one ticket.
local queues: { [string]: { Group } } = {}
local ticket: { [number]: Ticket } = {}
-- WHEN EACH PLAYER PRESSED PLAY, for the launch line only. A queue that sits for a minute and then
-- launches something is indistinguishable in the log from one that launched at once, and "how long was
-- I waiting" is the first question every report about matchmaking asks.
local queuedSince: { [number]: number } = {}
-- Queue keys already told once that their bot fill can form nothing; cleared by a fill that works.
local warnedNoFill: { [string]: boolean } = {}

-- The searching plate every OTHER client draws over a queued player's head reads these three, and
-- they are the whole of that channel -- MatchmakeStatus stays private to the player it is about.
local MODE_ATTR, COUNT_ATTR, NEEDED_ATTR = "QueueMode", "QueueCount", "QueueNeeded"

local function stamp(userId: number, modeId: string?, count: number?, needed: number?)
	local player = Players:GetPlayerByUserId(userId)
	if not player then
		return
	end
	player:SetAttribute(MODE_ATTR, modeId)
	player:SetAttribute(COUNT_ATTR, count)
	player:SetAttribute(NEEDED_ATTR, needed)
end

-- Every write to `ticket` goes through here so the public attributes can never outlive the ticket: a
-- plate left up over someone already racing is worse than no plate at all. The headcount lands a beat
-- later, from broadcastQueue.
local function setTicket(userId: number, t: Ticket?)
	ticket[userId] = t
	stamp(userId, t and t.modeId)
end

local function keyOf(channel: string, modeId: string): string
	return channel .. "|" .. modeId
end

local function queueFor(channel: string, modeId: string): { Group }
	local k = keyOf(channel, modeId)
	local q = queues[k]
	if not q then
		q = {}
		queues[k] = q
	end
	return q
end

local function playerCount(groups: { Group }): number
	local n = 0
	for _, g in groups do
		n += #g.members
	end
	return n
end

-- THE SHARED QUEUE, in three calls. A group on the global channel stands in both queues at once: the
-- local one, which can still form a match out of the people in this server without anyone travelling,
-- and the cross-server one, which is the only way it ever meets a stranger. Whichever forms first
-- takes the group out of the other.
--
-- Publishing yields, so the group can be launched, filled or cancelled before the row exists. `dropped`
-- is the answer: whoever took the group sets it, and a row that finishes writing into a dropped group
-- is released immediately rather than left for another server to match against a player who is already
-- racing.
-- Forward-declared: the handler is the tail of a launch and reads half this module, so it is defined
-- at the bottom — but the publish that arms it happens up here.
local onGlobalClaim: GlobalQueue.Claimed

local function publishGlobal(g: Group, channel: string, modeId: string)
	if channel ~= "global" or g.dropped then
		return
	end
	-- A group that waits for nothing is never published: its bot fill would land while the write was
	-- still in flight, and the row it left behind is a window for another server to build a match
	-- around players already racing.
	--
	-- NOR AN ONBOARDING GROUP while onboarding races stay here. Being claimed cross-server is a
	-- teleport, and the whole reason OnboardingRunsHere is on is that a brand-new player should not be
	-- bounced through a loading screen for each of their first races -- they have just come back from
	-- one. Their short wait is a beat before the AI grid, not an invitation to another server.
	if g.fillAfter == 0 or (g.onboarding == true and MatchmakingConfig.OnboardingRunsHere) then
		return
	end
	task.spawn(function()
		local id = GlobalQueue.publish(modeId, g.members, g.since, g.rating, g.fillAfter, onGlobalClaim)
		if not id then
			return
		end
		if g.dropped then
			GlobalQueue.release(id)
		else
			g.globalId = id
		end
	end)
end

-- Take the group off the shared queue on the way out of the local one. Fire-and-forget: every caller
-- is mid-launch and none of them can do anything useful with the answer.
local function dropGlobal(g: Group)
	g.dropped = true
	local id = g.globalId
	g.globalId = nil
	if id then
		task.spawn(GlobalQueue.release, id)
	end
end

-- The same, but waiting for the answer: false means the row was already CLAIMED and this group is in
-- a cross-server match that is forming right now. Only the bot fill asks, because it is the one path
-- that would otherwise start a second race for the same players.
local function dropGlobalAndWait(g: Group): boolean
	g.dropped = true
	local id = g.globalId
	g.globalId = nil
	if not id then
		return true
	end
	return GlobalQueue.release(id)
end

local function fireStatus(userId: number, payload: { [string]: any })
	local p = Players:GetPlayerByUserId(userId)
	if p then
		Network:FireClient("MatchmakeStatus", p, payload)
	end
end

-- When this queue gives up on finding humans and fills with bots, as an absolute server time. nil =
-- never (bot fill switched off, or nobody is waiting). Sent to the client so it can run the countdown
-- itself off one number instead of us pushing a status every second.
local function botFillAt(q: { Group }): number?
	local soonest: number? = nil
	for _, g in q do
		if g.fillAfter >= 0 then
			local at = g.since + g.fillAfter
			if not soonest or at < soonest then
				soonest = at
			end
		end
	end
	return soonest
end

-- How long a group of these players waits before the queue gives up on humans. Negative = never.
-- Onboarding wins when the WHOLE roster is inside its window: one member who has raced before is a
-- player the newcomer can be matched with, which is better than anything this can hand them.
-- `ranked` waits on its own LADDER (RankConfig.BotFill), read off `rating` -- the tier of the group's
-- best member -- so the higher the rank the longer the queue holds out for a person. It skips the
-- onboarding path outright: onboarding's whole point is a match that starts NOW against AI, which on
-- the ladder is a bot grid paying real trophies to anyone with a fresh profile.
local function fillDelayFor(roster: { number }, ranked: boolean?, modeId: string?, rating: number?)
	: (number, boolean)
	if ranked then
		-- An unread rating is the bottom of the ladder, not the top: a profile nobody could read should
		-- get a race, not the longest wait on the board.
		local wait = RankConfig.botFillFor(rating or 1)
		return (if wait > 0 then wait else -1), false
	end
	if MatchmakingConfig.OnboardingMatches > 0 then
		local allNew = true
		for _, uid in roster do
			local p = Players:GetPlayerByUserId(uid)
			local played = if p then tonumber(DataService:Get(p, "MatchmadeRaces")) or 0 else math.huge
			if played >= MatchmakingConfig.OnboardingMatches then
				allNew = false
				break
			end
		end
		if allNew then
			return math.max(MatchmakingConfig.OnboardingBotFillSeconds, 0), true
		end
	end
	return MatchmakingConfig.MenuWaitFor(modeId), false
end

-- The head count that actually starts this mode: its full grid, or the smaller number of humans
-- MatchmakingConfig.EarlyLaunchHumans is willing to launch with bots behind them. It is also the
-- number the queue banner counts towards -- a bar that fills to 12 while the match forms at 8 is
-- lying about the wait.
local function launchAt(mode: MatchModes.Mode): number
	local seats = MatchModes.needed(mode)
	local early = MatchmakingConfig.EarlyLaunchFor(mode.id, seats)
	return if early > 0 then early else seats
end

local function broadcastQueue(channel: string, modeId: string)
	local mode = MatchModes.byId(modeId)
	if not mode then
		return
	end
	local q = queueFor(channel, modeId)
	local count = playerCount(q)
	local needed = launchAt(mode)
	local fillAt = botFillAt(q)
	for _, g in q do
		for _, uid in g.members do
			stamp(uid, modeId, count, needed)
			fireStatus(uid, {
				inQueue = true,
				modeId = modeId,
				channel = channel,
				count = count,
				needed = needed,
				state = "searching",
				botFillAt = fillAt,
			})
		end
	end
end

-- Remove the group that holds `userId` from its queue. Returns the displaced member ids (all of
-- them have their ticket cleared) so the caller can re-handle / notify them.
local function removeGroupOf(userId: number): ({ number }, Ticket?)
	local t = ticket[userId]
	if not t then
		return {}, nil
	end
	local q = queues[keyOf(t.channel, t.modeId)]
	if not q then
		setTicket(userId, nil)
		return { userId }, t
	end
	for i, g in q do
		if table.find(g.members, userId) then
			table.remove(q, i)
			dropGlobal(g)
			for _, uid in g.members do
				setTicket(uid, nil)
			end
			return table.clone(g.members), t
		end
	end
	setTicket(userId, nil)
	return { userId }, t
end

-- Read by LobbyQueueService: a menu ticket takes the player off the physical pads, so nobody can be
-- committed to two matchmaking flows at once (they'd be launched into two matches).
function MatchmakingService.HasTicket(userId: number): boolean
	return ticket[userId] ~= nil
end

-- Why this player can't be put in a queue, or nil if they can. A REASON rather than a boolean because
-- a party member blocking the whole group has to be named to the person who pressed Play.
local function queueBlock(player: Player): string?
	if player:GetAttribute("InTraining") == true then
		return "training"
	end
	-- ONBOARDING OWNS THEM UNTIL THE LAST BEAT. Lazy Import, like the ones below: this is a service
	-- that loads well after us. holdingRace, not holding -- the guide's final beat is pressing PLAY,
	-- so the gate has to be open by the time it points at that button, or it would refuse the very
	-- thing it is asking for.
	if Import("LobbyGuideService").holdingRace(player) then
		return "tutorial"
	end
	local matchId = player:GetAttribute("MatchId")
	if MatchLayer.isMatch(matchId) then
		return "match"
	end
	-- Arrived on a reserved server whose match has not begun: they are in it, MatchId is simply not
	-- stamped yet. Same reason, so the party member's client already has the words for it.
	if MatchService:HostedMatchPending() then
		return "match"
	end
	-- Lazy: LobbyQueueService requires us for HasTicket, so a top-level require is a cycle.
	-- A pad party is handed to MatchLaunch before the match stamps MatchId, and in that window
	-- MatchId alone says they're free — which is how one player ends up in two launches.
	if Import("LobbyQueueService").IsCommitted(player.UserId) then
		return "pad"
	end
	return nil
end

-- Ranked wants an account level (RankConfig.Unlock). Read off the profile, so it answers the same for
-- a party member who never pressed anything as for whoever did.
local function rankedLock(player: Player): string?
	return RankConfig.lockReason(tonumber(DataService:Get(player, "Level")) or 1)
end

-- Whoever on this roster cannot play ranked and why, if anyone. The whole party is checked, not the
-- presser: a group is one entry on the ladder.
local function rankedBlocked(mode: MatchModes.Mode, roster: { number }): (Player?, string?)
	if not RankConfig.isRanked(mode.id) then
		return nil, nil
	end
	for _, uid in roster do
		local p = Players:GetPlayerByUserId(uid)
		local why = if p then rankedLock(p) else nil
		if p and why then
			return p, why
		end
	end
	return nil, nil
end

local function canQueue(player: Player): boolean
	return queueBlock(player) == nil
end

-- A solo player leads their own implicit party of one, so both of these are no-ops until the player
-- is actually in a group.
local function isLeaderOf(player: Player): boolean
	local leaderId = PartyService.GetLeader(player.UserId)
	return leaderId == nil or leaderId == player.UserId
end

local function leaderNameFor(player: Player): string?
	local leaderId = PartyService.GetLeader(player.UserId)
	local leader = if leaderId then Players:GetPlayerByUserId(leaderId) else nil
	return if leader then leader.DisplayName else nil
end

local function playersFrom(userIds: { number }): { Player }
	local out: { Player } = {}
	for _, uid in userIds do
		local p = Players:GetPlayerByUserId(uid)
		if p then
			table.insert(out, p)
		end
	end
	return out
end

local function notifyStarting(party: { number }, mode: MatchModes.Mode, channel: string)
	for _, uid in party do
		fireStatus(uid, { inQueue = false, modeId = mode.id, channel = channel, state = "starting" })
	end
end

-- `channel` is the player's CHOICE of who to be matched WITH -- "global" also stands in the shared
-- cross-server queue -- not a promise about where the race runs. A match formed from players already
-- in this server races here on either channel; see runHere below.
-- `teamSize` is the shape actually launched, which a bot fill may have shrunk below the mode's own
-- (BotFill.shape). nil = the mode's.
local function startMatch(party: { number }, teams: { { number } }, mode: MatchModes.Mode, channel: string, botTeamIds: { string }?, onboarding: boolean?, teamSize: number?)
	notifyStarting(party, mode, channel)
	local bots = if botTeamIds then #botTeamIds else 0
	-- THE LAUNCH LINE. One warn per match with everything a report needs: what formed, how long the
	-- longest wait was, and whether the grid can hold a race at all. Every queue path lands here.
	local waited = 0
	local now = workspace:GetServerTimeNow()
	for _, uid in party do
		local since = queuedSince[uid]
		if since then
			waited = math.max(waited, now - since)
		end
		queuedSince[uid] = nil
	end
	-- One line per launch: Log.print, so it is on in Studio and silent for live players (flip
	-- workspace.LogVerbose to get it back on a live server). A grid too thin to race is not routine and
	-- keeps the always-on warn.
	local thin = #party + bots < 2
	local line = string.format("[Matchmaking] LAUNCH %s/%s%s: %d human(s) + %d bot(s) in %d team(s) after"
		.. " %.1fs queued%s", channel, mode.id, if onboarding then " (onboarding)" else "",
		#party, bots, #teams, waited,
		if thin then " — NOTHING TO RACE, this grid will be called off" else "")
	if thin then
		warn(line)
	else
		Log.print(line)
	end
	-- Spends one of this player's onboarding matches. Counted on the LAUNCH rather than on the finish:
	-- the window is about not being made to wait for a queue, and they have stopped waiting here.
	for _, uid in party do
		local p = Players:GetPlayerByUserId(uid)
		if p then
			DataService:Increment(p, "MatchmadeRaces", 1)
			Analytics.funnel(p, "Match", "QueueFull", { teamSize = mode.teamSize })
		end
	end
	-- A ladder race sharing the lobby with everyone else is a result worth doubting, so it is said per
	-- launch rather than once per server -- but only when nobody asked for it. RankedTravels off is a
	-- decision, not config drift, and warning on every launch only teaches people to skim.
	if RankConfig.isRanked(mode.id)
		and MatchmakingConfig.RankedTravels
		and MatchLaunch.destination(false, mode.id) == MatchLaunch.Lobby
	then
		Log.printf("[Matchmaking] RANKED %s is running IN-LOBBY: no ranked place is armed (or this is Studio)",
			mode.id)
	end
	MatchLaunch.start({
		players = playersFrom(party),
		teams = teams,
		modeId = mode.id,
		teamSize = teamSize or mode.teamSize,
		-- Ranked always travels; so does a big bot fill (MatchmakingConfig.TravelAtBots, in MatchLaunch).
		runHere = not RankConfig.isRanked(mode.id),
		bots = if bots > 0 then bots else nil,
		botTeamIds = botTeamIds,
	}, function(ok, reason)
		if ok then
			return
		end
		warn(string.format("[MatchmakingService] %s %s launch failed for %d player(s): %s",
			channel, mode.id, #party, tostring(reason)))
		for _, uid in party do
			fireStatus(uid, { inQueue = false, modeId = mode.id, channel = channel, state = "error" })
		end
	end)
end

-- Lay `groups` out across teamCount teams of teamSize, keeping each group on one team when it
-- fits, splitting only an oversized group across teams.
local function assignTeams(groups: { Group }, teamCount: number, teamSize: number): { { number } }
	local teams: { { number } } = {}
	for _ = 1, teamCount do
		table.insert(teams, {})
	end
	local function placeLoose(uid: number)
		for _, team in teams do
			if #team < teamSize then
				table.insert(team, uid)
				return
			end
		end
	end
	for _, g in groups do
		local placed = false
		for _, team in teams do
			if #team + #g.members <= teamSize then
				for _, uid in g.members do
					table.insert(team, uid)
				end
				placed = true
				break
			end
		end
		if not placed then
			for _, uid in g.members do
				placeLoose(uid)
			end
		end
	end
	return teams
end

-- Pop full matches off the queue while enough players are waiting. Overshoot from the last group
-- pulled is split back into the queue so a match is always exactly `needed` players.
local function tryLaunch(channel: string, modeId: string)
	local mode = MatchModes.byId(modeId)
	if not mode then
		return
	end
	local q = queueFor(channel, modeId)
	local needed = MatchModes.needed(mode)

	while playerCount(q) >= needed do
		-- Oldest anchor first, but EVERY group may anchor: two younger groups that fit each other must not
		-- wait out an off-band head and then lose one of them to a bot fill.
		local now = workspace:GetServerTimeNow()
		local picked: { Group } = {}
		local at: { number } = {}
		local count = 0
		for _, anchor in q do
			local openAfter = SkillBand.openFor(anchor.fillAfter)
			picked, at, count = {}, {}, 0
			for i, g in q do
				if SkillBand.compatible(anchor, g, now, openAfter) then
					table.insert(picked, g)
					table.insert(at, i)
					count += #g.members
					if count >= needed then
						break
					end
				end
			end
			if count >= needed then
				break
			end
		end
		if count < needed then
			break -- enough players waiting, but not enough of them inside one band yet
		end
		for i = #at, 1, -1 do
			table.remove(q, at[i])
		end
		-- Waited on, not fire-and-forget: a row another server already claimed is in a cross-server match,
		-- and launching it here too would race those players twice. The rest go back and the loop re-reads.
		local claimedAway = false
		local kept: { Group } = {}
		for _, g in picked do
			if dropGlobalAndWait(g) then
				table.insert(kept, g)
			else
				claimedAway = true
			end
		end
		if claimedAway then
			for _, g in kept do
				g.dropped = nil
				local pos = #q + 1
				for i, other in q do
					if other.since > g.since then
						pos = i
						break
					end
				end
				table.insert(q, pos, g)
				publishGlobal(g, channel, modeId)
			end
			continue
		end
		-- Split an overshooting final group; push the remainder back to the front.
		if count > needed then
			local last = picked[#picked]
			local keep = #last.members - (count - needed)
			local kept: { number } = {}
			local remainder: { number } = {}
			for i, uid in last.members do
				if i <= keep then
					table.insert(kept, uid)
				else
					table.insert(remainder, uid)
				end
			end
			dropGlobal(last)
			picked[#picked] = { members = kept, since = last.since, fillAfter = last.fillAfter,
				onboarding = last.onboarding, rating = last.rating }
			if #remainder > 0 then
				-- The remainder keeps the ORIGINAL join time: they have been waiting the whole time and
				-- being split off a launching group is not a reason to restart their bot-fill clock. It
				-- is a new group though, so it needs a row of its own — the one it was split out of has
				-- just been dropped.
				local rest: Group = {
					members = remainder,
					since = last.since,
					fillAfter = last.fillAfter,
					onboarding = last.onboarding,
					rating = last.rating,
				}
				table.insert(q, 1, rest)
				publishGlobal(rest, channel, modeId)
			end
		end

		local party: { number } = {}
		for _, g in picked do
			dropGlobal(g)
			for _, uid in g.members do
				table.insert(party, uid)
				setTicket(uid, nil)
			end
		end
		startMatch(party, assignTeams(picked, mode.teamCount, mode.teamSize), mode, channel)
	end
	broadcastQueue(channel, modeId)
end

-- Everyone still waiting on this queue starts NOW, with AI racers in every empty slot. Called when the
-- FIRST group's own deadline passes — a player who queued for a 2v2 on a quiet server gets a race
-- instead of a spinner. Groups that are not ripe yet come along rather than being left behind: what
-- they are handed is the same match with one more human in it, sooner. That is also what puts a
-- veteran into an onboarding group's instant launch, which is the right trade in both directions.
local function fillWithBots(channel: string, modeId: string)
	local mode = MatchModes.byId(modeId)
	if not mode then
		return
	end
	local q = queueFor(channel, modeId)
	if #q == 0 then
		return
	end
	-- Everything waiting, which is fewer than `needed` by definition: tryLaunch already fired if it
	-- wasn't. Cleared from the queue table in place so a group added during the launch isn't dropped.
	local waiting: { Group } = {}
	for _, g in q do
		table.insert(waiting, g)
	end
	table.clear(q)

	-- THE SHARED QUEUE WINS. Each group comes off it first, and one whose row another server has
	-- already claimed is dropped from the fill entirely: it is in a cross-server match with real people
	-- that is forming this instant, and handing it a grid of bots here would race the same players
	-- twice. Its own claim arrives a tick later and launches it. Yields, which is why the queue was
	-- emptied first — a group that joins during the wait is a fresh one, not one of these.
	local picked: { Group } = {}
	for _, g in waiting do
		if dropGlobalAndWait(g) then
			table.insert(picked, g)
		else
			Log.printf("[MatchmakingService] %s %s: a waiting group was claimed cross-server — leaving it"
				.. " out of the bot fill", channel, modeId)
		end
	end
	if #picked == 0 then
		return
	end

	local party: { number } = {}
	local onboarding = false
	for _, g in picked do
		onboarding = onboarding or g.onboarding == true
		for _, uid in g.members do
			table.insert(party, uid)
			setTicket(uid, nil)
		end
	end

	-- THE SHAPE the humans who turned up can actually hold: the fill may never outnumber them
	-- (MatchmakingConfig.MaxBotsPerHuman), so one player who queued 5v5 races a 1v1 rather than nine
	-- bots. Resolved before the teams are dealt, because it decides how many sides there are to deal
	-- into.
	local sizes: { number } = {}
	for _, g in picked do
		table.insert(sizes, #g.members)
	end
	local shape = BotFill.shape(sizes, mode.teamCount, mode.teamSize)
	-- Then a bot for each seat the humans left empty. The tag is the team INDEX, which is what Match
	-- reads sides off (see docs/bots.md) — so a lone player queuing 2v2 gets an opponent on T2, not a
	-- loose bot.
	local teams = if shape then assignTeams(picked, shape.teamCount, shape.teamSize) else {}
	local botTeamIds: { string } = if shape
		then BotFill.teamIds(shape, function(i)
			return if teams[i] then #teams[i] else 0
		end)
		else {}
	if #botTeamIds == 0 then
		-- ONCE PER QUEUE, not once per tick: the groups go back with their original join time, so the
		-- fill deadline is still in the past and this whole path runs again a second later — and each
		-- pass yields on MemoryStore. A fill that can produce nothing is a config answer (a cap of 0, a
		-- mode with no room), so saying it every second only buries it.
		local k = keyOf(channel, modeId)
		if not warnedNoFill[k] then
			warnedNoFill[k] = true
			warn(string.format("[Matchmaking] %s %s bot fill produced NO bots for %d human(s) (shape=%s,"
				.. " MaxBotsPerHuman=%s) — the queue keeps waiting for humans and retries every tick",
				channel, modeId, #party, if shape then BotFill.label(shape) else "none",
				tostring(MatchmakingConfig.MaxBotsPerHuman)))
		end
		-- Nothing to fill (a full lobby that raced the ticker): let the normal path have it back, shared
		-- queue included — these groups are still waiting and must stay visible to the other servers.
		for _, g in picked do
			g.dropped = nil
			table.insert(q, g)
			publishGlobal(g, channel, modeId)
		end
		for _, uid in party do
			setTicket(uid, { channel = channel, modeId = modeId })
		end
		tryLaunch(channel, modeId)
		return
	end

	local formed = shape :: BotFill.Shape
	warnedNoFill[keyOf(channel, modeId)] = nil
	Log.printf("[MatchmakingService] %s %s filling%s — starting as %s with %d human(s) + %d bot(s)",
		channel, modeId, if onboarding then " (onboarding)" else "",
		BotFill.label(formed), #party, #botTeamIds)
	startMatch(party, teams, mode, channel, botTeamIds, onboarding, formed.teamSize)
	broadcastQueue(channel, modeId)
end

-- How often the ticker says a queue is still waiting. Long enough that a busy server's log stays
-- readable, short enough to place a stall in the minute it happened.
local HEARTBEAT = 10
-- How long a group may sit in a queue before the heartbeat is worth a live warn rather than a Log line.
local SLOW_QUEUE = 90

-- One ticker for every queue. Started on the first enqueue and left running: it costs a table scan a
-- second, and stopping/restarting it is a race against the next player pressing Play.
local ticking = false
local function ensureTicker()
	if ticking then
		return
	end
	ticking = true
	task.spawn(function()
		local nextHeartbeat = 0
		while true do
			task.wait(1)
			local now = workspace:GetServerTimeNow()
			-- A QUEUE THAT IS STILL THERE, every HEARTBEAT seconds. The gap between pressing Play and a
			-- match forming is the one stretch of matchmaking that produced no log at all, so a report of
			-- "it hung for a minute" had nothing to read. Silent while nobody is queued.
			if now >= nextHeartbeat then
				nextHeartbeat = now + HEARTBEAT
				for key, q in queues do
					if #q > 0 then
						local modeId = key:match("^.-|(.+)$")
						local mode = modeId and MatchModes.byId(modeId)
						local deadline = botFillAt(q)
						local oldest = 0
						for _, g in q do
							oldest = math.max(oldest, now - g.since)
						end
						-- A QUEUE THAT IS FORMING IS NOT A PROBLEM. Loud only once it has outlasted
						-- SLOW_QUEUE, which is the actual complaint ("it hung"); the rest rides the mute
						-- switch, so a live server reports the stall and not the wait.
						local say = if oldest >= SLOW_QUEUE then warn else Log.print
						local head = q[1]
						local width = SkillBand.widthAt(oldest, SkillBand.openFor(head.fillAfter))
						say(string.format("[Matchmaking] WAITING %s: %d/%d player(s) in %d group(s),"
							.. " longest %.0fs, band %s, %s", key, playerCount(q),
							if mode then launchAt(mode) else 0, #q, oldest,
							if width then string.format("+/-%d around %s", width, tostring(head.rating))
							else "open",
							if deadline then string.format("bot fill in %.0fs", math.max(deadline - now, 0))
							else "no bot fill — humans only"))
					end
				end
			end
			-- A snapshot: the launches below yield, and a queue created meanwhile must not break the walk.
			for key, q in table.clone(queues) do
				local channel, modeId = key:match("^(.-)|(.+)$")
				local fullMode = modeId and MatchModes.byId(modeId)
				-- The band widens with the wait, so a full grid it refused a moment ago may form now.
				if channel and fullMode and playerCount(q) >= MatchModes.needed(fullMode) then
					tryLaunch(channel, modeId)
				end
				local deadline = botFillAt(q)
				local ripe = deadline ~= nil and now >= deadline
				-- ENOUGH HUMANS TO BE A RACE, before the wait is up: a twelve-seat free-for-all that has
				-- gathered eight is a better match than the same eight still watching a spinner for the
				-- minute the last four were never going to arrive in. The rest of the grid is dressed with
				-- bots by the same path the deadline uses.
				if not ripe and #q > 0 then
					local mode = modeId and MatchModes.byId(modeId)
					if mode then
						local early = MatchmakingConfig.EarlyLaunchFor(mode.id, MatchModes.needed(mode))
						local waited = 0
						for _, g in q do
							waited = math.max(waited, now - g.since)
						end
						local lead = if channel == "global" and GlobalQueue.available(mode.id) then GlobalQueue.LEAD else 0
						-- Below a full grid only: a full one that the band holds apart has no seat for a bot.
						ripe = early > 0 and playerCount(q) >= early and playerCount(q) < MatchModes.needed(mode)
							and waited >= MatchmakingConfig.EarlyLaunchAfterSeconds + lead
					end
				end
				if ripe and channel and modeId then
					local ok, err = pcall(fillWithBots, channel, modeId)
					if not ok then
						warn("[MatchmakingService] bot fill failed for " .. key .. ": " .. tostring(err))
					end
				end
			end
		end
	end)
end

-- Put one group on a queue: pull every member out of whatever queue they were in first (`seen` is
-- who is coming along, so nobody in the group is told they were displaced), then insert, ticket and
-- evaluate. Shared by the join request and the rematch fallback below.
local function enqueue(roster: { number }, seen: { [number]: boolean }, channel: string, mode: MatchModes.Mode)
	local rating = SkillBand.ratingFor(roster, mode.id)
	local fillAfter, onboarding = fillDelayFor(roster, RankConfig.isRanked(mode.id), mode.id, rating)
	-- An onboarding group is moved onto its own channel whichever tile was pressed, so it never shares
	-- a queue (or a launch) with players who are waiting for humans. The status broadcast below carries
	-- the channel back, so the client's banner follows it rather than sitting on the one it asked for.
	if onboarding then
		channel = MatchmakingConfig.OnboardingChannel
	end
	local affectedQueues: { [string]: boolean } = {}
	for _, uid in roster do
		if ticket[uid] then
			local displaced, t = removeGroupOf(uid)
			if t then
				affectedQueues[keyOf(t.channel, t.modeId)] = true
			end
			for _, did in displaced do
				if not seen[did] then
					fireStatus(did, { inQueue = false, state = "left" })
				end
			end
		end
	end

	local q = queueFor(channel, mode.id)
	local group: Group = {
		members = roster,
		since = workspace:GetServerTimeNow(),
		fillAfter = fillAfter,
		onboarding = onboarding,
		rating = rating,
	}
	table.insert(q, group)
	-- Onto the cross-server queue as well, where the global channel actually becomes global. A no-op on
	-- the lobby channel and wherever no reserved destination is armed, so nothing below changes shape.
	publishGlobal(group, channel, mode.id)
	for _, uid in roster do
		setTicket(uid, { channel = channel, modeId = mode.id })
		queuedSince[uid] = group.since
		local p = Players:GetPlayerByUserId(uid)
		if p then
			Analytics.queued(p)
		end
	end
	-- The other end of the LAUNCH line: what was asked for, and what the queue promised to do about it
	-- if nobody else turns up. Without the fill deadline printed here, a launch 52s later has no
	-- explanation in the log at all.
	Log.printf("[Matchmaking] QUEUED %s/%s: %d player(s), %d needed, ranked=%s, bot fill %s%s",
		channel, mode.id, #roster, MatchModes.needed(mode), tostring(RankConfig.isRanked(mode.id)),
		if fillAfter >= 0 then string.format("in %.0fs", fillAfter) else "OFF (humans only)",
		if onboarding then " (onboarding)" else "")
	ensureTicker() -- from here the wait is on a clock: bot fill takes over if nobody else shows

	-- Refresh any queues we pulled members out of, then evaluate the one we just joined.
	for ak in affectedQueues do
		local c, m = ak:match("^(.-)|(.+)$")
		if c and m and ak ~= keyOf(channel, mode.id) then
			broadcastQueue(c, m)
		end
	end
	tryLaunch(channel, mode.id)
end

-- A queued group is a SNAPSHOT of the party that pressed the tile, so a roster that changes underneath
-- it would still launch the old lineup — someone who left or was kicked gets pulled into the match
-- anyway. PartyService calls this on every departure: the whole group comes off the queue and re-presses
-- Play, rather than launching a lineup nobody currently agrees on.
function MatchmakingService.DropQueuedGroup(userId: number)
	if not ticket[userId] then
		return
	end
	local displaced, t = removeGroupOf(userId)
	for _, did in displaced do
		fireStatus(did, { inQueue = false, state = "left" })
	end
	if t then
		broadcastQueue(t.channel, t.modeId)
	end
end

-- Queue a group that never pressed a mode tile: the rematch fallback, for the players who accepted a
-- rematch that could not form (a 1v1 where only one of them wants it). An ad-hoc group, NOT a party —
-- they queue together this once and are nothing to each other afterwards. The client raises its own
-- searching banner off the MatchmakeStatus this sends, the same as any party member pulled into a
-- search they didn't start.
function MatchmakingService.EnqueueGroup(players: { Player }, modeId: string, channel: string?): boolean
	if MatchService:HostedMatchPending() then
		return false -- the match this server was reserved for has not been run yet
	end
	-- TUTORIAL ONLY. The dedicated tutorial place hosts first races and nothing else: a queue formed
	-- there would put a player who has just finished the tutorial into an ordinary match on a server
	-- meant for beginners, and keep them off the main lobby where everyone else is. They go home
	-- instead (MatchHost.sendHome) when their race ends.
	if MatchmakingConfig.IsTutorialPlace() then
		Log.printf("[Matchmaking] queue refused: this is the tutorial place (mode %s)", tostring(modeId))
		return false
	end
	local mode = MatchModes.byId(modeId)
	if not mode then
		return false -- not a queueable mode (a pad-only shape, say); the caller just drops it
	end
	if RankConfig.isRankedMode(mode.id) and not RankConfig.Enabled then
		return false -- the ladder is dark; a rematch of it forms nothing
	end
	-- Ranked queues on the global key wherever it came from (a rematch, say), so one ladder mode is
	-- never split across two queues.
	local ch = if channel == "global" or RankConfig.isRanked(mode.id) then "global" else "lobby"
	local roster: { number } = {}
	local seen: { [number]: boolean } = {}
	for _, p in players do
		if p.Parent == Players and canQueue(p) and not seen[p.UserId] then
			seen[p.UserId] = true
			table.insert(roster, p.UserId)
		end
	end
	if #roster == 0 or rankedBlocked(mode, roster) then
		return false
	end
	enqueue(roster, seen, ch, mode)
	return true
end

local function onRequest(player: Player, payload: any)
	if type(payload) ~= "table" then
		return
	end

	if payload.action == "leave" then
		-- The ticket belongs to the party, and the party speaks through its leader. Only refused when
		-- there IS a ticket: plenty of callers fire a speculative leave (the rematch bar does it on the
		-- way out of a match), and answering those with a refusal is a toast about nothing.
		if ticket[player.UserId] and not isLeaderOf(player) then
			fireStatus(player.UserId, { inQueue = true, state = "leader", name = leaderNameFor(player) })
			return
		end
		local displaced, t = removeGroupOf(player.UserId)
		for _, uid in displaced do
			fireStatus(uid, { inQueue = false, state = "left" })
		end
		if t then
			broadcastQueue(t.channel, t.modeId)
		else
			-- Nothing to cancel, but the caller is still owed an answer: the client no longer hides its
			-- banner optimistically, so a silent leave would leave it up over a queue it is not in.
			fireStatus(player.UserId, { inQueue = false, state = "left" })
		end
		return
	end

	if payload.action ~= "join" then
		return
	end
	-- The tutorial place runs first races and nothing else; EnqueueGroup says why at length.
	if MatchmakingConfig.IsTutorialPlace() then
		fireStatus(player.UserId, { inQueue = false, state = "error" })
		return
	end

	local mode = type(payload.modeId) == "string" and MatchModes.byId(payload.modeId) or nil
	-- RANKED ALWAYS TRAVELS. Its channel is not the client's to pick: a ladder race shares a server
	-- with nobody, so it reserves one of its own whatever the request said.
	local channel = if payload.channel == "global" or (mode and RankConfig.isRanked(mode.id))
		then "global"
		else "lobby"
	if not mode then
		fireStatus(player.UserId, { inQueue = false, state = "error" })
		return
	end
	-- A ranked mode while ranked is OFF is refused, not quietly run: isRanked answers no when the
	-- feature is dark, so without this the race would form as an ordinary one that pays no trophies.
	if RankConfig.isRankedMode(mode.id) and not RankConfig.Enabled then
		fireStatus(player.UserId, { inQueue = false, modeId = mode.id, channel = channel, state = "error" })
		return
	end
	if not canQueue(player) then
		fireStatus(player.UserId, { inQueue = false, modeId = mode.id, channel = channel, state = "error" })
		return
	end
	-- Pressing a tile commits the WHOLE roster, so only the leader may press it.
	if not isLeaderOf(player) then
		fireStatus(player.UserId, {
			inQueue = false,
			modeId = mode.id,
			channel = channel,
			state = "leader",
			name = leaderNameFor(player),
		})
		return
	end
	local members = PartyService.GetMembers(player.UserId)
	-- The whole party comes or nobody does. The roster below is FILTERED, so a party of three with one
	-- of them still in a match used to quietly queue the other two and start the race without them.
	for _, uid in members do
		if uid ~= player.UserId then
			local mate = Players:GetPlayerByUserId(uid)
			local why = if mate then queueBlock(mate) else "away"
			if why then
				fireStatus(player.UserId, {
					inQueue = false,
					modeId = mode.id,
					channel = channel,
					state = "member",
					why = why,
					name = mate and mate.DisplayName or nil,
				})
				return
			end
		end
	end

	-- A party queues as ONE group and assignTeams keeps a group on one team only where it FITS — an
	-- oversized one is dealt out by placeLoose, which puts the party on both sides of its own match.
	-- The Play menu refuses these tiles too; this is the authority, since the roster can grow between
	-- the press and the request.
	local locked, lockWhy = rankedBlocked(mode, members)
	if locked then
		fireStatus(player.UserId, {
			inQueue = false,
			modeId = mode.id,
			channel = channel,
			state = "ranked",
			why = lockWhy,
			name = if locked == player then nil else locked.DisplayName,
		})
		return
	end

	local partySize = #members
	if partySize > mode.teamSize then
		fireStatus(player.UserId, {
			inQueue = false,
			modeId = mode.id,
			channel = channel,
			state = "party",
			teamSize = mode.teamSize,
			partySize = partySize,
		})
		return
	end

	-- The whole party queues together. Pull every roster member out of any current queue first
	-- (notifying anyone displaced who isn't coming along), then enqueue the fresh group.
	local roster: { number } = {}
	local seen: { [number]: boolean } = {}
	for _, uid in members do
		local p = Players:GetPlayerByUserId(uid)
		if p and canQueue(p) and not seen[uid] then
			seen[uid] = true
			table.insert(roster, uid)
		end
	end
	if #roster == 0 then
		return
	end

	enqueue(roster, seen, channel, mode)
end

-- A cross-server match has formed and this server holds some of its roster. GlobalQueue has already
-- taken the row; what is left is local — drop the tickets, say it is starting, and teleport the
-- members standing HERE into the code the claim names. Every other server does the same for its own
-- share, and MatchHost holds the far side until the whole roster (claim.expectedUserIds) has landed.
--
-- No in-lobby fallback: MatchLaunch refuses one for a launch with an access code, because a second
-- race here would be a fraction of a grid whose other half is already travelling.
function onGlobalClaim(members, claim)
	local mode = MatchModes.byId(claim.modeId)
	if not mode then
		return
	end
	local here: { Player } = {}
	for _, uid in members do
		if ticket[uid] then
			removeGroupOf(uid)
		end
		local p = Players:GetPlayerByUserId(uid)
		if p and p.Parent == Players then
			table.insert(here, p)
			DataService:Increment(p, "MatchmadeRaces", 1)
			Analytics.funnel(p, "Match", "QueueFull", { teamSize = mode.teamSize })
		end
	end
	if #here == 0 then
		return -- everyone in our share left between the claim and now; the rest of the grid still races
	end
	notifyStarting(members, mode, "global")
	Log.printf("[MatchmakingService] global %s claimed: sending %d of %d player(s)%s",
		claim.modeId, #here, #claim.expectedUserIds,
		if claim.bots then string.format(" (+%d bot(s))", claim.bots) else "")
	MatchLaunch.start({
		players = here,
		teams = claim.teams,
		modeId = claim.modeId,
		teamSize = claim.teamSize,
		accessCode = claim.code,
		expectedUserIds = claim.expectedUserIds,
		-- A cross-server match may also have formed short and been dressed with AI (GlobalQueue.pickShort).
		-- Every publisher carries the same fill in its teleport data; MatchHost takes the plan it lands with.
		bots = claim.bots,
		botTeamIds = claim.botTeamIds,
	}, function(ok, reason)
		if ok then
			return
		end
		warn(string.format("[MatchmakingService] global %s teleport failed for %d player(s): %s",
			claim.modeId, #here, tostring(reason)))
		for _, p in here do
			fireStatus(p.UserId, { inQueue = false, modeId = claim.modeId, channel = "global", state = "error" })
		end
	end)
end

function MatchmakingService:Init()
	Network.getRemoteEvent("MatchmakeRequest")
	Network.getRemoteEvent("MatchmakeStatus")
end

function MatchmakingService:Start()
	-- Every server queues, reserved ones included: the party keeps the server it raced on (MatchHost),
	-- so the Play menu they press afterwards has to answer. The tutorial place is the one that must
	-- not — see EnqueueGroup — and queueBlock refuses anyone while a hosted match is still coming.
	-- Per second. A join/leave rewrites the queue AND broadcasts it to everyone else waiting in it, so
	-- an unthrottled flip-flop is a spam channel into every queued player's client, not just our own
	-- work. Pressing a mode tile is one call; 4 leaves room for a party member being pulled along.
	local requestLimit = RateLimit.New(4)
	Network.OnServerEvent("MatchmakeRequest"):Connect(function(player, payload)
		if requestLimit:CheckRate(player) then
			onRequest(player, payload)
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		local displaced, t = removeGroupOf(player.UserId)
		if t then
			-- The leaver takes their whole party out of the queue with them, so the members still here
			-- have to be told: without this their client sits on "searching" holding no ticket, and
			-- nothing will ever match them again until they leave and re-queue by hand.
			for _, uid in displaced do
				if uid ~= player.UserId then
					fireStatus(uid, { inQueue = false, modeId = t.modeId, channel = t.channel, state = "left" })
				end
			end
			broadcastQueue(t.channel, t.modeId)
		end
		queuedSince[player.UserId] = nil
	end)
end

return MatchmakingService
