--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: TeammateMarker
--[[
	Client-only nameplate marker over each teammate's kart.

	Behavior:
	  * For every kart in workspace.Karts whose TeamId matches the
	    local player's TeamId (and isn't the local player's own kart),
	    attaches a BillboardGui above the Body showing a ▼ chevron and
	    the teammate's player name in the team color.
	  * Visibility rule (per the design): markers are hidden when the
	    teammate is close AND on-screen, shown when far OR off-camera —
	    so they help you re-find a teammate without cluttering the
	    foreground during pack racing.
	  * Re-evaluates on TeamId attribute change so an in-match team
	    swap (or our test GUI) updates instantly.

	Team source-of-truth: kart Model `TeamId` attribute (string).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Karts = require(game:GetService("ReplicatedStorage")
	:WaitForChild("Shared"):WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Karts"))

local TeammateMarker = {}

-- Distance under which a teammate's marker hides IF they are also
-- visible on-screen. Beyond this, marker shows regardless of camera.
local NEAR_HIDE_STUDS = 60
-- Vertical offset above the body for the billboard.
local STUDS_OFFSET_Y = 5
-- Re-check visibility this often (Heartbeat is plenty).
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

	-- Layout: 0..30% team chip, 30..70% player name, 70..100% chevron.
	-- Chip has a tinted background so the team reads instantly even
	-- across crowded screens; name stays white for contrast.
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
	-- Chevron tinted to team color so the arrow above the kart reads
	-- as the team marker even when the chip is off-frame.
	local chev = entry.gui:FindFirstChild("Chevron")
	if chev and chev:IsA("TextLabel") then chev.TextColor3 = color end
	-- The chip is the explicit team indicator: solid background +
	-- visible team name text. Falls back to neutral gray + "FFA" so
	-- non-teamed players still show *something* legible.
	entry.teamLabel.BackgroundColor3 = color
	entry.teamLabel.Text = if teamId and #teamId > 0 then teamId:upper() else "FFA"
	-- Black text on bright team colors reads better than white-on-red.
	entry.teamLabel.TextColor3 = Color3.fromRGB(20, 20, 20)
end

local function attach(kart: Model)
	if entries[kart] then return end
	-- Skip only the LOCAL player's own kart (you don't need a label
	-- over your own head). Everyone else gets a team-colored label so
	-- you can see at a glance who's on your side and who isn't.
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
			-- Repaint on team change. Color drives ally/enemy read.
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

-- Re-scan every kart against the local player's current team. Used
-- when the LOCAL player's team changes (their TeamId attribute flips).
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
	-- The local player's own kart might appear/disappear, so listen on
	-- the folder for ChildAdded too: when it lands, hook its TeamId
	-- changed signal to trigger a global rescan.
	if not kartsFolder then return end
	local function hookKart(kart: Model)
		if kart:GetAttribute("OwnerUserId") ~= localPlayer.UserId then return end
		kart:GetAttributeChangedSignal("TeamId"):Connect(rescanAll)
		-- Also trigger an immediate rescan because the local team may
		-- have already been set before we hooked.
		rescanAll()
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
		-- Always visible — team awareness matters more than screen real
		-- estate. (Prior distance/off-screen gating made it hard to read
		-- who's on your team during pack racing.) EXCEPT a cloaked teammate:
		-- this billboard is AlwaysOnTop and would betray an invisible kart's
		-- position through walls.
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

	-- Visibility loop. Cheap (one distance + one WorldToViewport per
	-- teammate), but cap to ~20Hz so we don't burn frames.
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
