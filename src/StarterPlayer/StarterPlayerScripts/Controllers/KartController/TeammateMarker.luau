--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: TeammateMarker
--[[ Client-only nameplate marker over each teammate's kart. Team source: kart Model `TeamId` attribute. ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Scripts = ReplicatedStorage:WaitForChild("Scripts")
local Karts = require(Scripts:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Karts"))
local MatchLayer = require(Scripts:WaitForChild("MatchLayer"))
local MatchScene = require(Scripts:WaitForChild("MatchScene"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Zones = Import("Scripts/Zones")
local PlayerState = Import("PlayerState")

local TeammateMarker = {}

local DUMMY_NEAR_STUDS = 100 -- practice dummies: nameplate appears within this range
local STUDS_OFFSET_Y = 5
local VISIBILITY_HZ = 20
local FOLDER_NAME = "TeammateMarkers"
local SHOWCASE_HIDDEN_ATTR = "ShowcaseHidden"

local localPlayer = Players.LocalPlayer
assert(localPlayer, "TeammateMarker must run on a client")

type Entry = {
	kart: Model,
	body: BasePart,
	gui: BillboardGui,
	label: TextLabel,
	teamLabel: TextLabel,
	isDummy: boolean,
	teamConn: RBXScriptConnection,
}

local entries: { [Model]: Entry } = {}
local showcaseConns: { [Model]: RBXScriptConnection } = {}
local folder: Folder? = nil
local heartbeatConn: RBXScriptConnection? = nil
local kartObserveStop: (() -> ())? = nil
local teamObserveStop: (() -> ())? = nil

local function markerFolder(): Instance?
	if folder and folder.Parent then return folder end
	local pg = localPlayer:FindFirstChildOfClass("PlayerGui")
	if not pg then return nil end
	local existing = pg:FindFirstChild(FOLDER_NAME)
	if existing then
		folder = existing :: Folder
	else
		local f = Instance.new("Folder")
		f.Name = FOLDER_NAME
		f.Parent = pg
		folder = f
	end
	return folder
end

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

	gui.Parent = markerFolder() or body
	return gui, label, teamChip
end

local function paintForTeam(entry: Entry, teamId: string?)
	if entry.isDummy then return end -- dummies show a plain "DUMMY" label, no team chip
	local color = Karts.teamColor(teamId)
	local chev = entry.gui:FindFirstChild("Chevron")
	if chev and chev:IsA("TextLabel") then chev.TextColor3 = color end
	entry.teamLabel.BackgroundColor3 = color
	entry.teamLabel.Text = Karts.teamLabel(teamId)
	entry.teamLabel.TextColor3 = Color3.fromRGB(20, 20, 20)
end

local function attach(kart: Model)
	if entries[kart] then return end
	-- Skip only the local player's own kart; everyone else gets a label.
	if kart:GetAttribute("OwnerUserId") == localPlayer.UserId then return end
	-- Karts cut from the victory shot keep existing; ShowcasePrep hides the model, but this
	-- billboard lives under PlayerGui so nothing else would take it down.
	if kart:GetAttribute(SHOWCASE_HIDDEN_ATTR) == true then return end
	local body = Karts.getBody(kart)
	if not body then return end

	local isDummy = kart:GetAttribute("IsTrainingDummy") == true
	local gui, label, teamLabel = buildGui(kart, body)
	if isDummy then
		-- Practice dummy: drop the team chip / player name / chevron for a single clean badge.
		teamLabel.Visible = false
		local chev = gui:FindFirstChild("Chevron")
		if chev and chev:IsA("TextLabel") then chev.Visible = false end
		label.Text = "🎯 DUMMY"
		label.Position = UDim2.new(0.12, 0, 0.28, 0)
		label.Size = UDim2.new(0.76, 0, 0.44, 0)
		label.BackgroundColor3 = Color3.fromRGB(26, 26, 32)
		label.BackgroundTransparency = 0.1
		label.Font = Enum.Font.GothamBlack
		label.TextColor3 = Color3.fromRGB(255, 208, 92)
		label.TextStrokeTransparency = 0.35
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 10)
		corner.Parent = label
		local stroke = Instance.new("UIStroke")
		stroke.Color = Color3.fromRGB(255, 208, 92)
		stroke.Thickness = 2
		stroke.Transparency = 0.15
		stroke.Parent = label
		local pad = Instance.new("UIPadding")
		pad.PaddingLeft = UDim.new(0, 10)
		pad.PaddingRight = UDim.new(0, 10)
		pad.Parent = label
	end
	local entry: Entry = {
		kart = kart,
		body = body,
		gui = gui,
		label = label,
		teamLabel = teamLabel,
		isDummy = isDummy,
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
	for _, kart in MatchScene.eachKart() do
		TeammateMarker.detach(kart)
		attach(kart)
	end
end

local function watchLocalTeamChanges()
	local function hookKart(kart: Model)
		if kart:GetAttribute("OwnerUserId") ~= localPlayer.UserId then return end
		kart:GetAttributeChangedSignal("TeamId"):Connect(rescanAll)
		rescanAll() -- local team may already be set before we hooked
	end
	teamObserveStop = MatchScene.observeKarts(hookKart, function() end)
end

local function updateVisibility()
	local cam = Workspace.CurrentCamera
	if not cam then return end
	local lp = Players.LocalPlayer
	local localKart = lp and Karts.findByOwner(lp.UserId)
	local localBody = Karts.getBody(localKart)
	local localPos = localBody and localBody.Position or cam.CFrame.Position

	local zone = PlayerState.get()
	local zoneAllows = Zones.isKarting(zone) or zone == Zones.Zone.Spectate

	local viewLayer = MatchLayer.viewLayer(lp)
	for _, e in entries do
		if not e.body.Parent then
			TeammateMarker.detach(e.kart)
			continue
		end
		if not zoneAllows then
			e.gui.Enabled = false
			continue
		end
		-- Hidden for a kart on a different match layer (this billboard lives under PlayerGui, so
		-- LayerVisibilityController never touches it) or a cloaked teammate (AlwaysOnTop would
		-- betray an invisible kart's position through walls).
		local show = MatchLayer.shares(MatchLayer.kartLayer(e.kart), viewLayer)
			and not Karts.isCloaked(e.kart)
		-- Dummies only label up close so the practice range isn't cluttered from afar.
		if show and e.isDummy then
			show = (e.body.Position - localPos).Magnitude <= DUMMY_NEAR_STUDS
		end
		e.gui.Enabled = show
	end
end

local function onKart(kart: Model)
	showcaseConns[kart] = kart:GetAttributeChangedSignal(SHOWCASE_HIDDEN_ATTR):Connect(function()
		if kart:GetAttribute(SHOWCASE_HIDDEN_ATTR) == true then
			TeammateMarker.detach(kart)
		else
			attach(kart)
		end
	end)
	attach(kart)
end

local function onKartGone(kart: Model)
	local c = showcaseConns[kart]
	if c then
		c:Disconnect()
		showcaseConns[kart] = nil
	end
	TeammateMarker.detach(kart)
end

function TeammateMarker.start()
	-- Karts live in per-match scenes (MatchScene); track them all (present + future matches).
	kartObserveStop = MatchScene.observeKarts(onKart, onKartGone)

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
	if kartObserveStop then kartObserveStop(); kartObserveStop = nil end
	if teamObserveStop then teamObserveStop(); teamObserveStop = nil end
	for k, c in showcaseConns do
		c:Disconnect()
		showcaseConns[k] = nil
	end
	for k, _ in entries do TeammateMarker.detach(k) end
	if folder then folder:Destroy(); folder = nil end
end

return TeammateMarker
