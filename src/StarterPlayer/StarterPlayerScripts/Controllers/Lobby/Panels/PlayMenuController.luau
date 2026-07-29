--@title: PlayMenuController
--[[@description:
	Drives the Play menu, now merged into the lobby HUD (StarterGui.LobbyUI.LobbyHUD): a "PLAY"
	button opens a panel where the player picks a mode (1v1/2v2/3v3/4v4/FFA, built from MatchModes)
	and a channel — Global (cross-server matchmaking) or Lobby (play right here). Both fire
	MatchmakeRequest to MatchmakingService and show live queue status from MatchmakeStatus. The mode
	buttons are cloned from LobbyHUD.Panel.ModeHolder.ModeTemplate. Missing GUI disables it.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local MatchModes = require(Config.MatchModes)
local Controllers = script:FindFirstAncestor("Controllers")
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))
local Transitions = require(Controllers:WaitForChild("Shared"):WaitForChild("Transitions"))
local HudScale = require(Controllers:WaitForChild("Shared"):WaitForChild("HudScale"))
local LoadingScreen = require(Controllers:WaitForChild("System"):WaitForChild("LoadingScreenController"))

local PlayMenuController = {}

local player = Players.LocalPlayer

local openButton: GuiButton?
local panel: Frame?
local globalButton: GuiButton?
local lobbyButton: GuiButton?
local closeButton: GuiButton?

-- The authored "Searching for players..." banner (LobbyUI.SearchingForPlayer).
local bannerRoot: Frame?
local bannerTitle: TextLabel?
local bannerMode: TextLabel?
local bannerTimer: TextLabel?
local bannerCancel: GuiButton?
local searchActive = false
local searchStart = 0
local timerRunning = false

local modeButtons: { [string]: GuiButton } = {}
local selectedModeId: string? = nil

local SELECT_COLOR = Color3.fromRGB(120, 220, 140)

local function setSelectedStyle(btn: GuiButton, on: boolean)
	local stroke = btn:FindFirstChild("Sel") :: UIStroke?
	if not stroke then
		stroke = Instance.new("UIStroke")
		stroke.Name = "Sel"
		stroke.Thickness = 3
		stroke.Color = SELECT_COLOR
		stroke.Parent = btn
	end
	stroke.Enabled = on
end

local function selectMode(id: string)
	selectedModeId = id
	for modeId, btn in modeButtons do
		setSelectedStyle(btn, modeId == id)
	end
end

local function formatTime(t: number): string
	local s = math.max(0, math.floor(t))
	return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

-- The authored banner draws every string twice: the label plus a <Name>Shadow sibling behind it.
-- Setting only the label leaves the shadow reading stale text through it.
local function setBanner(label: TextLabel?, text: string)
	if not label then
		return
	end
	label.Text = text
	local shadow = label.Parent and label.Parent:FindFirstChild(label.Name .. "Shadow")
	if shadow and shadow:IsA("TextLabel") then
		shadow.Text = text
	end
end

-- MATCHMAKING FOCUS -- while you are picking a mode or waiting in the queue, that IS the screen: the
-- currency pill, task strip, hotbar, party dock and every other panel go away until you leave. The
-- blanking itself is UI's `matchmaking` exclusive context; the one thing it can't do is the HUD's own
-- children, because the picker is a Frame inside LobbyHUD rather than a unit of its own — so the
-- siblings are hidden here, and only the ones that were actually up are put back.
-- VsFrame is deliberately NOT here: the team-vs-team strip IS the thing the pad is for, and
-- VsHudController owns when it shows. BottomHotbar stays listed for the off-pad case (the PLAY
-- button) — on a pad VsHudController has already hidden it, so it never gets double-owned.
local FOCUS_HIDES = { "BottomHotbar", "Play", "PartyStrip", "InvitePrompt" }
-- The versus strip is the only thing left on screen, so give it the room.
local VS_SCALE = 1.5
local hiddenSiblings: { GuiObject } = {}
local focused = false
-- Three things can hold the screen and they overlap: standing on a pad, having the picker open, and
-- waiting in the queue. Reference-counted by reason, or closing the picker while still stood on the
-- pad would hand the lobby chrome back underneath you.
local focusReasons: { [string]: true } = {}

local function setFocus(reason: string, on: boolean)
	focusReasons[reason] = if on then true else nil
	local want = next(focusReasons) ~= nil
	if want == focused then
		return
	end
	focused = want
	on = want
	UI.setContext("matchmaking", on, "PlayMenu")
	local hud = panel and panel.Parent
	-- Scale rather than resize: the strip's slots are offset-sized, so growing the frame would only
	-- pad it, and a UIScale composes with whatever HudScale published as the resting size.
	local vs = hud and hud:FindFirstChild("VsFrame")
	if vs and vs:IsA("GuiObject") then
		UIAnim.scaleTo(vs, if on then VS_SCALE else 1)
	end
	if on then
		if hud then
			for _, name in FOCUS_HIDES do
				local sib = hud:FindFirstChild(name)
				if sib and sib:IsA("GuiObject") and sib.Visible then
					sib.Visible = false
					table.insert(hiddenSiblings, sib)
				end
			end
		end
	else
		for _, sib in hiddenSiblings do
			if sib.Parent then
				sib.Visible = true
			end
		end
		table.clear(hiddenSiblings)
	end
end

local function hideBanner()
	searchActive = false
	if bannerRoot then
		bannerRoot.Visible = false
	end
	setFocus("search", false) -- search over; the pad still holds it if you are stood on one
end

-- Show the top banner and run the elapsed timer until the search ends.
local function startSearch(modeLabel: string)
	searchStart = os.clock()
	searchActive = true
	setFocus("search", true) -- re-queueing from the rematch bar never opens the picker, so raise it here too
	setBanner(bannerTitle, "Searching for players...")
	setBanner(bannerMode, modeLabel)
	setBanner(bannerTimer, "0:00")
	if bannerRoot then bannerRoot.Visible = true end
	if not timerRunning then
		timerRunning = true
		task.spawn(function()
			while searchActive do
				setBanner(bannerTimer, formatTime(os.clock() - searchStart))
				task.wait(0.25)
			end
			timerRunning = false
		end)
	end
end

local function joinQueue(channel: string)
	if not selectedModeId then
		return
	end
	local mode = MatchModes.byId(selectedModeId)
	local where = if channel == "global" then "Global" else "Lobby"
	Network:FireServer("MatchmakeRequest", { action = "join", modeId = selectedModeId, channel = channel })
	-- Close the picker, hand over to the top search banner. The picker's hold on the screen goes with
	-- it — startSearch takes its own, so the blanking is continuous across the handover.
	if panel then UIAnim.sinkOut(panel) end
	setFocus("picker", false)
	startSearch(`{mode and mode.label or "?"}  ·  {where}`)
end

local function leaveQueue()
	hideBanner()
	Network:FireServer("MatchmakeRequest", { action = "leave" })
end

local function openPanel()
	if panel then
		setFocus("picker", true)
		UIAnim.riseIn(panel)
	end
end

-- Public: open the Play/matchmaking panel from elsewhere (e.g. the spectate bar's Play button).
function PlayMenuController.Open()
	openPanel()
end

local function closePanel()
	if panel then
		UIAnim.sinkOut(panel)
	end
	setFocus("picker", false) -- unconditional: the search and the pad hold their own reasons
end

local function onStatus(payload: any)
	if type(payload) ~= "table" then
		return
	end
	if payload.state == "searching" then
		local m = if type(payload.modeId) == "string" then MatchModes.byId(payload.modeId) else nil
		local where = if payload.channel == "global" then "Global" else "Lobby"
		-- Covers being pulled into a search by a party member (no button press here).
		if not searchActive then
			startSearch(`{m and m.label or "?"}  ·  {where}`)
		end
		setBanner(bannerMode, string.format("%s  ·  %s  ·  %s/%s",
			m and m.label or "?", where, tostring(payload.count or "?"), tostring(payload.needed or "?")))
	elseif payload.state == "starting" then
		searchActive = false
		setBanner(bannerTitle, "Match found! Starting…")
		-- Full loading screen over the handoff into the match (the match's own Loading phase takes over).
		local m = if type(payload.modeId) == "string" then MatchModes.byId(payload.modeId) else nil
		LoadingScreen.showMatchmaking(m and m.label or nil)
		task.delay(1.5, hideBanner)
	elseif payload.state == "left" then
		hideBanner()
	elseif payload.state == "error" then
		searchActive = false
		setBanner(bannerTitle, "Couldn't queue — try again.")
		task.delay(1.5, hideBanner)
	end
end

-- Build one selectable button per MatchModes entry by cloning the authored template (or a plain
-- TextButton if the template is missing), so adding a mode is purely a config change.
local function buildModeButtons(holder: Instance, template: GuiButton?)
	for i, mode in MatchModes.List do
		local btn: GuiButton
		if template then
			btn = template:Clone() :: GuiButton
		else
			local b = Instance.new("TextButton")
			b.Size = UDim2.fromOffset(96, 56)
			b.BackgroundColor3 = Color3.fromRGB(34, 200, 255)
			b.Font = Enum.Font.GothamBold
			b.TextColor3 = Color3.fromRGB(8, 12, 20)
			b.TextScaled = true
			Instance.new("UICorner").Parent = b
			btn = b
		end
		btn.Name = "Mode_" .. mode.id
		btn.Visible = true
		btn.LayoutOrder = i
		if btn:IsA("TextButton") then
			btn.Text = mode.label
		end
		UIAnim.bindButton(btn)
		btn.Activated:Connect(function()
			selectMode(mode.id)
		end)
		btn.Parent = holder
		modeButtons[mode.id] = btn
	end
end

function PlayMenuController:Init()
	player:WaitForChild("PlayerGui")
	local gui = UI.wait("LobbyHUD", 10) -- the PlayMenu frames are merged into LobbyHUD now
	if not gui then
		warn("[PlayMenuController] LobbyUI.LobbyHUD missing; Play menu disabled")
		return
	end
	-- OpenButton is optional: the lobby PLAY button now lives on RematchBarController's Play frame,
	-- which calls PlayMenuController.Open(). Only the Panel is required.
	openButton = gui:FindFirstChild("OpenButton", true) :: GuiButton?
	panel = gui:FindFirstChild("Panel", true) :: Frame?
	if not panel then
		warn("[PlayMenuController] LobbyHUD is missing Panel; Play menu disabled")
		return
	end

	globalButton = panel:FindFirstChild("GlobalButton", true) :: GuiButton?
	lobbyButton = panel:FindFirstChild("LobbyButton", true) :: GuiButton?
	closeButton = panel:FindFirstChild("CloseButton", true) :: GuiButton?

	local holder = panel:FindFirstChild("ModeHolder", true)
	local template = holder and holder:FindFirstChild("ModeTemplate") :: GuiButton?
	if template then
		template.Visible = false
	end
	if holder then
		buildModeButtons(holder, template)
	end
	if MatchModes.List[1] then
		selectMode(MatchModes.List[1].id)
	end

	local sroot = UI.wait("SearchingForPlayer", 10)
	if sroot and sroot:IsA("Frame") then
		bannerRoot = sroot :: Frame
		bannerTitle = sroot:FindFirstChild("Title", true) :: TextLabel?
		bannerMode = sroot:FindFirstChild("Mode", true) :: TextLabel?
		bannerTimer = sroot:FindFirstChild("Timer", true) :: TextLabel?
		bannerCancel = sroot:FindFirstChild("CancelButton", true) :: GuiButton?
		sroot.Visible = false
	else
		warn("[PlayMenuController] LobbyUI.SearchingForPlayer missing; search banner disabled")
	end

	panel.Visible = false
	HudScale.attach(panel :: GuiObject)
end

function PlayMenuController:Start()
	if not panel then
		return
	end

	-- Standing on a matchmaking pad IS the matchmaking state, whether or not the picker is up: the
	-- screen clears the moment you step on and comes back when you step off. Zone-driven rather than
	-- hooked onto the pad itself, so it holds for every way in (pad, PLAY button, party pull, rematch).
	Transitions.register("PlayMenu", {
		zones = { Transitions.Zone.Queue },
		enter = function()
			setFocus("pad", true)
		end,
		exit = function()
			setFocus("pad", false)
		end,
		audit = function()
			return if focusReasons.pad then "matchmaking focus still held for the pad" else nil
		end,
	})

	if openButton then
		UIAnim.bindButton(openButton)
		openButton.Activated:Connect(openPanel)
	end

	if globalButton then
		UIAnim.bindButton(globalButton)
		globalButton.Activated:Connect(function() joinQueue("global") end)
	end
	if lobbyButton then
		UIAnim.bindButton(lobbyButton)
		lobbyButton.Activated:Connect(function() joinQueue("lobby") end)
	end
	if closeButton then
		UIAnim.bindButton(closeButton)
		closeButton.Activated:Connect(closePanel)
	end
	if bannerCancel then
		UIAnim.bindButton(bannerCancel)
		bannerCancel.Activated:Connect(leaveQueue)
	end

	Network.OnClientEvent("MatchmakeStatus"):Connect(onStatus)
end

return PlayMenuController
