--!nonstrict
--@title: RematchBarController
--[[@description:
	Swaps the lobby PLAY button and the post-race bar by context:
	  * PlayMenu.Play -- the lobby PLAY button (replaces the old PlayMenu.Dock.OpenButton), lives in
	                     the PlayMenu ScreenGui next to the party Dock; opens the matchmaking panel via
	                     PlayMenuController.Open. Shown in the lobby.
	  * PostMatchBar  -- shown after a race (on Scoreboard), over WinStats: RematchAndLeave (or
	                     UnavailableAndLeave when there is no mode to re-queue) + Stats (headshot,
	                     WinStreak, Wins). Rematch re-queues the last mode; Leave cancels the queue.
	Cleared back to the lobby on the next Voting/Racing/Intermission phase.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))
local PlayMenuController = require(Controllers:WaitForChild("Lobby"):WaitForChild("Panels"):WaitForChild("PlayMenuController"))
local DataController = require(Controllers:WaitForChild("DataController"))

local RematchBarController = {}

local player = Players.LocalPlayer

local postScreen: ScreenGui?
local playFrame: Frame?
local rematchFrame: Frame?
local unavailableFrame: Frame?
local statsFrame: Frame?

local lastModeId: string? = nil
local lastChannel: string? = nil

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

local function showLobby()
	if postScreen then postScreen.Enabled = false end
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

local function onScoreboard(results: any)
	if type(results) ~= "table" or not postScreen then
		return
	end
	fillStats()
	if statsFrame then statsFrame.Visible = true end

	local canRematch = lastModeId ~= nil
	if rematchFrame then rematchFrame.Visible = canRematch end
	if unavailableFrame then unavailableFrame.Visible = not canRematch end

	if playFrame then playFrame.Visible = false end
	postScreen.Enabled = true
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local phase = payload.phase
	if phase == Enums.Phase.Intermission or phase == Enums.Phase.Voting or phase == Enums.Phase.Racing then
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
	local playMenu = player:WaitForChild("PlayerGui"):FindFirstChild("PlayMenu")
	local oldOpen = playMenu and playMenu:FindFirstChild("OpenButton", true)
	if oldOpen and oldOpen:IsA("GuiObject") then
		oldOpen.Visible = false
	end
end

-- The Play button and the party circles beside it are offset-authored at a shared pixel height;
-- HudScale on both (same defaults) shrinks them together so they stay matched + tappable on mobile.
local function attachMobileScaling()
	if playFrame then
		HudScale.attach(playFrame)
	end
	local dock = pathTo(player.PlayerGui, "PlayMenu", "Dock") :: GuiObject?
	if dock then
		HudScale.attach(dock)
	end
end

function RematchBarController:Init()
	hideOldPlayButton()

	local playMenu = player:WaitForChild("PlayerGui"):WaitForChild("PlayMenu", 10)
	playFrame = (playMenu and playMenu:FindFirstChild("Play")) :: Frame?
	if not playFrame then
		warn("[RematchBar] PlayMenu.Play missing")
	end

	postScreen = UI.wait("PostMatchBar", 10) :: ScreenGui?
	if postScreen then
		postScreen.ResetOnSpawn = false
		postScreen.DisplayOrder = math.max(postScreen.DisplayOrder, 65) -- above WinStats (60)
		postScreen.Enabled = false
		rematchFrame = postScreen:FindFirstChild("RematchAndLeave") :: Frame?
		unavailableFrame = postScreen:FindFirstChild("UnavailableAndLeave") :: Frame?
		statsFrame = postScreen:FindFirstChild("Stats") :: Frame?
	else
		warn("[RematchBar] StarterGui.PostMatchBar missing")
	end

	attachMobileScaling()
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

	Network.OnClientEvent("MatchmakeStatus"):Connect(onStatus)
	Network.OnClientEvent("Scoreboard"):Connect(onScoreboard)
	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
end

return RematchBarController
