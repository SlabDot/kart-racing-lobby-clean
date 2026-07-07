--@title: RaceHUDController
--@author: wharkk
--@date: 04/23/26
--[[@description: Mario-Kart style race HUD. Drives Laps / Timer / Countdown (+ optional
	PositionChip / Standings) on PlayerGui.RaceTopHud for the local player only. Standings live
	on the hold-Tab scoreboard now, so RaceTopHud carries no list; HUD is enabled during
	Countdown/Racing. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config

local SoundService = game:GetService("SoundService")

local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local SoundKit = require(Shared.SoundKit)
local RoundConfig = require(Config.RoundConfig)

-- SoundLibrary names. "Go" ships; the per-number beep is optional (silent until you add it).
local GO_SOUND = "Go"
local TICK_SOUND = "CountdownBeep"
local SharedUI = script.Parent.Parent:WaitForChild("Scripts")
local Notice = require(SharedUI:WaitForChild("Notice"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))

local WARNING_COLOR = Color3.fromRGB(255, 70, 70)
local NORMAL_COLOR = Color3.fromRGB(34, 200, 255) -- cyan accent for the live timer
local GO_COLOR = Color3.fromRGB(110, 230, 140)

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
local countdownLabel: TextLabel
-- Optional: top-left "3rd / 8" standing. Authored at StarterGui.RaceHUD.PositionChip;
-- absent on older HUDs, so it is non-required and guarded everywhere it is touched.
local positionChip: TextLabel?
-- Optional: right-side ranked standings list. Authored at StarterGui.RaceHUD.Standings
-- (a Frame with a UIListLayout + hidden RowTemplate). Non-required; guarded throughout.
local standingsFrame: Frame?
local rowTemplate: Frame?
-- True only when every required GUI label resolved; guards Start against a missing RaceHUD.
local enabled = false

-- Remember the Countdown label's authored geometry so the GO! pop can restore it.
local countdownBaseSize: UDim2? = nil
local countdownBaseColor: Color3? = nil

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
-- Last received full ranked standings ({ {userId, name, lap, finished, finishPosition}, ... }).
local lastOrder: { any } = {}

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

-- The per-racer lap chip in the standings list: "FIN" when finished, else "L<lap>".
local function rowLapText(entry: any): string
	if entry.finished then
		return "FIN"
	end
	local lap = tonumber(entry.lap) or 0
	return `L{lap}`
end

-- Rebuild the right-side standings list from `lastOrder`. Shows up to MAX_ROWS rows;
-- if the local player ranks outside that window, the last row is replaced with "you".
-- The local player's row is highlighted. Hidden entirely outside the Racing phase.
local function renderStandings()
	local frame = standingsFrame
	local template = rowTemplate
	if not (frame and template) then return end

	if currentPhase ~= Enums.Phase.Racing or #lastOrder == 0 then
		frame.Visible = false
		return
	end
	frame.Visible = true

	-- Clear previously cloned rows (everything except the hidden template).
	for _, child in frame:GetChildren() do
		if child:IsA("Frame") and child.Name == "Row" then
			child:Destroy()
		end
	end

	local total = #lastOrder
	local visibleCount = math.min(total, MAX_ROWS)
	-- If I'm ranked beyond the visible window, surrender the last visible slot to me.
	local meOutside = myPosition ~= nil and myPosition > visibleCount

	local function makeRow(entry: any, rank: number, order: number)
		local clone = template:Clone()
		clone.Name = "Row"
		clone.Visible = true
		clone.LayoutOrder = order
		local isMe = tonumber(entry.userId) == player.UserId
		clone.BackgroundColor3 = if isMe then ME_BG else ROW_BG
		clone.BackgroundTransparency = if isMe then ME_BG_TRANSPARENCY else ROW_BG_TRANSPARENCY
		local posLabel = clone:FindFirstChild("Pos")
		local nameLabel = clone:FindFirstChild("Name")
		local lapLabel = clone:FindFirstChild("Lap")
		if posLabel and posLabel:IsA("TextLabel") then
			posLabel.Text = tostring(rank)
		end
		if nameLabel and nameLabel:IsA("TextLabel") then
			nameLabel.Text = tostring(entry.name or "?")
			if isMe then
				nameLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
			end
		end
		if lapLabel and lapLabel:IsA("TextLabel") then
			lapLabel.Text = rowLapText(entry)
		end
		clone.Parent = frame
	end

	local upperBound = if meOutside then visibleCount - 1 else visibleCount
	for i = 1, upperBound do
		makeRow(lastOrder[i], i, i)
	end
	if meOutside and myPosition then
		makeRow(lastOrder[myPosition], myPosition, visibleCount)
	end
end

local function lapText(currentLap: number): string
	if lapGoal and currentLap > lapGoal then
		return "FINISHED"
	end
	if lapGoal then
		return `LAP {currentLap}/{lapGoal}`
	end
	return `LAP {currentLap}`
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
		lapGoal = nil -- no lap goal in a time race; the duration arrives with the Racing phase
		lapsLabel.Text = lapText(1)
		lastCountdownSecond = raceDuration
		renderCountdown(raceDuration)
		screenGui.Enabled = true
	elseif currentPhase == Enums.Phase.Racing then
		raceDuration = tonumber(payload.duration) or RoundConfig.RaceDuration
		racingStartedAt = os.clock()
		-- Fresh race: clear any stale standing/grace from the previous round.
		graceEndsAt = nil
		myPosition = nil
		totalRacers = 0
		lastOrder = {}
		screenGui.Enabled = true
	else
		screenGui.Enabled = false
		countdownLabel.Visible = false
		racingStartedAt = nil
		lastCountdownSecond = -1
		myPosition = nil
		totalRacers = 0
		lastOrder = {}
	end
	renderPositionChip()
	renderStandings()
end

-- Punchy "GO!": scale + colour pop, then settle back to authored geometry.
local function popGo()
	local label = countdownLabel
	local baseSize = countdownBaseSize or label.Size
	local baseColor = countdownBaseColor or label.TextColor3
	label.Text = "GO!"
	label.TextColor3 = GO_COLOR
	label.Visible = true
	-- Burst up from a smaller size, then ease back.
	label.Size = UDim2.new(baseSize.X.Scale * 0.6, baseSize.X.Offset * 0.6, baseSize.Y.Scale * 0.6, baseSize.Y.Offset * 0.6)
	TweenService:Create(label, TweenInfo.new(0.28, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Size = baseSize }):Play()
end

local function onCountdown(count: number)
	if count > 0 then
		countdownLabel.Text = tostring(count)
		countdownLabel.TextColor3 = countdownBaseColor or countdownLabel.TextColor3
		countdownLabel.Visible = true
		SoundKit.play(TICK_SOUND, SoundService) -- no-op until a CountdownBeep sound is added
	else
		popGo()
		SoundKit.play(GO_SOUND, SoundService)
		task.delay(1, function()
			if currentPhase ~= Enums.Phase.Countdown then
				countdownLabel.Visible = false
			end
			-- Restore authored geometry/colour for the next round's 3/2/1.
			if countdownBaseSize then countdownLabel.Size = countdownBaseSize end
			if countdownBaseColor then countdownLabel.TextColor3 = countdownBaseColor end
		end)
	end
end

local function onLapUpdated(payload: any)
	if payload.userId ~= player.UserId then
		return
	end
	local lap = tonumber(payload.lap) or 0
	lapsLabel.Text = lapText(lap + 1)
	-- Flash the new lap, but stay quiet on the final lap (RaceResults handles the finish).
	if not (lapGoal and lap >= lapGoal) then
		Notice.flash(`LAP {lap}!`, { duration = 1.2 })
	end
end

-- Player crossed the line without clearing all checkpoints (shortcut). Nudge if it's me.
local function onLapRejected(payload: any)
	if type(payload) ~= "table" then return end
	if payload.userId == player.UserId then
		Notice.flash("Go through all the checkpoints!", { color = Color3.fromRGB(255, 90, 80), duration = 1.6 })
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
	for i, entry in payload.order do
		if type(entry) == "table" and tonumber(entry.userId) == player.UserId then
			myPosition = i
			break
		end
	end
	renderPositionChip()
	renderStandings()
end

function RaceHUDController:Init()
	-- Time-bounded lookups so a missing RaceHUD disables this controller, not stalls the loader.
	local playerGui = player:WaitForChild("PlayerGui")
	screenGui = playerGui:WaitForChild("RaceTopHud", 10) :: ScreenGui
	if not screenGui then
		warn("[RaceHUDController] PlayerGui.RaceTopHud missing; race HUD disabled")
		return
	end
	lapsLabel = screenGui:WaitForChild("Laps", 5) :: TextLabel
	timerLabel = screenGui:WaitForChild("Timer", 5) :: TextLabel
	countdownLabel = screenGui:WaitForChild("Countdown", 5) :: TextLabel
	if not (lapsLabel and timerLabel and countdownLabel) then
		warn("[RaceHUDController] RaceTopHud is missing Laps / Timer / Countdown; race HUD disabled")
		return
	end
	-- Redesigned: rank now lives in the top-center standings list, so the standalone
	-- PositionChip is retired. Left nil → renderPositionChip stays a no-op.
	positionChip = nil
	-- Non-required: standings list (Frame holding a hidden RowTemplate). Inert if absent.
	standingsFrame = screenGui:FindFirstChild("Standings") :: Frame?
	rowTemplate = standingsFrame and standingsFrame:FindFirstChild("RowTemplate") :: Frame?
	enabled = true

	-- Snapshot the Countdown label's authored geometry/colour for the GO! pop restore.
	countdownBaseSize = countdownLabel.Size
	countdownBaseColor = countdownLabel.TextColor3

	screenGui.Enabled = false
	countdownLabel.Visible = false
	if positionChip then
		positionChip.Visible = false
	end
	if standingsFrame then
		standingsFrame.Visible = false
		-- Scale the standings list for small / mobile screens.
		HudScale.attach(standingsFrame :: GuiObject)
	end
	if rowTemplate then
		rowTemplate.Visible = false
	end
end

function RaceHUDController:Start()
	if not enabled then return end
	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
	Network.OnClientEvent("Countdown"):Connect(onCountdown)
	Network.OnClientEvent("LapUpdated"):Connect(onLapUpdated)
	Network.OnClientEvent("LapRejected"):Connect(onLapRejected)
	Network.OnClientEvent("RacerFinished"):Connect(onRacerFinished)
	Network.OnClientEvent("RacePositions"):Connect(onRacePositions)

	task.spawn(function()
		while true do
			task.wait(1 / 15)
			if currentPhase == Enums.Phase.Racing and racingStartedAt then
				local remaining = math.max(0, raceDuration - (os.clock() - racingStartedAt))
				local seconds = math.ceil(remaining)
				if seconds ~= lastCountdownSecond then
					lastCountdownSecond = seconds
					renderCountdown(seconds)
				end
				-- Re-evaluate the chip so it hides once the finish-grace window elapses.
				renderPositionChip()
			end
		end
	end)
end

return RaceHUDController
