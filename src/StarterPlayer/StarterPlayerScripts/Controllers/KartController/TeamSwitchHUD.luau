--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: TeamSwitchHUD
--[[
	Dev / test panel to flip your own team without going through
	matchmaking. Three buttons (Red / Blue / FFA), top-right corner.

	Behavior:
	  * Clicking fires KartSetTeam RemoteEvent with the chosen team id.
	  * Server validates against the whitelist (Red/Blue/FFA), writes
	    the profile, and re-stamps the kart Model TeamId attribute.
	  * The current team button is highlighted; updates when the local
	    kart's TeamId attribute changes (server reply / matchmaking).

	Lives client-side. Toggles with `T` (configurable below) so the
	HUD stays out of the way when you're not testing.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Karts = require(ReplicatedStorage:WaitForChild("Shared")
	:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Karts"))

local TOGGLE_KEY = Enum.KeyCode.T

local TeamSwitchHUD = {}

local function getRemote(): RemoteEvent
	local events = ReplicatedStorage:WaitForChild("Events", 10)
	assert(events, "Events folder missing")
	return events:WaitForChild("KartSetTeam") :: RemoteEvent
end

local TEAMS = { "Red", "Blue", "FFA" }

local screenGui: ScreenGui? = nil
local buttons: { [string]: TextButton } = {}
local kartAttrConn: RBXScriptConnection? = nil
local lastWatchedKart: Model? = nil

local function highlightActive(activeTeam: string?)
	for team, btn in buttons do
		local isActive = team == activeTeam
		btn.BackgroundColor3 = if isActive
			then Karts.teamColor(team)
			else Color3.fromRGB(40, 40, 44)
		btn.TextColor3 = if isActive
			then Color3.fromRGB(20, 20, 20)
			else Karts.teamColor(team)
	end
end

local function watchLocalKart()
	if kartAttrConn then kartAttrConn:Disconnect(); kartAttrConn = nil end
	local lp = Players.LocalPlayer
	if not lp then return end
	local kart = Karts.findByOwner(lp.UserId)
	lastWatchedKart = kart
	if not kart then
		highlightActive(nil)
		return
	end
	highlightActive(Karts.getTeam(kart))
	kartAttrConn = kart:GetAttributeChangedSignal("TeamId"):Connect(function()
		highlightActive(Karts.getTeam(kart))
	end)
end

local function build()
	if screenGui then return end
	local lp = Players.LocalPlayer
	if not lp then return end

	screenGui = Instance.new("ScreenGui")
	screenGui.Name = "TeamSwitchHUD"
	screenGui.ResetOnSpawn = false
	screenGui.IgnoreGuiInset = true
	screenGui.Parent = lp:WaitForChild("PlayerGui")

	local panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.AnchorPoint = Vector2.new(1, 0)
	panel.Position = UDim2.new(1, -16, 0, 80)
	panel.Size = UDim2.new(0, 120, 0, 168)
	panel.BackgroundColor3 = Color3.fromRGB(20, 20, 24)
	panel.BackgroundTransparency = 0.15
	panel.BorderSizePixel = 0
	panel.Parent = screenGui
	local pc = Instance.new("UICorner"); pc.CornerRadius = UDim.new(0, 6); pc.Parent = panel
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 8); pad.PaddingBottom = UDim.new(0, 8)
	pad.PaddingLeft = UDim.new(0, 8); pad.PaddingRight = UDim.new(0, 8)
	pad.Parent = panel
	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 6)
	layout.Parent = panel

	local title = Instance.new("TextLabel")
	title.LayoutOrder = 0
	title.BackgroundTransparency = 1
	title.Size = UDim2.new(1, 0, 0, 18)
	title.Font = Enum.Font.GothamBold
	title.TextSize = 12
	title.TextColor3 = Color3.fromRGB(220, 220, 220)
	title.Text = "TEAM (T to toggle)"
	title.Parent = panel

	local remote = getRemote()

	for i, team in TEAMS do
		local btn = Instance.new("TextButton")
		btn.LayoutOrder = i
		btn.Size = UDim2.new(1, 0, 0, 30)
		btn.AutoButtonColor = true
		btn.Font = Enum.Font.GothamBold
		btn.TextSize = 14
		btn.Text = team
		btn.BackgroundColor3 = Color3.fromRGB(40, 40, 44)
		btn.TextColor3 = Karts.teamColor(team)
		btn.BorderSizePixel = 0
		btn.Parent = panel
		local bc = Instance.new("UICorner"); bc.CornerRadius = UDim.new(0, 4); bc.Parent = btn
		buttons[team] = btn
		btn.MouseButton1Click:Connect(function()
			remote:FireServer(team)
		end)
	end

	watchLocalKart()

	-- The local kart Model is rebuilt on respawn; re-watch on kart-folder
	-- additions so the highlight stays in sync.
	local kartsFolder = Workspace:WaitForChild("Karts")
	kartsFolder.ChildAdded:Connect(function(child)
		if child:IsA("Model") and child:GetAttribute("OwnerUserId") == lp.UserId then
			watchLocalKart()
		end
	end)
end

function TeamSwitchHUD.start()
	build()
	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		if input.KeyCode == TOGGLE_KEY and screenGui then
			screenGui.Enabled = not screenGui.Enabled
		end
	end)
end

return TeamSwitchHUD
