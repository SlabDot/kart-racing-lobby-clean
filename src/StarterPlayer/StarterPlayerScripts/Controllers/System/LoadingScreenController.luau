--@title: LoadingScreenController
--@author: wharkk
--@date: 06/19/26
--[[@description:
	Full-screen overlay on PlayerGui.LoadingScreen, in two modes:

	1. JOIN (once, at client start): a player-loading screen with a 10->0 countdown
	   while the game finishes loading and we wait for others to join. Reveals the
	   game when the count hits zero AND game:IsLoaded() is true.

	2. ROUND (after join): driven by the RoundPhase broadcast — "WAITING FOR PLAYERS"
	   during Intermission and "LOADING <map>" during the Loading phase (bar runs over
	   the phase's remaining duration so late-joiners line up). Hidden otherwise; Voting
	   and Selection have their own UIs.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local MapConfig = require(Config.MapConfig)

-- Seconds the join/player-loading countdown runs (also the "waiting for others to
-- join" grace). The reveal also waits for game:IsLoaded(), so on a slow load it can
-- run a touch longer than this.
local JOIN_COUNTDOWN = 10

local LoadingScreenController = {}

local player = Players.LocalPlayer
local screenGui: ScreenGui
local backdrop: Frame
local titleLabel: TextLabel
local mapLabel: TextLabel
local countLabel: TextLabel
local statusLabel: TextLabel
local barBG: Frame
local barFill: Frame
local sweep: Frame
local enabled = false

-- The join sequence owns the screen until it completes; phase events are ignored
-- until then so a RoundPhase broadcast can't tear the loading screen down early.
local joinComplete = false
local fillTween: Tween? = nil

-- Lobby state from the server MatchInfo broadcast: how many players are present vs.
-- needed. `required` is server-resolved (TeleportData when UseTeleportPlayerCount is
-- set, else MinPlayers), so the join screen waits for the right target with no client
-- knowledge of the source. Optimistic defaults until the first broadcast lands.
local requiredPlayers = 1
local currentPlayers = 1
local joinWaiting = false

local function stopFillTween()
	if fillTween then
		fillTween:Cancel()
		fillTween = nil
	end
end

-- Determinate fill: grow BarFill 0 -> 1 over `duration` seconds (the REMAINING phase
-- time, so the bar finishes as the phase ends). Quick fallback if duration is absent.
local function runFill(duration: number?)
	stopFillTween()
	barFill.Size = UDim2.fromScale(0, 1)
	barFill.Visible = true
	local secs = (type(duration) == "number" and duration > 0) and duration or 0.6
	fillTween = TweenService:Create(
		barFill,
		TweenInfo.new(secs, Enum.EasingStyle.Linear),
		{ Size = UDim2.fromScale(1, 1) }
	)
	fillTween:Play()
end

-- ===== JOIN sequence =====
local function pop(label: TextLabel, base: UDim2)
	label.Size = UDim2.new(base.X.Scale * 0.6, base.X.Offset * 0.6, base.Y.Scale * 0.6, base.Y.Offset * 0.6)
	TweenService:Create(label, TweenInfo.new(0.3, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Size = base }):Play()
end

-- Join-screen status line: show "(x/N)" only when more than one player is needed,
-- otherwise the plain wait text (solo Studio / MinPlayers = 1).
local function updateWaitStatus()
	if not joinWaiting then return end
	if requiredPlayers > 1 then
		statusLabel.Text = string.format(
			"Waiting for players\226\128\166 (%d/%d)",
			math.min(currentPlayers, requiredPlayers), requiredPlayers
		)
	else
		statusLabel.Text = "Waiting for players to join\226\128\166"
	end
end

local function runJoinSequence()
	titleLabel.Text = "LOADING"
	mapLabel.Visible = false
	countLabel.Visible = true
	sweep.Visible = false
	barFill.Visible = false
	barBG.Visible = false -- no progress bar during the join countdown
	joinWaiting = true
	updateWaitStatus()
	screenGui.Enabled = true

	local base = countLabel.Size
	for n = JOIN_COUNTDOWN, 1, -1 do
		countLabel.Text = tostring(n)
		pop(countLabel, base)
		updateWaitStatus()
		task.wait(1)
	end
	countLabel.Text = "0"
	-- Hold past zero until the lobby has the players it's waiting for. The big "0"
	-- gives way to the (x/N) status so the hold doesn't look frozen.
	if currentPlayers < requiredPlayers then
		countLabel.Visible = false
		while currentPlayers < requiredPlayers do
			updateWaitStatus()
			task.wait(0.2)
		end
	end
	joinWaiting = false
	-- Don't reveal until the client has actually finished loading content.
	while not game:IsLoaded() do
		statusLabel.Text = "Finishing up\226\128\166"
		task.wait(0.1)
	end

	-- Fade the whole screen out, then hand control to the round-phase logic.
	local fade = TweenInfo.new(0.5, Enum.EasingStyle.Quad)
	TweenService:Create(backdrop, fade, { BackgroundTransparency = 1 }):Play()
	for _, lbl in { titleLabel, countLabel, statusLabel } do
		TweenService:Create(lbl, fade, { TextTransparency = 1 }):Play()
	end
	task.wait(0.5)
	screenGui.Enabled = false
	-- Restore authored look for any later ROUND-mode use.
	backdrop.BackgroundTransparency = 0.05
	for _, lbl in { titleLabel, countLabel, statusLabel } do
		lbl.TextTransparency = 0
	end
	countLabel.Visible = false
	mapLabel.Visible = true
	barBG.Visible = true
	countLabel.Size = base
	joinComplete = true
end

-- Server lobby counts (players present vs. needed). Refresh the join status live so
-- the (x/N) ticks up as others arrive.
local function onMatchInfo(payload: any)
	if type(payload) ~= "table" then return end
	if type(payload.required) == "number" then requiredPlayers = math.max(1, payload.required) end
	if type(payload.current) == "number" then currentPlayers = math.max(0, payload.current) end
	updateWaitStatus()
end

-- ===== ROUND mode =====
local function onRoundPhase(payload: any)
	if not joinComplete then return end -- join screen owns the GUI until then
	if type(payload) ~= "table" then return end
	local phase = payload.phase

	if phase == Enums.Phase.Intermission then
		titleLabel.Text = "WAITING FOR PLAYERS"
		mapLabel.Text = ""
		statusLabel.Text = "Get ready to race\226\128\166"
		stopFillTween()
		barFill.Visible = false
		sweep.Visible = true
		screenGui.Enabled = true
	elseif phase == Enums.Phase.Loading then
		local mapName = if type(payload.data) == "table" then payload.data.mapName else nil
		local cfg = if type(mapName) == "string" then MapConfig.Get(mapName) else nil
		titleLabel.Text = "LOADING"
		mapLabel.Text = if cfg then string.upper(cfg.DisplayName) else (mapName or "")
		statusLabel.Text = "Loading track\226\128\166"
		sweep.Visible = true
		runFill(payload.duration)
		screenGui.Enabled = true
	else
		stopFillTween()
		screenGui.Enabled = false
	end
end

function LoadingScreenController:Init()
	local playerGui = player:WaitForChild("PlayerGui")
	screenGui = playerGui:WaitForChild("LoadingScreen", 10) :: ScreenGui
	if not screenGui then
		warn("[LoadingScreenController] PlayerGui.LoadingScreen missing; loading screen disabled")
		return
	end
	backdrop = screenGui:WaitForChild("Backdrop", 5) :: Frame
	titleLabel = backdrop and backdrop:WaitForChild("Title", 5) :: TextLabel
	mapLabel = backdrop and backdrop:WaitForChild("MapName", 5) :: TextLabel
	countLabel = backdrop and backdrop:WaitForChild("Countdown", 5) :: TextLabel
	statusLabel = backdrop and backdrop:WaitForChild("Status", 5) :: TextLabel
	barBG = backdrop and backdrop:WaitForChild("BarBG", 5) :: Frame
	barFill = barBG and barBG:WaitForChild("BarFill", 5) :: Frame
	sweep = barBG and barBG:WaitForChild("Sweep", 5) :: Frame
	if not (titleLabel and mapLabel and countLabel and statusLabel and barFill and sweep) then
		warn("[LoadingScreenController] LoadingScreen is missing expected children; disabled")
		return
	end
	enabled = true
	screenGui.Enabled = false
end

function LoadingScreenController:Start()
	if not enabled then return end

	-- Lobby counts feed the join screen's (x/N); connect before the wait so they land
	-- in time. The first RoundPhaseSyncRequest makes the server replay MatchInfo now.
	Network.OnClientEvent("MatchInfo"):Connect(onMatchInfo)
	pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)

	-- Run the join/player-loading countdown first, then bind round-phase handling.
	task.spawn(function()
		runJoinSequence()
		Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
		-- Re-request now that the phase handler is bound (server answers on RoundPhase).
		pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)
	end)

	-- Indeterminate sweep loop for the round-mode bar (cheap; idle when hidden).
	task.spawn(function()
		local SPEED = 0.9
		while true do
			task.wait(1 / 30)
			if screenGui.Enabled and sweep.Visible then
				local t = (os.clock() * SPEED) % 1.25
				sweep.Position = UDim2.fromScale(-0.25 + t, 0)
			end
		end
	end)
end

return LoadingScreenController
