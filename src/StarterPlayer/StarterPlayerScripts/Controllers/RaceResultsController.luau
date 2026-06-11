--!strict
--@title: RaceResultsController
--[[@description:
	End-of-race presentation, built procedurally (zero Studio GUI dependencies, so
	it works alongside — or without — the template-driven Scoreboard):

	  * RacerFinished  -> "FINISHED #N!" banner for the local racer, small toast
	                      line when someone else crosses first.
	  * Scoreboard     -> win screen overlay: VICTORY / DEFEAT / RACE OVER header,
	                      your placement + laps + coin payout, the winner line.
	                      Hides on the next Intermission/Voting phase.
	  * Racing phase   -> if you have no kart (more players than spawn pads) shows
	                      a "spectating this round" notice instead of dead silence.

	Also wires the reserved race SFX from Shared.SoundLibrary via SoundKit ("Go"
	on the final countdown, "Lap" on your lap, "Finish" on the scoreboard) — all
	optional, silent when the library lacks them.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage.Shared
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local SoundKit = require(Shared.SoundKit)

local GOLD = Color3.fromRGB(255, 200, 60)
local RED = Color3.fromRGB(255, 90, 90)
local WHITE = Color3.fromRGB(235, 235, 245)
local DIM = Color3.fromRGB(180, 185, 200)

local RaceResultsController = {}

local player = Players.LocalPlayer
local gui: ScreenGui
local banner: TextLabel
local resultsFrame: Frame
local headerLabel: TextLabel
local placeLabel: TextLabel
local coinsLabel: TextLabel
local winnerLabel: TextLabel
local bannerToken = 0

local function makeRounded(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
end

local function makeLabel(parent: Instance, size: UDim2, pos: UDim2, textSize: number, color: Color3): TextLabel
	local l = Instance.new("TextLabel")
	l.Size = size
	l.Position = pos
	l.AnchorPoint = Vector2.new(0.5, 0)
	l.BackgroundTransparency = 1
	l.Font = Enum.Font.GothamBold
	l.TextSize = textSize
	l.TextColor3 = color
	l.Text = ""
	l.TextScaled = false
	l.Parent = parent
	return l
end

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "RaceResults"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 50
	gui.Parent = player:WaitForChild("PlayerGui")

	-- Transient one-line banner (FINISHED #N / spectating / rival finished).
	banner = makeLabel(gui, UDim2.new(0, 700, 0, 54), UDim2.new(0.5, 0, 0.16, 0), 40, GOLD)
	banner.TextStrokeTransparency = 0.4
	banner.Visible = false

	-- Win screen card (PostRace).
	resultsFrame = Instance.new("Frame")
	resultsFrame.Name = "WinScreen"
	resultsFrame.AnchorPoint = Vector2.new(0.5, 0)
	resultsFrame.Position = UDim2.new(0.5, 0, 0.08, 0)
	resultsFrame.Size = UDim2.new(0, 460, 0, 190)
	resultsFrame.BackgroundColor3 = Color3.fromRGB(14, 15, 22)
	resultsFrame.BackgroundTransparency = 0.25
	resultsFrame.BorderSizePixel = 0
	resultsFrame.Visible = false
	resultsFrame.Parent = gui
	makeRounded(resultsFrame, 18)

	headerLabel = makeLabel(resultsFrame, UDim2.new(1, -20, 0, 56), UDim2.new(0.5, 0, 0, 12), 44, GOLD)
	placeLabel = makeLabel(resultsFrame, UDim2.new(1, -20, 0, 28), UDim2.new(0.5, 0, 0, 76), 22, WHITE)
	coinsLabel = makeLabel(resultsFrame, UDim2.new(1, -20, 0, 26), UDim2.new(0.5, 0, 0, 108), 20, GOLD)
	winnerLabel = makeLabel(resultsFrame, UDim2.new(1, -20, 0, 24), UDim2.new(0.5, 0, 0, 146), 17, DIM)
	winnerLabel.Font = Enum.Font.GothamMedium
end

-- Show the one-line banner for `seconds`; a newer banner supersedes the timer.
local function flashBanner(text: string, color: Color3, seconds: number)
	bannerToken += 1
	local token = bannerToken
	banner.Text = text
	banner.TextColor3 = color
	banner.TextTransparency = 0
	banner.Visible = true
	task.delay(seconds, function()
		if bannerToken ~= token then return end
		local fade = TweenService:Create(banner, TweenInfo.new(0.4), { TextTransparency = 1 })
		fade.Completed:Once(function()
			if bannerToken == token then
				banner.Visible = false
			end
		end)
		fade:Play()
	end)
end

local function ordinal(n: number): string
	local two = n % 100
	if two >= 11 and two <= 13 then
		return `{n}th`
	end
	local suffix = ({ "st", "nd", "rd" })[n % 10] or "th"
	return `{n}{suffix}`
end

local function localHasKart(): boolean
	local kartsFolder = workspace:FindFirstChild("Karts")
	if not kartsFolder then return false end
	for _, kart in kartsFolder:GetChildren() do
		if kart:IsA("Model") and kart:GetAttribute("OwnerUserId") == player.UserId then
			return true
		end
	end
	return false
end

local function onRacerFinished(payload: any)
	if type(payload) ~= "table" then return end
	if payload.userId == player.UserId then
		flashBanner(`🏁 FINISHED {ordinal(payload.finishPosition or 0)}!`, GOLD, 3)
		SoundKit.play("Finish", SoundService, 0.7)
	elseif payload.finishPosition == 1 and type(payload.name) == "string" then
		flashBanner(`🏁 {payload.name} finished first!`, WHITE, 2)
	end
end

local function onScoreboard(results: any)
	if type(results) ~= "table" then return end
	local mine: any = nil
	local winners: { any } = {}
	for _, entry in results do
		if entry.userId == player.UserId then
			mine = entry
		end
		if entry.won then
			table.insert(winners, entry)
		end
	end

	if mine then
		if mine.won then
			headerLabel.Text = "🏆 VICTORY!"
			headerLabel.TextColor3 = GOLD
		else
			headerLabel.Text = "DEFEAT"
			headerLabel.TextColor3 = RED
		end
		local laps = mine.lap or 0
		placeLabel.Text = `You placed {ordinal(mine.position or 0)}  ·  {laps} {if laps == 1 then "lap" else "laps"}`
		local coins = tonumber(mine.coins) or 0
		local xp = tonumber(mine.xp) or 0
		local rewardText = if coins > 0 then `+{coins} ⚡ Volts` else "No payout — finish a lap next time!"
		if xp > 0 then
			rewardText ..= `   ·   +{xp} XP`
		end
		if mine.newLevel then
			rewardText ..= `   ·   ⭐ LEVEL {mine.newLevel}!`
			local bonus = tonumber(mine.levelVolts) or 0
			if bonus > 0 then
				rewardText ..= ` (+{bonus} ⚡)`
			end
		end
		coinsLabel.Text = rewardText
	else
		headerLabel.Text = "RACE OVER"
		headerLabel.TextColor3 = WHITE
		placeLabel.Text = "You spectated this round."
		coinsLabel.Text = ""
	end

	-- Winner line: solo name for FFA, team tag when several entries share the win.
	if #winners == 0 then
		winnerLabel.Text = ""
	elseif #winners == 1 then
		winnerLabel.Text = `Winner: {winners[1].name}`
	else
		local names = {}
		for _, w in winners do
			table.insert(names, w.name)
		end
		winnerLabel.Text = `Winning team: {table.concat(names, ", ")}`
	end

	banner.Visible = false
	resultsFrame.Visible = true
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then return end
	local phase = payload.phase
	if phase == Enums.Phase.Intermission or phase == Enums.Phase.Voting then
		resultsFrame.Visible = false
	elseif phase == Enums.Phase.Racing then
		resultsFrame.Visible = false
		-- Benched (more players than pads, or joined mid-round): say so instead of
		-- leaving the player wondering why they have no kart.
		task.delay(1, function()
			if not localHasKart() then
				flashBanner("👀 Spectating this round — you'll race in the next one!", DIM, 4)
			end
		end)
	end
end

local function onCountdown(count: any)
	if count == 0 then
		SoundKit.play("Go", SoundService, 0.8)
	end
end

local function onLapUpdated(payload: any)
	if type(payload) == "table" and payload.userId == player.UserId and (payload.lap or 0) > 0 then
		SoundKit.play("Lap", SoundService, 0.6)
	end
end

function RaceResultsController:Init()
	buildGui()
end

function RaceResultsController:Start()
	Network.OnClientEvent("RacerFinished"):Connect(onRacerFinished)
	Network.OnClientEvent("Scoreboard"):Connect(onScoreboard)
	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
	Network.OnClientEvent("Countdown"):Connect(onCountdown)
	Network.OnClientEvent("LapUpdated"):Connect(onLapUpdated)
end

return RaceResultsController
