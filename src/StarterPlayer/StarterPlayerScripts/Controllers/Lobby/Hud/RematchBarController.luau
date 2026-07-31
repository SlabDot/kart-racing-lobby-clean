--!nonstrict
--@title: RematchBarController
--[[@description:
	Swaps the lobby PLAY button and the post-race bar by context:
	  * LobbyHUD.Play    -- the lobby PLAY button (replaces the old PlayMenu.Dock.OpenButton), now merged
	                        into LobbyHUD next to the PartyStrip; opens the matchmaking panel via
	                        PlayMenuController.Open. Shown in the lobby.
	  * WinPanel.Actions -- shown after a race (on Scoreboard), the button half of the authored win
	                        screen: RematchAndLeave (or UnavailableAndLeave when there is no mode to
	                        re-queue) + Stats (player headshot, WinStreak, Wins). Rematch re-queues the
	                        last mode; Leave cancels the queue.
	Cleared back to the lobby on the next Voting/Racing/Intermission phase.

	This half is the LAST beat of the end screen: it flies in after WinStatsController has finished
	dealing its cards, so the result is read before the way off it is offered. Leaving fades the two
	sections that own an exit and cuts the rest.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local MatchLayer = require(Shared.MatchLayer)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Transitions = require(SharedUI:WaitForChild("Transitions"))
local PlayMenuController = require(Controllers:WaitForChild("Lobby"):WaitForChild("Panels"):WaitForChild("PlayMenuController"))
local DataController = require(Controllers:WaitForChild("DataController"))
local Results = Controllers:WaitForChild("Results")
local WinStatsController = require(Results:WaitForChild("WinStatsController"))
local WinnerShowcaseController = require(Results:WaitForChild("WinnerShowcaseController"))

-- Entrance timing, measured against WinStatsController's card deal (~0.6s for three cards).
local ACTIONS_DELAY = 0.62
local STACK_LAG = 0.06
local STATS_DROP = 40 -- px the player card falls from
local STACK_SLIDE = 70 -- px the button stack flies in from, off to the right

local RematchBarController = {}

local player = Players.LocalPlayer

local winPanel: Instance? -- StarterGui.WinPanel, the whole end screen
local postScreen: Frame? -- WinPanel.Actions
local playFrame: Frame?
local rematchFrame: Frame?
local unavailableFrame: Frame?
local statsFrame: Frame?

local lastModeId: string? = nil
local lastChannel: string? = nil
local holdingResults = false

local function pathTo(root: Instance?, ...): any
	local node: any = root
	for _, name in { ... } do
		if not node then
			return nil
		end
		node = node:FindFirstChild(name)
	end
	return node
end

local function setText(label: TextLabel?, text: string)
	if label then
		label.Text = text
	end
end

-- WinPanel sections that run their own exit; showLobby's sweep must not cut them short.
local SELF_HIDING: { [string]: true } = { Banner = true, Panels = true, Actions = true }
local EXIT_FADE = 0.18
local exitToken = 0

-- Fade the nodes the entrance flew IN (the player card, the button stack) rather than the Actions
-- frame above them: two fades rooted at different ancestors both drive one label's transparency, and
-- whichever loses leaves it parked.
local function hidePost()
	local screen = postScreen
	if not (screen and screen.Visible) then
		return
	end
	exitToken += 1
	local token = exitToken
	for _, node in { statsFrame, rematchFrame, unavailableFrame } do
		if node and node.Visible then
			UIAnim.fadeTree(node, 1, EXIT_FADE)
		end
	end
	task.delay(EXIT_FADE, function()
		if token == exitToken then
			screen.Visible = false
		end
	end)
end

local function showLobby()
	-- Leaving the end screen: drop the exclusive `results` blanking so the lobby/kart UI comes back.
	UI.setContext("results", false, "RematchBar")
	holdingResults = false
	-- Close the WHOLE win screen, not just our buttons. Rematch/Leave fire on the click, which can beat
	-- the phase packet the other two sections hide on — without this the banner + stat cards sit over
	-- the lobby until the next RoundPhase lands.
	if postScreen and postScreen.Visible then
		UiSound.close() -- the whole end screen is leaving, so it gets the standard dismissal cue once
	end
	-- Banner and cards fade themselves out; anything else under WinPanel is cut. Hard-hiding those two
	-- here instead would beat their own exit (they hide on the same phase packet) and blink them out.
	WinnerShowcaseController.dismiss()
	WinStatsController.dismiss()
	hidePost()
	if winPanel then
		for _, section in winPanel:GetChildren() do
			if section:IsA("GuiObject") and not SELF_HIDING[section.Name] then
				section.Visible = false
			end
		end
	end
	if playFrame then playFrame.Visible = true end
end

local function fillStats()
	if not statsFrame then
		return
	end
	local head = pathTo(statsFrame, "Main", "PlayerHeadshot") :: ImageLabel?
	if head then
		head.Image = ("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150"):format(player.UserId)
	end

	local streak, wins = 0, 0
	pcall(function()
		streak = tonumber(DataController:Get("WinStreak")) or 0
		wins = tonumber(DataController:Get("Wins")) or 0
	end)
	-- Two badges: the one with a flame Icon is the win STREAK; the other is total WINS.
	for _, child in statsFrame:GetChildren() do
		if child.Name == "Streak" then
			local hasIcon = pathTo(child, "Text", "Icon") ~= nil
			local value = tostring(if hasIcon then streak else wins)
			setText(pathTo(child, "Text", "Number", "Title"), value)
			setText(pathTo(child, "Text", "Number", "Shadow"), value)
		end
	end
end

local function isSpectating(): boolean
	local function attr(name: string): string
		local v = player:GetAttribute(name)
		return if typeof(v) == "string" then v else ""
	end
	return attr(MatchLayer.VIEW_ATTR) ~= "" and attr(MatchLayer.KART_ATTR) == ""
end

local function onScoreboard(results: any)
	if type(results) ~= "table" or not postScreen then
		return
	end
	-- Spectators get the end screen but not the bar: there is nothing to rematch, and Match.teardown
	-- drops them to the lobby (clearing ViewMatchId) rather than waiting on a Leave press.
	if isSpectating() then
		return
	end
	-- Also raised on the PostRace phase packet; doing it here too means the chrome blanks even when the
	-- screen is driven by a bare Scoreboard (the /testwin dev command). Idempotent either way.
	UI.setContext("results", true, "RematchBar")
	holdingResults = true
	exitToken += 1 -- retire a pending exit so it can't hide the screen we are about to open

	fillStats()
	if statsFrame then statsFrame.Visible = true end

	local canRematch = lastModeId ~= nil
	if rematchFrame then rematchFrame.Visible = canRematch end
	if unavailableFrame then unavailableFrame.Visible = not canRematch end

	if playFrame then playFrame.Visible = false end
	postScreen.Visible = true

	-- Last beat of the screen: the buttons arrive after the stat cards have finished dealing, so the
	-- player reads the result before they are offered a way off it. The card drops in from above, the
	-- button stack in from the right — both absolutely positioned, so Position is free to travel.
	local stack = if canRematch then rematchFrame else unavailableFrame
	if statsFrame then
		UIAnim.slideIn(statsFrame, Vector2.new(0, -STATS_DROP), { delay = ACTIONS_DELAY })
	end
	if stack then
		UIAnim.slideIn(stack, Vector2.new(STACK_SLIDE, 0), { delay = ACTIONS_DELAY + STACK_LAG })
	end
	task.delay(ACTIONS_DELAY, function()
		if postScreen and postScreen.Visible then
			UiSound.play(UiSound.OPEN, 0.4)
		end
	end)
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local phase = payload.phase
	if phase == Enums.Phase.PostRace then
		-- Race over: blank everything down to the WinPanel (banner + stat cards + rematch/leave).
		UI.setContext("results", true, "RematchBar")
		holdingResults = true
	elseif phase == Enums.Phase.Intermission or phase == Enums.Phase.Voting or phase == Enums.Phase.Racing then
		showLobby()
	end
end

local function doRematch()
	if lastModeId then
		Network:FireServer("MatchmakeRequest", { action = "join", modeId = lastModeId, channel = lastChannel or "lobby" })
	else
		PlayMenuController.Open()
	end
	showLobby()
end

local function doLeave()
	Network:FireServer("MatchmakeRequest", { action = "leave" })
	showLobby()
end

-- Bind a variant's Rematch/Leave ImageButtons; the button is the `Main` child of each named sub-frame.
local function bindVariant(frame: Frame?, onRematch: () -> ())
	if not frame then
		return
	end
	local rematchBtn = pathTo(frame, "Rematch", "Main") :: GuiButton?
	if rematchBtn then
		UIAnim.bindButton(rematchBtn)
		rematchBtn.Activated:Connect(onRematch)
	end
	local leaveBtn = pathTo(frame, "Leave", "Main") :: GuiButton?
	if leaveBtn then
		UIAnim.bindButton(leaveBtn)
		leaveBtn.Activated:Connect(doLeave)
	end
end

local function onStatus(payload: any)
	if type(payload) == "table" and payload.state == "searching" and type(payload.modeId) == "string" then
		lastModeId = payload.modeId
		lastChannel = if type(payload.channel) == "string" then payload.channel else lastChannel
	end
end

-- The Play frame replaces the lobby HUD's old play button; hide it so the old one never lingers.
local function hideOldPlayButton()
	local playMenu = UI.get("LobbyHUD")
	local oldOpen = playMenu and playMenu:FindFirstChild("OpenButton", true)
	if oldOpen and oldOpen:IsA("GuiObject") then
		oldOpen.Visible = false
	end
end

function RematchBarController:Init()
	hideOldPlayButton()

	player:WaitForChild("PlayerGui")
	local playMenu = UI.wait("LobbyHUD", 10) -- the PlayMenu frames are merged into LobbyHUD now
	playFrame = (playMenu and playMenu:FindFirstChild("Play")) :: Frame?
	if not playFrame then
		warn("[RematchBar] LobbyHUD.Play missing")
	end

	winPanel = UI.wait("WinPanel", 10)
	postScreen = (winPanel and winPanel:FindFirstChild("Actions")) :: Frame?
	if postScreen then
		postScreen.Visible = false -- sits above the stat cards via ZIndex inside WinPanel
		rematchFrame = postScreen:FindFirstChild("RematchAndLeave") :: Frame?
		unavailableFrame = postScreen:FindFirstChild("UnavailableAndLeave") :: Frame?
		statsFrame = postScreen:FindFirstChild("Stats") :: Frame?
	else
		warn("[RematchBar] StarterGui.WinPanel.Actions missing")
	end

	-- No HudScale on the Play button / party dock: both size themselves via UIAspectRatioConstraints,
	-- so a UIScale on top would double-scale them (shrinking them badly on phones). See docs/responsive-ui.md.
	showLobby()
end

function RematchBarController:Start()
	local playBtn = pathTo(playFrame, "Main") :: GuiButton?
	if playBtn then
		UIAnim.bindButton(playBtn)
		playBtn.Activated:Connect(function()
			PlayMenuController.Open()
		end)
	end

	bindVariant(rematchFrame, doRematch)
	bindVariant(unavailableFrame, function()
		PlayMenuController.Open() -- no last mode to re-queue; let the player pick one
	end)

	-- Backstop for the exclusive `results` context, which blanks the lobby chrome. Match.teardown does
	-- still deliver the Intermission phase that drops it (send() walks the captured party list, not
	-- MatchId, so it lands after setLayer(false)) -- but only to players it still holds. Anyone who
	-- left the party, or any teardown that throws before phase(), would stay blanked for the session.
	Transitions.register("RematchBar", {
		zones = { Transitions.Zone.Match, Transitions.Zone.Spectate },
		exit = showLobby,
		audit = function()
			return if holdingResults then "`results` context still raised outside a match" else nil
		end,
	})

	Network.OnClientEvent("MatchmakeStatus"):Connect(onStatus)
	Network.OnClientEvent("Scoreboard"):Connect(onScoreboard)
	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
end

return RematchBarController
