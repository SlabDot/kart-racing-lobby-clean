--!strict
--@title: RaceFlowHUDController
--[[@description:
	Procedural game-loop HUD (no Studio GUI dependencies). Two elements:

	* Phase pill (top-center): live countdown for every out-of-race phase —
	  "Next race in Ns", "Vote for a map! Ns", "Loading…", "Next round in Ns".
	  During Racing it stays hidden until the first racer finishes, then flips to
	  the grace countdown ("Race ending in Ns" — or "Waiting for the others…"
	  once YOU have finished), mirroring the server's FinishGraceTime cutoff.

	* Position chip (top-right): live "3rd / 8" standing during Racing, fed by
	  LapService's RacePositions broadcast (checkpoint-aware on maps that ship
	  GameLogic.Checkpoints).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Shared
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local RoundConfig = require(Config.RoundConfig)

local RaceFlowHUDController = {}

local player = Players.LocalPlayer
local gui: ScreenGui
local pill: TextLabel
local positionChip: TextLabel

local phase: string = Enums.Phase.Intermission
local phaseEndsAt: number? = nil
local graceEndsAt: number? = nil
local localFinished = false
local myPosition: number? = nil
local totalRacers = 0

local PHASE_TEXT: { [string]: string } = {
	[Enums.Phase.Intermission] = "Next race in %ds",
	[Enums.Phase.Voting] = "Vote for a map!  %ds",
	[Enums.Phase.Loading] = "Loading map…",
	[Enums.Phase.PostRace] = "Next round in %ds",
}

local function ordinal(n: number): string
	local two = n % 100
	if two >= 11 and two <= 13 then
		return `{n}th`
	end
	local suffix = ({ "st", "nd", "rd" })[n % 10] or "th"
	return `{n}{suffix}`
end

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "RaceFlowHUD"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 40
	gui.Parent = player:WaitForChild("PlayerGui")

	pill = Instance.new("TextLabel")
	pill.Name = "PhasePill"
	pill.AnchorPoint = Vector2.new(0.5, 0)
	pill.Position = UDim2.new(0.5, 0, 0, 14)
	pill.Size = UDim2.new(0, 340, 0, 38)
	pill.BackgroundColor3 = Color3.fromRGB(14, 15, 22)
	pill.BackgroundTransparency = 0.3
	pill.BorderSizePixel = 0
	pill.Font = Enum.Font.GothamBold
	pill.TextSize = 19
	pill.TextColor3 = Color3.fromRGB(230, 235, 245)
	pill.Text = ""
	pill.Visible = false
	pill.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 19)
	corner.Parent = pill

	positionChip = Instance.new("TextLabel")
	positionChip.Name = "PositionChip"
	positionChip.AnchorPoint = Vector2.new(1, 0)
	positionChip.Position = UDim2.new(1, -18, 0, 64)
	positionChip.Size = UDim2.new(0, 130, 0, 44)
	positionChip.BackgroundColor3 = Color3.fromRGB(14, 15, 22)
	positionChip.BackgroundTransparency = 0.3
	positionChip.BorderSizePixel = 0
	positionChip.Font = Enum.Font.GothamBlack
	positionChip.TextSize = 24
	positionChip.TextColor3 = Color3.fromRGB(255, 220, 120)
	positionChip.Text = ""
	positionChip.Visible = false
	positionChip.Parent = gui
	local chipCorner = Instance.new("UICorner")
	chipCorner.CornerRadius = UDim.new(0, 12)
	chipCorner.Parent = positionChip
end

local function render()
	-- Position chip: only while racing and ranked.
	if phase == Enums.Phase.Racing and myPosition and totalRacers > 0 then
		positionChip.Text = `{ordinal(myPosition)} / {totalRacers}`
		positionChip.Visible = true
	else
		positionChip.Visible = false
	end

	-- Phase pill.
	if phase == Enums.Phase.Racing then
		if graceEndsAt then
			local left = math.max(0, math.ceil(graceEndsAt - os.clock()))
			pill.Text = if localFinished
				then `🏁 Waiting for the others…  {left}s`
				else `🏁 Race ending in {left}s!`
			pill.Visible = true
		else
			pill.Visible = false
		end
		return
	end
	if phase == Enums.Phase.Countdown then
		pill.Visible = false
		return
	end

	local fmt = PHASE_TEXT[phase]
	if not fmt then
		pill.Visible = false
		return
	end
	if fmt:find("%%d") then
		if not phaseEndsAt then
			pill.Visible = false
			return
		end
		local left = math.max(0, math.ceil(phaseEndsAt - os.clock()))
		-- Intermission holds at 0 while the server waits for MinPlayers; say so
		-- instead of freezing the countdown.
		if left == 0 and phase == Enums.Phase.Intermission then
			pill.Text = "Waiting for players…"
		else
			pill.Text = string.format(fmt, left)
		end
	else
		pill.Text = fmt
	end
	pill.Visible = true
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" or type(payload.phase) ~= "string" then return end
	phase = payload.phase
	phaseEndsAt = if type(payload.duration) == "number" then os.clock() + payload.duration else nil
	if phase == Enums.Phase.Racing then
		graceEndsAt = nil
		localFinished = false
		myPosition = nil
		totalRacers = 0
	end
	render()
end

local function onRacerFinished(payload: any)
	if type(payload) ~= "table" then return end
	if payload.userId == player.UserId then
		localFinished = true
	end
	if not graceEndsAt then
		graceEndsAt = os.clock() + RoundConfig.FinishGraceTime
	end
	render()
end

local function onRacePositions(payload: any)
	if type(payload) ~= "table" or type(payload.order) ~= "table" then return end
	totalRacers = tonumber(payload.total) or #payload.order
	myPosition = nil
	for i, uid in payload.order do
		if uid == player.UserId then
			myPosition = i
			break
		end
	end
	render()
end

function RaceFlowHUDController:Init()
	buildGui()
end

function RaceFlowHUDController:Start()
	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
	Network.OnClientEvent("RacerFinished"):Connect(onRacerFinished)
	Network.OnClientEvent("RacePositions"):Connect(onRacePositions)

	-- Joined mid-phase: ask the server to replay the current phase (it answers on
	-- the RoundPhase remote, so EVERY phase-driven controller catches up, not just
	-- this one). Deferred so sibling controllers have bound their listeners first.
	task.defer(function()
		Network:FireServer("RoundPhaseSyncRequest")
	end)

	-- 4 Hz countdown refresh; render() is cheap and idempotent.
	local acc = 0
	RunService.Heartbeat:Connect(function(dt)
		acc += dt
		if acc >= 0.25 then
			acc = 0
			render()
		end
	end)
end

return RaceFlowHUDController
