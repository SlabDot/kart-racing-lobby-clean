--!strict
--@title: EventPromptController
--[[@description:
	Raises Roblox's RSVP prompt for the next upcoming experience event, in the lobby only, at most
	once a session. Rules and numbers: docs/event-prompts.md + Config/EventPromptConfig.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SocialService = game:GetService("SocialService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local Log = require(Shared:WaitForChild("Log"))
local Config = ReplicatedStorage:WaitForChild("Config")
local EventPromptConfig = require(Config:WaitForChild("EventPromptConfig"))
local LobbyGuideConfig = require(Config:WaitForChild("LobbyGuideConfig"))

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local SharedUI = Controllers:WaitForChild("Shared")
local BootState = require(SharedUI:WaitForChild("BootState"))
local InputMode = require(SharedUI:WaitForChild("InputMode"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local PlayerState = require(SharedUI:WaitForChild("PlayerState"))
local Transitions = require(SharedUI:WaitForChild("Transitions"))

local EventPromptController = {}

local player = Players.LocalPlayer

local sessionStart = os.clock()
local asksThisSession = 0
local prompting = false
local pendingReason: string?
local pendingIgnoresGap = false
local trainingSince: number?
local cache: { list: { any }, at: number }?

-- The Idled door re-fires every ~30s, so a verdict that cannot change until the event list refetches
-- would otherwise print forever.
local said: { [string]: true } = {}

local function sayOnce(key: string, fmt: string, ...: any)
	if said[key] then
		return
	end
	said[key] = true
	Log.printf(fmt, ...)
end

local function armed(): boolean
	return EventPromptConfig.Enabled
		and (EventPromptConfig.PromptOnTouch or not InputMode.isTouchDevice())
end

-- The refusing rule, or nil. A string so the log says which one; there are seven.
local function blocked(): string?
	if not BootState.isReady() then
		return "booting"
	elseif os.clock() - sessionStart < EventPromptConfig.MinSessionSeconds then
		return "too-early"
	elseif asksThisSession >= EventPromptConfig.MaxPerSession then
		return "session-cap"
	elseif not PlayerState.isLobby() then
		return "not-lobby"
	elseif PlayerState.isGarage() then
		return "garage"
	elseif MenuManager.anyOpen() then
		return "menu-open"
	elseif player:GetAttribute("InTutorial") == true or player:GetAttribute(LobbyGuideConfig.ATTR) ~= nil then
		return "onboarding"
	end
	return nil
end

local function stamp(when: any): string
	if type(when) ~= "table" then
		return "?"
	end
	return string.format("%04d-%02d-%02d %02d:%02d",
		when.Year or 0, when.Month or 0, when.Day or 0, when.Hour or 0, when.Minute or 0)
end

local function events(): { any }
	local hit = cache
	if hit and os.clock() - hit.at < EventPromptConfig.CacheSeconds then
		return hit.list
	end
	local ok, result = pcall(function()
		return SocialService:GetUpcomingExperienceEventsAsync()
	end)
	-- An experience with no events answers the same way a client without the API does; neither is
	-- worth a warning.
	if not ok or type(result) ~= "table" then
		Log.printf("[EventPrompt] fetch found nothing (%s)", tostring(result))
		result = {}
	end
	cache = { list = result :: { any }, at = os.clock() }
	said = {}
	Log.printf("[EventPrompt] fetched %d event(s)", #(result :: { any }))
	for _, event in result :: { any } do
		Log.printf("[EventPrompt]   %s | %s | starts %s | started=%s ended=%s | rsvp=%s",
			tostring(event.Id), tostring(event.Title), stamp(event.StartTime),
			tostring(event.HasStarted), tostring(event.HasEnded), tostring(event.UserRsvpStatus))
	end
	return result :: { any }
end

local function nextEvent(ignoreGap: boolean?): any?
	local records = DataController:Get(EventPromptConfig.ProfileField)
	local races = tonumber(DataController:Get("Races")) or 0
	for _, event in events() do
		local id = event.Id
		local record = if type(records) == "table" then records[id] else nil
		local asks = if type(record) == "table" then tonumber(record.n) or 0 else 0
		local skip: string?
		if type(id) ~= "string" then
			skip = "no id"
		elseif event.HasEnded then
			skip = "ended"
		elseif event.UserRsvpStatus ~= Enum.RsvpStatus.None then
			skip = "already answered: " .. tostring(event.UserRsvpStatus)
		elseif not EventPromptConfig.canAsk(record, races, ignoreGap) then
			skip = if asks >= EventPromptConfig.MaxAsksPerEvent
				then string.format("refused %d times, done asking", asks)
				else string.format("%d race(s) since the last ask, needs %d",
					races - (tonumber((record :: any).races) or 0), EventPromptConfig.RacesBetween)
		end
		if not skip then
			return event
		end
		sayOnce("skip:" .. tostring(id) .. skip, "[EventPrompt] skipping %s: %s", tostring(id), skip)
	end
	return nil
end

local function attempt(reason: string, ignoreGap: boolean?)
	if prompting or not armed() then
		return
	end
	local why = blocked()
	if why then
		sayOnce("held:" .. reason .. why, "[EventPrompt] %s ask held: %s", reason, why)
		return
	end
	prompting = true
	task.spawn(function()
		local event = nextEvent(ignoreGap)
		-- Re-tested after the fetch yields: a player who queued meanwhile must not be handed a prompt
		-- on the grid.
		local late = blocked()
		if not event then
			sayOnce("nothing:" .. reason, "[EventPrompt] %s ask spent on nothing: no event to raise", reason)
		elseif late then
			Log.printf("[EventPrompt] %s ask dropped during the fetch: %s", reason, late)
		else
			asksThisSession += 1
			-- Recorded BEFORE the prompt, which stays open as long as they leave it there: an ask
			-- nobody answers still has to count.
			Network:FireServer(EventPromptConfig.Remote, event.Id)
			Log.printf("[EventPrompt] ASKING after %s | %s (%s) | ask %d/%d this session",
				reason, tostring(event.Title), tostring(event.Id),
				asksThisSession, EventPromptConfig.MaxPerSession)
			local ok, status = pcall(function()
				return SocialService:PromptRsvpToEventAsync(event.Id)
			end)
			cache = nil -- their answer is part of the list this keys off
			Log.printf("[EventPrompt] %s: %s", if ok then "answered" else "prompt failed", tostring(status))
		end
		prompting = false
	end)
end

-- A win and the end of the tutorial both land somewhere the prompt may not appear, so they arm the
-- ask and the next quiet lobby moment spends it. Kept until it is actually taken.
local function spend()
	local reason = pendingReason
	if not reason then
		return
	end
	local why = blocked()
	if why then
		Log.printf("[EventPrompt] %s ask still waiting: %s", reason, why)
		return
	end
	pendingReason = nil
	local gap = pendingIgnoresGap
	pendingIgnoresGap = false
	attempt(reason, gap)
end

-- `ignoreGap` marks a door that is not a race (training, idle): there is nothing to count, so the
-- race pace stands down and only the per-event and per-session ceilings hold it.
local function arm(reason: string, delay: number, ignoreGap: boolean?)
	if pendingReason then
		Log.printf("[EventPrompt] %s ignored, %s already armed", reason, pendingReason)
		return
	end
	pendingReason = reason
	pendingIgnoresGap = ignoreGap == true
	Log.printf("[EventPrompt] armed by %s, spending in %ds", reason, delay)
	task.delay(delay, spend)
end

-- One line for "why has it not asked me yet", printed on join and reachable from the console:
-- require(...EventPromptController).report()
function EventPromptController.report(): string
	local line = string.format(
		"[EventPrompt] %s | touch=%s | asks %d/%d | pending=%s | since join %.0fs (min %d) | gate: %s",
		if EventPromptConfig.Enabled then "on" else "OFF",
		tostring(InputMode.isTouchDevice()), asksThisSession, EventPromptConfig.MaxPerSession,
		tostring(pendingReason), os.clock() - sessionStart, EventPromptConfig.MinSessionSeconds,
		blocked() or "clear")
	print(line)
	return line
end

function EventPromptController:Init() end

function EventPromptController:Start()
	if not armed() then
		Log.printf("[EventPrompt] disabled (Enabled=%s PromptOnTouch=%s touch=%s)",
			tostring(EventPromptConfig.Enabled), tostring(EventPromptConfig.PromptOnTouch),
			tostring(InputMode.isTouchDevice()))
		return
	end
	Log.printf("[EventPrompt] up | first ask after the tutorial, then every %d races | %d per event, %d a session",
		EventPromptConfig.RacesBetween, EventPromptConfig.MaxAsksPerEvent, EventPromptConfig.MaxPerSession)

	DataController:OnReady(function()
		-- Races is credited at payout, so this arms on the win screen and the lobby below spends it.
		DataController:OnChange("Races", function(new, old)
			if (tonumber(new) or 0) > (tonumber(old) or 0) then
				arm("race", EventPromptConfig.AfterRaceDelay)
			end
		end)
		-- The lobby beats run off the back of the tutorial, so this waits for the door the guide
		-- closes, not for the race ending. It is the FIRST ask: the tutorial is itself a race.
		DataController:OnChange({ "Tutorial", "Guide" }, function(new)
			if new == "done" then
				arm("tutorial", EventPromptConfig.AfterTutorialDelay)
			end
		end)
	end)

	-- Idled re-fires every ~30s while they stay away, which is also the retry for any ask the gates
	-- refused -- there is no loop of our own here.
	player.Idled:Connect(function(idleTime: number)
		if idleTime >= EventPromptConfig.IdleSeconds then
			attempt("idle", true)
		end
	end)

	Transitions.register("EventPrompt", {
		zones = { Transitions.Zone.Lobby },
		enter = function()
			task.delay(EventPromptConfig.AfterRaceDelay, spend)
		end,
	})

	-- A long stint in the training area is a session that earned an ask without finishing a race, so
	-- it arms on the way OUT and the lobby owner above spends it.
	Transitions.register("EventPromptTraining", {
		zones = { Transitions.Zone.Training },
		enter = function()
			trainingSince = os.clock()
		end,
		exit = function()
			local since = trainingSince
			trainingSince = nil
			if since and os.clock() - since >= EventPromptConfig.TrainingSeconds then
				arm("training", EventPromptConfig.AfterRaceDelay, true)
			end
		end,
	})
end

return EventPromptController
