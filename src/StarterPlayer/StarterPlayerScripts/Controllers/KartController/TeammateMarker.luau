--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: TeammateMarker
--[[ Client-only nameplate marker over each teammate's kart. Team source: kart Model `TeamId` attribute. ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Karts = require(game:GetService("ReplicatedStorage")
	:WaitForChild("Shared"):WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Karts"))

local TeammateMarker = {}

local NEAR_HIDE_STUDS = 60
local STUDS_OFFSET_Y = 5
local VISIBILITY_HZ = 20

local localPlayer = Players.LocalPlayer
assert(localPlayer, "TeammateMarker must run on a client")

type Entry = {
	kart: Model,
	body: BasePart,
	gui: BillboardGui,
	label: TextLabel,
	teamLabel: TextLabel,
	teamConn: RBXScriptConnection,
}

local entries: { [Model]: Entry } = {}
local kartsFolder: Folder? = nil
local heartbeatConn: RBXScriptConnection? = nil
local kartAddedConn: RBXScriptConnection? = nil
local kartRemovedConn: RBXScriptConnection? = nil

local function ownerNameFor(kart: Model): string
	local owner = kart:GetAttribute("OwnerUserId")
	if typeof(owner) ~= "number" then return kart.Name end
	local p = Players:GetPlayerByUserId(owner)
	return if p then p.DisplayName else kart.Name
end

local function buildGui(kart: Model, body: BasePart): (BillboardGui, TextLabel, TextLabel)
	local gui = Instance.new("BillboardGui")
	gui.Name = "TeammateMarker"
	gui.Adornee = body
	gui.AlwaysOnTop = true
	gui.Size = UDim2.fromOffset(260, 84)
	gui.StudsOffsetWorldSpace = Vector3.new(0, STUDS_OFFSET_Y, 0)
	gui.MaxDistance = 0
	gui.ResetOnSpawn = false
	gui.LightInfluence = 0
	gui.ClipsDescendants = false

	-- Layout: team chip / player name / chevron, stacked top to bottom.
	local teamChip = Instance.new("TextLabel")
	teamChip.Name = "TeamChip"
	teamChip.Size = UDim2.new(1, 0, 0.32, 0)
	teamChip.Position = UDim2.new(0, 0, 0, 0)
	teamChip.BackgroundColor3 = Color3.fromRGB(40, 40, 40)
	teamChip.BackgroundTransparency = 0.1
	teamChip.BorderSizePixel = 0
	teamChip.Font = Enum.Font.GothamBlack
	teamChip.Text = "TEAM"
	teamChip.TextScaled = true
	teamChip.TextColor3 = Color3.fromRGB(255, 255, 255)
	teamChip.TextStrokeTransparency = 0.4
	teamChip.TextStrokeColor3 = Color3.new(0, 0, 0)
	teamChip.Parent = gui
	local chipCorner = Instance.new("UICorner")
	chipCorner.CornerRadius = UDim.new(0, 6)
	chipCorner.Parent = teamChip

	local label = Instance.new("TextLabel")
	label.Name = "Name"
	label.Position = UDim2.new(0, 0, 0.35, 0)
	label.Size = UDim2.new(1, 0, 0.4, 0)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.GothamBold
	label.Text = ownerNameFor(kart)
	label.TextScaled = true
	label.TextColor3 = Color3.fromRGB(255, 255, 255)
	label.TextStrokeTransparency = 0.2
	label.TextStrokeColor3 = Color3.new(0, 0, 0)
	label.Parent = gui

	local chevron = Instance.new("TextLabel")
	chevron.Name = "Chevron"
	chevron.Position = UDim2.new(0, 0, 0.78, 0)
	chevron.Size = UDim2.new(1, 0, 0.22, 0)
	chevron.BackgroundTransparency = 1
	chevron.Font = Enum.Font.GothamBold
	chevron.Text = "▼"
	chevron.TextScaled = true
	chevron.TextStrokeTransparency = 0.2
	chevron.TextStrokeColor3 = Color3.new(0, 0, 0)
	chevron.Parent = gui

	local lp = Players.LocalPlayer
	local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
	gui.Parent = pg or body
	return gui, label, teamChip
end

local function paintForTeam(entry: Entry, teamId: string?)
	local color = Karts.teamColor(teamId)
	local chev = entry.gui:FindFirstChild("Chevron")
	if chev and chev:IsA("TextLabel") then chev.TextColor3 = color end
	entry.teamLabel.BackgroundColor3 = color
	entry.teamLabel.Text = if teamId and #teamId > 0 then teamId:upper() else "FFA"
	entry.teamLabel.TextColor3 = Color3.fromRGB(20, 20, 20)
end

local function attach(kart: Model)
	if entries[kart] then return end
	-- Skip only the local player's own kart; everyone else gets a label.
	if kart:GetAttribute("OwnerUserId") == localPlayer.UserId then return end
	local body = Karts.getBody(kart)
	if not body then return end

	local gui, label, teamLabel = buildGui(kart, body)
	local entry: Entry = {
		kart = kart,
		body = body,
		gui = gui,
		label = label,
		teamLabel = teamLabel,
		teamConn = kart:GetAttributeChangedSignal("TeamId"):Connect(function()
			local e = entries[kart]
			if e then paintForTeam(e, Karts.getTeam(kart)) end
		end),
	}
	entries[kart] = entry
	paintForTeam(entry, Karts.getTeam(kart))
end

function TeammateMarker.detach(kart: Model)
	local e = entries[kart]
	if not e then return end
	e.teamConn:Disconnect()
	if e.gui.Parent then e.gui:Destroy() end
	entries[kart] = nil
end

-- Re-scan every kart; used when the local player's own team flips.
local function rescanAll()
	if not kartsFolder then return end
	for _, kart in kartsFolder:GetChildren() do
		if kart:IsA("Model") then
			TeammateMarker.detach(kart)
			attach(kart)
		end
	end
end

local function watchLocalTeamChanges()
	if not kartsFolder then return end
	local function hookKart(kart: Model)
		if kart:GetAttribute("OwnerUserId") ~= localPlayer.UserId then return end
		kart:GetAttributeChangedSignal("TeamId"):Connect(rescanAll)
		rescanAll() -- local team may already be set before we hooked
	end
	for _, k in kartsFolder:GetChildren() do
		if k:IsA("Model") then hookKart(k) end
	end
	kartsFolder.ChildAdded:Connect(function(k)
		if k:IsA("Model") then hookKart(k) end
	end)
end

local function updateVisibility()
	local cam = Workspace.CurrentCamera
	if not cam then return end
	local lp = Players.LocalPlayer
	local localKart = lp and Karts.findByOwner(lp.UserId)
	local localBody = Karts.getBody(localKart)
	local localPos = localBody and localBody.Position or cam.CFrame.Position

	for _, e in entries do
		if not e.body.Parent then
			TeammateMarker.detach(e.kart)
			continue
		end
		-- Always visible, EXCEPT a cloaked teammate: this billboard is AlwaysOnTop
		-- and would betray an invisible kart's position through walls.
		e.gui.Enabled = not Karts.isCloaked(e.kart)
	end
end

function TeammateMarker.start()
	kartsFolder = Workspace:WaitForChild("Karts") :: Folder

	for _, c in kartsFolder:GetChildren() do
		if c:IsA("Model") then attach(c) end
	end
	kartAddedConn = kartsFolder.ChildAdded:Connect(function(c)
		if c:IsA("Model") then attach(c) end
	end)
	kartRemovedConn = kartsFolder.ChildRemoved:Connect(function(c)
		if c:IsA("Model") then TeammateMarker.detach(c) end
	end)

	watchLocalTeamChanges()

	-- Visibility loop, capped to ~20Hz.
	local accum = 0
	local interval = 1 / VISIBILITY_HZ
	heartbeatConn = RunService.Heartbeat:Connect(function(dt)
		accum += dt
		if accum < interval then return end
		accum = 0
		updateVisibility()
	end)
end

function TeammateMarker.stop()
	if heartbeatConn then heartbeatConn:Disconnect(); heartbeatConn = nil end
	if kartAddedConn then kartAddedConn:Disconnect(); kartAddedConn = nil end
	if kartRemovedConn then kartRemovedConn:Disconnect(); kartRemovedConn = nil end
	for k, _ in entries do TeammateMarker.detach(k) end
end

return TeammateMarker
