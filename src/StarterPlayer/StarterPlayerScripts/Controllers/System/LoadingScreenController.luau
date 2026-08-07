--@title: LoadingScreenController
--@author: wharkk
--@date: 06/19/26
--[[@description:
	Full-screen overlay on PlayerGui.LoadingScreen, two modes:
	  JOIN  — once at start; ready-driven hold (game loaded + data + lobby filled) with a
	          short minimum. Owns BootGate until done so Voting/Selection don't open under it.
	  ROUND — RoundPhase-driven: "WAITING FOR PLAYERS" (Intermission) and "LOADING <map>"
	          (Loading phase, bar over remaining duration). Hidden otherwise.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local MapConfig = require(Config.MapConfig)
local BootGate = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("BootGate"))
local BootState = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("BootState"))
local ScreenManager = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("ScreenManager"))
local AssetPreload = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("AssetPreload"))

-- Minimum the join screen stays up even on an instant load, so it doesn't flash.
local JOIN_MIN_SHOW = 1.5
-- Never trap the player on the join screen.
local JOIN_FAILSAFE = 30
-- Longest the join screen holds for the icon cache. Past this the lobby opens and the rest of the
-- catalog keeps warming behind it -- a slow CDN must not read as a stuck loading screen.
local ASSET_HOLD = 5
-- Matchmaking handoff: max time the "joining match" screen holds before the match's own RoundPhase
-- takes over, so a never-arriving phase (failed start / cancel) can't trap the player.
local MATCHMAKING_FAILSAFE = 15
-- How long to wait for the LoadingScreen GUI to replicate before giving up. Resolved OFF the Init
-- thread (see Init) so a missing GUI can't stall the boot loader.
local GUI_WAIT = 5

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
-- Start() may run before the background GUI resolver finishes; these coordinate the handoff so the
-- join flow runs exactly once, whichever finishes first.
local startRequested = false
local flowStarted = false

-- The join sequence owns the screen until it completes; phase events are ignored
-- until then so a RoundPhase broadcast can't tear the loading screen down early.
local joinComplete = false
local fillTween: Tween? = nil
-- Identity token for the active matchmaking-handoff show, so its failsafe only hides its own show.
local matchmakingToken: any = nil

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

-- DataReady is DataService's ready signal, set once the profile is loaded and replicated.
local function clientReady(): boolean
	return game:IsLoaded() and player:GetAttribute("DataReady") == true
end

local function runJoinSequence()
	titleLabel.Text = "LOADING"
	mapLabel.Visible = false
	countLabel.Visible = false -- ready-driven: no countdown number
	barBG.Visible = true
	barFill.Visible = false -- indeterminate sweep, not a determinate fill
	sweep.Visible = true
	joinWaiting = true
	updateWaitStatus()
	screenGui.Enabled = true

	local startedAt = os.clock()
	local deadline = startedAt + JOIN_FAILSAFE

	while currentPlayers < requiredPlayers and os.clock() < deadline do
		updateWaitStatus()
		task.wait(0.1)
	end
	joinWaiting = false

	-- Release the moment content + data are ready and the minimum has elapsed. "Content" includes the
	-- icon cache: hold (bounded) for AssetPreload so the vote / garage don't open on empty tiles.
	local function waitingOnAssets(): boolean
		return not AssetPreload.done() and os.clock() - startedAt < ASSET_HOLD
	end
	while (not clientReady() or waitingOnAssets() or os.clock() - startedAt < JOIN_MIN_SHOW)
		and os.clock() < deadline do
		if not clientReady() then
			statusLabel.Text = "Finishing up\226\128\166"
		elseif waitingOnAssets() then
			local done, total = AssetPreload.progress()
			statusLabel.Text = if total > 0
				then string.format("Loading icons\226\128\166 (%d/%d)", done, total)
				else "Loading icons\226\128\166"
		else
			statusLabel.Text = "Ready!"
		end
		task.wait(0.05)
	end

	local fade = TweenInfo.new(0.5, Enum.EasingStyle.Quad)
	TweenService:Create(backdrop, fade, { BackgroundTransparency = 1 }):Play()
	for _, lbl in { titleLabel, statusLabel } do
		TweenService:Create(lbl, fade, { TextTransparency = 1 }):Play()
	end
	task.wait(0.5)
	screenGui.Enabled = false
	-- Restore authored look for any later ROUND-mode use.
	backdrop.BackgroundTransparency = 0.05
	for _, lbl in { titleLabel, countLabel, statusLabel } do
		lbl.TextTransparency = 0
	end
	mapLabel.Visible = true
	barBG.Visible = true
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
	matchmakingToken = nil -- the round flow now owns the screen; cancel the matchmaking failsafe
	if type(payload) ~= "table" then return end
	local phase = payload.phase

	if phase == Enums.Phase.Intermission then
		titleLabel.Text = "WAITING FOR PLAYERS"
		mapLabel.Text = ""
		statusLabel.Text = "Get ready to race\226\128\166"
		stopFillTween()
		barFill.Visible = false
		sweep.Visible = true
		ScreenManager.show("loading")
	elseif phase == Enums.Phase.Loading then
		local mapName = if type(payload.data) == "table" then payload.data.mapName else nil
		local cfg = if type(mapName) == "string" then MapConfig.Get(mapName) else nil
		titleLabel.Text = "LOADING"
		mapLabel.Text = if cfg then string.upper(cfg.DisplayName) else (mapName or "")
		statusLabel.Text = "Loading track\226\128\166"
		sweep.Visible = true
		runFill(payload.duration)
		ScreenManager.show("loading")
	elseif phase ~= Enums.Phase.Selection then
		-- Countdown / Racing / PostRace / Voting: no loading modal, so bow out. The vote uses the
		-- authored MapVoting screen (UI context), NOT ScreenManager, so nothing else hides us there.
		-- Selection IS handed off by the selector's own ScreenManager.show, so we don't fight it.
		stopFillTween()
		ScreenManager.requestHide("loading")
	end
end

-- The server's loading gate (Match.awaitMapLoaded) holds the start until everyone's track has arrived.
-- While it waits there is nothing determinate left for the bar to say, so it hands over to the sweep
-- and the status line names how many players the whole grid is waiting on — a stall with a reason
-- reads as the game working, an unexplained one reads as frozen.
local function onLoadProgress(payload: any)
	if not joinComplete or type(payload) ~= "table" then
		return
	end
	local waiting = tonumber(payload.waiting) or 0
	if payload.done or waiting <= 0 then
		statusLabel.Text = "Ready\226\128\166"
		return
	end
	stopFillTween()
	barFill.Visible = false
	sweep.Visible = true
	statusLabel.Text = if waiting == 1
		then "Waiting for 1 player\226\128\166"
		else string.format("Waiting for %d players\226\128\166", waiting)
end

-- Public: bridge the matchmaking → match handoff. PlayMenuController calls this when a match is found
-- ("starting"), so the full screen is up before the match's own Loading phase (onRoundPhase) takes it
-- over. A failsafe hides it if no phase ever arrives (failed start), so the player is never trapped.
function LoadingScreenController.showMatchmaking(label: string?)
	if not (enabled and joinComplete) then
		return
	end
	titleLabel.Text = "JOINING MATCH"
	mapLabel.Text = label or ""
	statusLabel.Text = "Match found\226\128\166"
	stopFillTween()
	barFill.Visible = false
	sweep.Visible = true
	ScreenManager.show("loading")
	local token = {}
	matchmakingToken = token
	task.delay(MATCHMAKING_FAILSAFE, function()
		if matchmakingToken == token then
			matchmakingToken = nil
			ScreenManager.requestHide("loading")
		end
	end)
end

-- Public: cover the lobby → spectate handoff while the watched match streams in. MatchSpectateController
-- shows this on entry and hides it once the camera lands on a racer (or spectate bails). Same overlay
-- as the round loading screen, via ScreenManager.
function LoadingScreenController.showSpectate()
	if not (enabled and joinComplete) then
		return
	end
	matchmakingToken = nil
	titleLabel.Text = "ENTERING SPECTATE"
	mapLabel.Text = ""
	statusLabel.Text = "Loading match\226\128\166"
	stopFillTween()
	barFill.Visible = false
	sweep.Visible = true
	ScreenManager.show("loading")
end

function LoadingScreenController.hideSpectate()
	ScreenManager.requestHide("loading")
end

-- The join flow + round bindings. Runs once, only after the GUI has resolved (enabled) AND Start has
-- been called — kicked off by whichever of those finishes last.
local function beginFlow()
	if flowStarted or not enabled or not startRequested then return end
	flowStarted = true

	-- Lobby counts feed the join screen's (x/N); connect before the wait so they land
	-- in time. The first RoundPhaseSyncRequest makes the server replay MatchInfo now.
	Network.OnClientEvent("MatchInfo"):Connect(onMatchInfo)
	pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)

	-- Run the join sequence first, then release the gate (lets Voting/Selection open) and
	-- bind round-phase handling. Re-request so the server replays the current phase now.
	task.spawn(function()
		runJoinSequence()
		BootState.markReady() -- boot reached gameplay; disarm the boot watchdog
		BootGate.release()
		-- Register only now (after the intro) so the join sequence keeps direct control of the
		-- screen; from here ScreenManager owns its visibility + the crossfades to the selector.
		ScreenManager.register("loading", function(visible: boolean)
			screenGui.Enabled = visible
		end)
		Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
		Network.OnClientEvent("MatchLoadProgress"):Connect(onLoadProgress)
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

function LoadingScreenController:Init()
	-- Warm the icon cache from the earliest point in the boot we control -- the join sequence holds for
	-- it, so every millisecond it gets before that is one the player doesn't wait. Spawned because
	-- PreloadAsync yields per asset and must never sit on a lifecycle thread.
	task.spawn(AssetPreload.warm)

	-- Resolve the GUI OFF the Init thread. The module loader runs every controller's Init()
	-- synchronously in one chain, so a blocking WaitForChild here (up to GUI_WAIT, and forever the
	-- 10s+ it took when LoadingScreen is missing) freezes the boot of every later controller — that's
	-- the "Init() is taking a while!" warning. Spawning keeps Init instant; beginFlow starts once the
	-- GUI resolves. If it never shows, release BootGate so the menus aren't trapped behind it.
	task.spawn(function()
		local playerGui = player:WaitForChild("PlayerGui")
		local gui = playerGui:WaitForChild("LoadingScreen", GUI_WAIT) :: ScreenGui?
		if not gui then
			warn("[LoadingScreenController] PlayerGui.LoadingScreen missing; loading screen disabled")
			BootState.markReady() -- no screen to show, but the game is playable; disarm the watchdog
			BootGate.release()
			return
		end
		screenGui = gui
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
			BootState.markReady() -- degraded but playable; disarm the watchdog
			BootGate.release()
			return
		end
		enabled = true
		screenGui.Enabled = false
		beginFlow() -- runs if Start already fired; otherwise Start will
	end)
end

function LoadingScreenController:Start()
	startRequested = true
	beginFlow() -- runs if the GUI already resolved; otherwise the Init resolver will
end

return LoadingScreenController
