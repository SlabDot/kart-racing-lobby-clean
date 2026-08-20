--@title: WatchDog
--[[@description:
	Two lines per player: one when their client finishes loading, one when they leave.

	  [WatchDog] Catalinz9 loaded in 11.2s — profile 1.4s, character 2.1s, screen 11.2s
	  [WatchDog] Catalinz9 left after 14m22s — 2 match(es), 1 finished, loaded in 11.2s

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
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")

local WatchDog = {}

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

local function since(s: Session, at: number?): string
	return if at then string.format("%.1fs", at - s.joinedAt) else "never"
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
	player.CharacterAdded:Connect(function()
		s.characterAt = s.characterAt or os.clock()
	end)

	-- Counted off the layer attribute rather than a round hook: the server writes it for every way into
	-- a match (queue, party, rematch, admin), so nothing new has to remember to tell us.
	player:GetAttributeChangedSignal(MatchLayer.KART_ATTR):Connect(function()
		if MatchLayer.isMatch(MatchLayer.kartLayer(player)) then
			s.matches += 1
		end
	end)
end

local function release(player: Player)
	local s = sessions[player]
	sessions[player] = nil
	if not s then
		return
	end
	print(string.format("[WatchDog] %s left after %s — %d match(es), %d finished, loaded in %s",
		player.Name, duration(os.clock() - s.joinedAt), s.matches, s.finished, since(s, s.screenAt)))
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
