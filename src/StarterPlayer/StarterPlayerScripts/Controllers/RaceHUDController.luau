--@title: RaceHUDController
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Race HUD. Drives four labels on StarterGui.RaceHUD:

	  - Laps          current lap the local player is on ("LAP 3")
	  - FinishedLaps  completed lap count ("FINISHED LAPS: 2")
	  - Timer         remaining race time (MM:SS, counts down);
	                  flickers red/white on each second change once
	                  remaining <= RoundConfig.WarningEffectStartingTime
	  - Countdown     big 3, 2, 1, GO label during the Countdown phase

	Only the local player's laps are tracked here; everyone else
	shows up on the final scoreboard.

	Expects in StarterGui:
		RaceHUD (ScreenGui)
			Laps         (TextLabel)
			FinishedLaps (TextLabel)
			Timer        (TextLabel, the MM:SS countdown)
			Countdown    (TextLabel, starts Visible=false)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Shared
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local RoundConfig = require(Config.RoundConfig)

local WARNING_COLOR = Color3.fromRGB(255, 60, 60)
local NORMAL_COLOR = Color3.fromRGB(255, 255, 255)

local RaceHUDController = {}

local player = Players.LocalPlayer
local screenGui: ScreenGui
local lapsLabel: TextLabel
local finishedLapsLabel: TextLabel
local timerLabel: TextLabel
local countdownLabel: TextLabel
-- Set true only when every required GUI label resolved. Guards Start so a missing
-- RaceHUD never blocks the client loader or errors at runtime.
local enabled = false

local currentPhase: string? = nil
local racingStartedAt: number? = nil
local lastCountdownSecond = -1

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
		lapsLabel.Text = "LAP 1"
		finishedLapsLabel.Text = "FINISHED LAPS: 0"
		lastCountdownSecond = RoundConfig.MaxRaceTime
		renderCountdown(RoundConfig.MaxRaceTime)
		screenGui.Enabled = true
	elseif currentPhase == Enums.Phase.Racing then
		racingStartedAt = os.clock()
		screenGui.Enabled = true
	else
		screenGui.Enabled = false
		countdownLabel.Visible = false
		racingStartedAt = nil
		lastCountdownSecond = -1
	end
end

local function onCountdown(count: number)
	if count > 0 then
		countdownLabel.Text = tostring(count)
	else
		countdownLabel.Text = "GO!"
		task.delay(1, function()
			if currentPhase ~= Enums.Phase.Countdown then
				countdownLabel.Visible = false
			end
		end)
	end
	countdownLabel.Visible = true
end

local function onLapUpdated(payload: any)
	if payload.userId ~= player.UserId then
		return
	end
	lapsLabel.Text = `LAP {payload.lap + 1}`
	finishedLapsLabel.Text = `FINISHED LAPS: {payload.lap}`
end

function RaceHUDController:Init()
	-- Time-bounded lookups so a missing/half-built RaceHUD disables this controller
	-- instead of infinite-yielding and stalling the module loader.
	local playerGui = player:WaitForChild("PlayerGui")
	screenGui = playerGui:WaitForChild("RaceHUD", 10) :: ScreenGui
	if not screenGui then
		warn("[RaceHUDController] PlayerGui.RaceHUD missing; race HUD disabled")
		return
	end
	lapsLabel = screenGui:WaitForChild("Laps", 5) :: TextLabel
	finishedLapsLabel = screenGui:WaitForChild("FinishedLaps", 5) :: TextLabel
	timerLabel = screenGui:WaitForChild("Timer", 5) :: TextLabel
	countdownLabel = screenGui:WaitForChild("Countdown", 5) :: TextLabel
	if not (lapsLabel and finishedLapsLabel and timerLabel and countdownLabel) then
		warn("[RaceHUDController] RaceHUD is missing Laps / FinishedLaps / Timer / Countdown; race HUD disabled")
		return
	end
	enabled = true

	screenGui.Enabled = false
	countdownLabel.Visible = false
end

function RaceHUDController:Start()
	if not enabled then return end
	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
	Network.OnClientEvent("Countdown"):Connect(onCountdown)
	Network.OnClientEvent("LapUpdated"):Connect(onLapUpdated)

	task.spawn(function()
		while true do
			task.wait(1 / 15)
			if currentPhase == Enums.Phase.Racing and racingStartedAt then
				local remaining = math.max(0, RoundConfig.MaxRaceTime - (os.clock() - racingStartedAt))
				local seconds = math.ceil(remaining)
				if seconds ~= lastCountdownSecond then
					lastCountdownSecond = seconds
					renderCountdown(seconds)
				end
			end
		end
	end)
end

return RaceHUDController
