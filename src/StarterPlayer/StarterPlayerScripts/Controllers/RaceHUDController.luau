--@title: RaceHUDController
--@author: wharkk
--@date: 04/23/26
--[[@description: Race HUD. Drives Laps / FinishedLaps / Timer / Countdown labels on PlayerGui.RaceHUD for the local player only. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Shared
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local RoundConfig = require(Config.RoundConfig)
local MapConfig = require(Config.MapConfig)

local WARNING_COLOR = Color3.fromRGB(255, 60, 60)
local NORMAL_COLOR = Color3.fromRGB(255, 255, 255)

local RaceHUDController = {}

local player = Players.LocalPlayer
local screenGui: ScreenGui
local lapsLabel: TextLabel
local finishedLapsLabel: TextLabel
local timerLabel: TextLabel
local countdownLabel: TextLabel
-- True only when every required GUI label resolved; guards Start against a missing RaceHUD.
local enabled = false

local currentPhase: string? = nil
local racingStartedAt: number? = nil
local lastCountdownSecond = -1
local lapGoal: number? = nil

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
		local mapName = if type(payload.data) == "table" then payload.data.mapName else nil
		local mapCfg = if type(mapName) == "string" then MapConfig.Get(mapName) else nil
		lapGoal = mapCfg and mapCfg.LapGoal or nil
		lapsLabel.Text = lapText(1)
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
	if type(payload.lapGoal) == "number" then
		lapGoal = payload.lapGoal
	end
	lapsLabel.Text = lapText(payload.lap + 1)
	finishedLapsLabel.Text = `FINISHED LAPS: {payload.lap}`
end

function RaceHUDController:Init()
	-- Time-bounded lookups so a missing RaceHUD disables this controller, not stalls the loader.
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
