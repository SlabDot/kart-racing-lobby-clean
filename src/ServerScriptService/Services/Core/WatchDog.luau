--@title: WatchDog
--[[@description:
	Two lines per player: one when their client finishes loading, one when they leave.

	  [WatchDog] Catalinz9 loaded in 11.2s — profile 1.4s, character 2.1s, screen 11.2s
	  [WatchDog] Catalinz9 left 14:22:07 after 14m22s on the win screen — 2 match(es), 1 finished, loaded in 11.2s

	...and a running tally of the second one, because twenty leave lines scrolling past do not add up
	into an answer by themselves:

	  [WatchDog] departures so far — 14, median 3m10s
	     6  on the win screen      (1.0 races each)
	     4  in the lobby           (1.2 races each)
	     2  while the map loaded   (0.0 races each)

	Log-only. Nothing here is persisted (PlaytimeService owns lifetime Playtime) and nothing gates on
	it. It exists because the two questions worth asking about a session — "was that join slow?" and
	"did they leave before they ever raced?" — needed five services' output read side by side.

	Plain `print`, not Log.print: this is two lines per player per session, and it is worthless if it
	only shows up when somebody remembered to turn verbose logging on.

	The screen timing is the CLIENT's, because the server cannot see a loading screen. It rides the
	Session funnel step ClientInit already reports the moment the overlay is actually gone
	(docs/analytics.md) — a second listener on that remote, not a second remote.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)

local Import = require(script:FindFirstAncestor("Services").Import)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local DataService = Import("DataService")

local WatchDog = {}

-- HOW OFTEN THE TALLY PRINTS. Custom events are not readable on the Creator Hub the way funnels are,
-- and the dashboard is a day behind regardless, so this server answers "where are we losing them"
-- itself. Long enough not to be part of the scroll, short enough to see a change within one session.
local SUMMARY_INTERVAL = 600
local SUMMARY_MIN = 5 -- below this the percentages say more about the sample than the game

local SCREEN_FUNNEL = "Session"
local SCREEN_STEP = "ScreenLifted"
local PROFILE_POLL = 0.25

type Session = {
	joinedAt: number,
	profileAt: number?,
	characterAt: number?,
	screenAt: number?,
	matches: number,
	finished: number,
	reported: boolean,
}

local sessions: { [Player]: Session } = {}

-- Every departure this server has seen, by where it happened. Kept for the life of the server: it is
-- three numbers per bucket and the whole point is the shape ACROSS sessions.
type Departure = { count: number, races: number, durations: { number } }
local departures: { [string]: Departure } = {}
local departureTotal = 0

local function since(s: Session, at: number?): string
	return if at then string.format("%.1fs", at - s.joinedAt) else "never"
end

-- WALL CLOCK, UTC, to the second. The console prefixes its own timestamp, but the Creator Hub's log
-- table resolves only to the minute -- several departures share one cell and their order inside it is
-- gone, which is exactly the detail you want when reading a leave against the match that preceded it.
local function clock24(): string
	return os.date("!%H:%M:%S")
end

-- Minutes and seconds, because a raw "862.4" seconds is a number nobody reads as fourteen minutes.
local function duration(seconds: number): string
	local m = math.floor(seconds / 60)
	return if m > 0 then string.format("%dm%02ds", m, math.floor(seconds % 60))
		else string.format("%.1fs", seconds)
end

-- Reported once, on whichever milestone lands last. A join that never finishes loading is reported by
-- the leave line instead, which is the case actually worth seeing.
local function reportLoaded(player: Player)
	local s = sessions[player]
	if not s or s.reported or not s.screenAt then
		return
	end
	s.reported = true
	print(string.format("[WatchDog] %s loaded in %s — profile %s, character %s, screen %s",
		player.Name, since(s, s.screenAt), since(s, s.profileAt), since(s, s.characterAt),
		since(s, s.screenAt)))
end

local function bind(player: Player)
	local s: Session = { joinedAt = os.clock(), matches = 0, finished = 0, reported = false }
	sessions[player] = s

	task.spawn(function()
		while player.Parent and not s.profileAt do
			if DataService:GetProfile(player) then
				s.profileAt = os.clock()
				return
			end
			task.wait(PROFILE_POLL)
		end
	end)

	if player.Character then
		s.characterAt = os.clock()
	end
	PlayerConns.track(player, player.CharacterAdded:Connect(function()
		s.characterAt = s.characterAt or os.clock()
	end))

	-- Counted off the layer attribute rather than a round hook: the server writes it for every way into
	-- a match (queue, party, rematch, admin), so nothing new has to remember to tell us.
	PlayerConns.track(player, player:GetAttributeChangedSignal(MatchLayer.KART_ATTR):Connect(function()
		if MatchLayer.isMatch(MatchLayer.kartLayer(player)) then
			s.matches += 1
		end
	end))
end

local function release(player: Player)
	local s = sessions[player]
	sessions[player] = nil
	if not s then
		return
	end
	-- WHERE, not just how long. "left after 15.8s" reads the same for somebody who gave up on the boot
	-- screen and somebody who watched a whole race and quit on the podium, and those are opposite
	-- problems. Shared with the SessionEnd dimension so the log and the dashboard cannot disagree about
	-- one departure; it reads live player state rather than any table of Analytics', so it does not
	-- matter which of the two PlayerRemoving handlers runs first.
	local where = if s.screenAt
		then AnalyticsConfig.leavePlaceLabel(Import("Analytics").leavePlace(player))
		else "on the loading screen"
	local stayed = os.clock() - s.joinedAt
	print(string.format("[WatchDog] %s left %s after %s %s — %d match(es), %d finished, loaded in %s",
		player.Name, clock24(), duration(stayed), where, s.matches, s.finished, since(s, s.screenAt)))

	local d = departures[where]
	if not d then
		d = { count = 0, races = 0, durations = {} }
		departures[where] = d
	end
	d.count += 1
	d.races += s.finished
	table.insert(d.durations, stayed)
	departureTotal += 1
end

-- MEDIAN, not mean: one player who idles for an hour drags an average far enough to hide what the
-- other twenty did.
local function median(values: { number }): number
	if #values == 0 then
		return 0
	end
	local sorted = table.clone(values)
	table.sort(sorted)
	local mid = #sorted // 2
	return if #sorted % 2 == 1 then sorted[mid + 1] else (sorted[mid] + sorted[mid + 1]) / 2
end

-- WHERE THIS SERVER IS LOSING PEOPLE, biggest bucket first. Prints nothing until there are enough
-- departures to mean anything -- a first line reading "1 -- 100% on the win screen" is noise that
-- looks like a finding.
function WatchDog.reportDepartures()
	if departureTotal < SUMMARY_MIN then
		return
	end
	local rows: { { where: string, d: Departure } } = {}
	local all: { number } = {}
	for place, d in departures do
		table.insert(rows, { where = place, d = d })
		table.move(d.durations, 1, #d.durations, #all + 1, all)
	end
	table.sort(rows, function(a, b)
		return if a.d.count == b.d.count then a.where < b.where else a.d.count > b.d.count
	end)
	print(string.format("[WatchDog] departures so far (to %s UTC) — %d, median %s",
		clock24(), departureTotal, duration(median(all))))
	for _, row in rows do
		print(string.format("   %3d  %-22s (%.1f races each, median %s)",
			row.d.count, row.where, row.d.races / row.d.count, duration(median(row.d.durations))))
	end
end

-- THE SAME SENTENCE FOR EVERY SURFACE THAT SHOWS IT — the /onboarding roster and the F4 plates.
-- Formatted here rather than at each caller so the plate does not need its own copy of the duration
-- rules, and so the two can never drift into disagreeing about the same session.
function WatchDog.sessionLine(player: Player): string
	local s = sessions[player]
	if not s then
		return "no session"
	end
	return string.format("loaded %s  ·  here %s  ·  %d race(s), %d done",
		since(s, s.screenAt), duration(os.clock() - s.joinedAt), s.matches, s.finished)
end

-- A race the player actually saw the end of, as opposed to one they were placed in. Called by the
-- round when it pays out, so a player who quits on the last lap is not counted as having finished.
function WatchDog.matchFinished(player: Player)
	local s = sessions[player]
	if s then
		s.finished += 1
	end
end

function WatchDog:Init() end

function WatchDog:Start()
	for _, p in Players:GetPlayers() do
		bind(p)
	end
	Players.PlayerAdded:Connect(bind)
	Players.PlayerRemoving:Connect(release)

	-- ...and once more on the way out, so a server that never lived a full interval still says what it
	-- saw. BindToClose gets 30s; this is a handful of prints.
	game:BindToClose(WatchDog.reportDepartures)
	task.spawn(function()
		while true do
			task.wait(SUMMARY_INTERVAL)
			WatchDog.reportDepartures()
		end
	end)

	-- Analytics owns this remote and keeps its own listener; this is a second connection on the same
	-- event, which costs nothing and avoids a remote that would exist only to say the same thing twice.
	Network.OnServerEvent("Telemetry"):Connect(function(player, funnelName, stepName)
		if funnelName ~= SCREEN_FUNNEL or stepName ~= SCREEN_STEP then
			return
		end
		local s = sessions[player]
		if s and not s.screenAt then
			s.screenAt = os.clock()
			reportLoaded(player)
		end
	end)
end

return WatchDog
