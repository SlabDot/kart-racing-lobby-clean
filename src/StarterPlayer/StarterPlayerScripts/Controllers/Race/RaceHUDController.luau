--@title: RaceHUDController
--@author: wharkk
--@date: 04/23/26
--[[@description: Mario-Kart style race HUD. Drives Laps / Timer (+ optional PositionChip /
	Standings) on PlayerGui.RaceTopHud for the local player only. The 3-2-1-GO overlay is its own
	StarterGui.Countdown ScreenGui, driven off the same server Countdown event. Standings live on the
	hold-Tab scoreboard now, so RaceTopHud carries no list; HUD is enabled during Countdown/Racing. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local NoticeConfig = require(Config.NoticeConfig)

local Network = require(Shared.Network)
local Loop = require(script:FindFirstAncestor("Controllers").Shared.Loop)
local Enums = require(Shared.Enums)
local MatchScene = require(Shared.MatchScene)
local DisplayName = require(Shared.DisplayName)
local RoundConfig = require(Config.RoundConfig)
local IconConfig = require(Config.IconConfig)

local SharedUI = script.Parent.Parent:WaitForChild("Shared")
local Notice = require(SharedUI:WaitForChild("Notice"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))
local LapDisplay = require(SharedUI:WaitForChild("LapDisplay"))

local WARNING_COLOR = Color3.fromRGB(255, 70, 70)
local NORMAL_COLOR = Color3.fromRGB(34, 200, 255) -- cyan accent for the live timer

-- Standings render tuning. Flat look: non-you rows have NO box (transparent); only the
-- local player's row gets a subtle cyan fill.
local MAX_ROWS = 8
local ROW_BG = Color3.fromRGB(28, 30, 42)
local ROW_BG_TRANSPARENCY = 1
local ME_BG = Color3.fromRGB(16, 70, 92)
local ME_BG_TRANSPARENCY = 0.25

local RaceHUDController = {}

local player = Players.LocalPlayer
local screenGui: ScreenGui
local lapsLabel: TextLabel
local timerLabel: TextLabel
-- Optional: top-left "3rd / 8" standing. Authored at StarterGui.RaceHUD.PositionChip;
-- absent on older HUDs, so it is non-required and guarded everywhere it is touched.
local positionChip: TextLabel?
-- Optional: right-side ranked standings list. Authored at StarterGui.RaceHUD.Standings
-- (a Frame with a UIListLayout + hidden RowTemplate). Non-required; guarded throughout.
local standingsFrame: Frame?
local rowTemplate: Frame?
-- True only when every required GUI label resolved; guards Start against a missing RaceHUD.
local enabled = false

local currentPhase: string? = nil
local racingStartedAt: number? = nil
local lastCountdownSecond = -1
-- Time-limited race: there is no lap goal (lapGoal stays nil → "LAP X"), and the race length comes
-- from the server on the Racing phase (per-map), defaulting to the global RaceDuration.
local lapGoal: number? = nil
local raceDuration = RoundConfig.RaceDuration

-- Position/standings state, fed by LapService's RacePositions + RacerFinished broadcasts.
local graceEndsAt: number? = nil
local myPosition: number? = nil
local totalRacers = 0
-- Last received standings: userIds in rank order.
local lastOrder: { number } = {}

local function ordinal(n: number): string
	local two = n % 100
	if two >= 11 and two <= 13 then
		return `{n}th`
	end
	local suffix = ({ "st", "nd", "rd" })[n % 10] or "th"
	return `{n}{suffix}`
end

-- Render the top-left position chip: only while racing and ranked, and only until
-- the server's finish-grace window (armed on the first RacerFinished) has elapsed.
local function renderPositionChip()
	local chip = positionChip
	if not chip then return end
	local graceLive = graceEndsAt == nil or os.clock() < graceEndsAt
	if currentPhase == Enums.Phase.Racing and myPosition and totalRacers > 0 and graceLive then
		chip.Text = `{ordinal(myPosition)} / {totalRacers}`
		chip.Visible = true
	else
		chip.Visible = false
	end
end

-- RacePositions carries the ORDER only; the row's name and lap live on the racer's kart (see
-- LapTracker), which is also what feeds the spectator board.
local function rowLapText(kart: Instance?): string
	return LapDisplay.chip(kart and kart:GetAttribute("Lap"))
end

local ME_NAME_COLOR = Color3.fromRGB(255, 255, 255)

-- POOLED, NOT REBUILT. This used to Destroy every row and Clone MAX_ROWS fresh ones out of the
-- template on each RacePositions broadcast -- 2.5 times a second, for the whole race, into a
-- UIListLayout and onto TextScaled labels. Every clone parented is a layout pass and every text write
-- is a text-fit measure, which is UI layout time in the profile rather than anything on screen.
-- Rows are built once and then only repainted, and each write is guarded on the value it had -- the
-- order is unchanged between most broadcasts, so the common repaint now writes nothing at all.
type Row = {
	frame: Frame,
	pos: TextLabel?,
	name: TextLabel?,
	lap: TextLabel?,
	baseNameColor: Color3?,
	rank: number?,
	nameText: string?,
	lapText: string?,
	isMe: boolean?,
}

local rows: { Row } = {}

local function labelIn(frame: Frame, name: string): TextLabel?
	local found = frame:FindFirstChild(name)
	return if found and found:IsA("TextLabel") then found :: TextLabel else nil
end

-- Row `index`, built on first use. The label refs are cached with it: resolving them per repaint was
-- three FindFirstChilds a row, every row, every broadcast.
local function rowAt(index: number): Row?
	local existing = rows[index]
	if existing and existing.frame.Parent then
		return existing
	end
	local frame = standingsFrame
	local template = rowTemplate
	if not (frame and template) then
		return nil
	end
	local clone = template:Clone()
	clone.Name = "Row"
	clone.Visible = false
	local name = labelIn(clone, "Name")
	local row: Row = {
		frame = clone,
		pos = labelIn(clone, "Pos"),
		name = name,
		lap = labelIn(clone, "Lap"),
		-- Captured from the template BEFORE anything is painted: a pooled row that was "you" and is
		-- now somebody else has to get the authored colour back, which a clone-per-frame never had to.
		baseNameColor = if name then name.TextColor3 else nil,
	}
	clone.Parent = frame
	rows[index] = row
	return row
end

local function paintRow(index: number, userId: number, rank: number, order: number)
	local row = rowAt(index)
	if not row then
		return
	end
	local frame = row.frame
	local isMe = userId == player.UserId
	if frame.LayoutOrder ~= order then
		frame.LayoutOrder = order
	end
	if row.isMe ~= isMe then
		row.isMe = isMe
		frame.BackgroundColor3 = if isMe then ME_BG else ROW_BG
		frame.BackgroundTransparency = if isMe then ME_BG_TRANSPARENCY else ROW_BG_TRANSPARENCY
		if row.name then
			row.name.TextColor3 = if isMe then ME_NAME_COLOR else (row.baseNameColor or ME_NAME_COLOR)
		end
	end
	if row.pos and row.rank ~= rank then
		row.rank = rank
		row.pos.Text = tostring(rank)
	end
	local kart = MatchScene.findByOwner(userId)
	if row.name then
		local text = DisplayName.forKart(kart) or "?"
		if row.nameText ~= text then
			row.nameText = text
			row.name.Text = text
		end
	end
	if row.lap then
		local text = rowLapText(kart)
		if row.lapText ~= text then
			row.lapText = text
			row.lap.Text = text
		end
	end
	if not frame.Visible then
		frame.Visible = true
	end
end

-- Repaint the right-side standings list from `lastOrder`. Shows up to MAX_ROWS rows;
-- if the local player ranks outside that window, the last row is replaced with "you".
-- The local player's row is highlighted. Hidden entirely outside the Racing phase.
local function renderStandings()
	local frame = standingsFrame
	if not (frame and rowTemplate) then return end

	if currentPhase ~= Enums.Phase.Racing or #lastOrder == 0 then
		frame.Visible = false
		return
	end
	frame.Visible = true

	local total = #lastOrder
	local visibleCount = math.min(total, MAX_ROWS)
	-- If I'm ranked beyond the visible window, surrender the last visible slot to me.
	local meOutside = myPosition ~= nil and myPosition > visibleCount

	local upperBound = if meOutside then visibleCount - 1 else visibleCount
	local used = 0
	for i = 1, upperBound do
		used += 1
		paintRow(used, lastOrder[i], i, i)
	end
	if meOutside and myPosition then
		used += 1
		paintRow(used, lastOrder[myPosition], myPosition, visibleCount)
	end
	-- Parked, not destroyed: a shrinking grid (a racer finishing, a leaver) reuses these on the very
	-- next broadcast, and MAX_ROWS is 8.
	for i = used + 1, #rows do
		local row = rows[i]
		if row.frame.Visible then
			row.frame.Visible = false
		end
	end
end

local function formatCountdown(seconds: number): string
	return string.format("%02d:%02d", math.floor(seconds / 60), seconds % 60)
end

local function renderCountdown(seconds: number)
	timerLabel.Text = formatCountdown(seconds)
	if seconds <= RoundConfig.WarningEffectStartingTime then
		timerLabel.TextColor3 = if seconds % 2 == 0 then WARNING_COLOR else NORMAL_COLOR
	else
		timerLabel.TextColor3 = NORMAL_COLOR
	end
end

local function onRoundPhase(payload: any)
	currentPhase = payload.phase

	if currentPhase == Enums.Phase.Countdown then
		-- A plain time race sends none and the counter reads "LAP X"; a series round sends the goal it
		-- ends at, and the same counter reads "1/2 Laps".
		lapGoal = tonumber(payload.data and payload.data.lapGoal)
		lapsLabel.Text = LapDisplay.counter(0, lapGoal)
		lastCountdownSecond = raceDuration
		renderCountdown(raceDuration)
		screenGui.Visible = true
	elseif currentPhase == Enums.Phase.Racing then
		raceDuration = tonumber(payload.duration) or RoundConfig.RaceDuration
		racingStartedAt = os.clock()
		-- Fresh race: clear any stale standing/grace from the previous round.
		graceEndsAt = nil
		myPosition = nil
		totalRacers = 0
		lastOrder = {}
		screenGui.Visible = true
	else
		screenGui.Visible = false
		racingStartedAt = nil
		lastCountdownSecond = -1
		myPosition = nil
		totalRacers = 0
		lastOrder = {}
	end
	renderPositionChip()
	renderStandings()
end

local function onLapUpdated(payload: any)
	if payload.userId ~= player.UserId then
		return
	end
	local lap = LapDisplay.count(payload.lap)
	local count = LapDisplay.goalCount(MatchScene.findByOwner(player.UserId), lap)
	lapsLabel.Text = LapDisplay.counter(count, lapGoal)
	-- Flash the new lap, but stay quiet on the final lap (RaceResults handles the finish).
	if not (lapGoal and count >= lapGoal) then
		Notice.flash(`LAP {lap}!`, { duration = 1.2, icon = IconConfig.FLAG })
	end
end

-- Player crossed the line without clearing all checkpoints (shortcut). Nudge if it's me.
local function onLapRejected(payload: any)
	if type(payload) ~= "table" then return end
	if payload.userId == player.UserId then
		Notice.fail(NoticeConfig.Text.LapMissed, { duration = 1.6, icon = IconConfig.FLAG })
	end
end

-- A racer crossed the finish: arm the server's finish-grace cutoff (used only to
-- bound the chip's lifetime; the dropped phase pill no longer renders a countdown).
local function onRacerFinished(payload: any)
	if type(payload) ~= "table" then return end
	if not graceEndsAt then
		graceEndsAt = os.clock() + RoundConfig.FinishGraceTime
	end
	renderPositionChip()
end

-- LapService's live standings broadcast: full ranked order (index 1 = 1st place).
-- Resolve MY rank out of the field and rebuild the standings list.
local function onRacePositions(payload: any)
	if type(payload) ~= "table" or type(payload.order) ~= "table" then return end
	lastOrder = payload.order
	totalRacers = tonumber(payload.total) or #payload.order
	myPosition = nil
	for i, userId in payload.order do
		if userId == player.UserId then
			myPosition = i
			break
		end
	end
	renderPositionChip()
	renderStandings()
end

function RaceHUDController:Init()
	-- The unified in-game HUD (its RaceInfoHud section, driven by the InGameHud controller) replaces this
	-- legacy lap/timer HUD wherever it's authored. Stand down silently there (StarterGui = race-free).
	if game:GetService("StarterGui"):FindFirstChild("RaceInfoHud", true) then
		return
	end
	-- Time-bounded lookups so a missing RaceHUD disables this controller, not stalls the loader.
	local playerGui = player:WaitForChild("PlayerGui")
	screenGui = playerGui:WaitForChild("MatchUI", 10) and playerGui:FindFirstChild("RaceTopHud", true) :: Frame
	if not screenGui then
		warn("[RaceHUDController] PlayerGui.RaceTopHud missing; race HUD disabled")
		return
	end
	lapsLabel = screenGui:WaitForChild("Laps", 5) :: TextLabel
	timerLabel = screenGui:WaitForChild("Timer", 5) :: TextLabel
	if not (lapsLabel and timerLabel) then
		warn("[RaceHUDController] RaceTopHud is missing Laps / Timer; race HUD disabled")
		return
	end
	-- Redesigned: rank now lives in the top-center standings list, so the standalone
	-- PositionChip is retired. Left nil → renderPositionChip stays a no-op.
	positionChip = nil
	-- Non-required: standings list (Frame holding a hidden RowTemplate). Inert if absent.
	standingsFrame = screenGui:FindFirstChild("Standings") :: Frame?
	rowTemplate = standingsFrame and standingsFrame:FindFirstChild("RowTemplate") :: Frame?
	-- The pool belongs to THIS frame. A rebind (ResetOnSpawn is off, but the HUD is re-resolved on a
	-- re-entry) would otherwise keep rows parented to the previous one, which still has a parent and so
	-- still looks alive to rowAt.
	table.clear(rows)
	enabled = true

	screenGui.Visible = false
	if positionChip then
		positionChip.Visible = false
	end
	if standingsFrame then
		standingsFrame.Visible = false
		-- Scale the standings list for small / mobile screens.
		HudScale.attach(standingsFrame :: GuiObject, { group = "hud" })
	end
	if rowTemplate then
		rowTemplate.Visible = false
	end
end

function RaceHUDController:Start()
	if not enabled then return end
	Network.onClient("RoundPhase", onRoundPhase)
	Network.onClient("LapUpdated", onLapUpdated)
	Network.onClient("LapRejected", onLapRejected)
	Network.onClient("RacerFinished", onRacerFinished)
	Network.onClient("RacePositions", onRacePositions)

	Loop.every(1 / 15, function()
		local remaining = math.max(0, raceDuration - (os.clock() - (racingStartedAt :: number)))
		local seconds = math.ceil(remaining)
		if seconds ~= lastCountdownSecond then
			lastCountdownSecond = seconds
			renderCountdown(seconds)
		end
		-- Re-evaluate the chip so it hides once the finish-grace window elapses.
		renderPositionChip()
	end, {
		active = function()
			return currentPhase == Enums.Phase.Racing and racingStartedAt ~= nil
		end,
	})
end

return RaceHUDController
