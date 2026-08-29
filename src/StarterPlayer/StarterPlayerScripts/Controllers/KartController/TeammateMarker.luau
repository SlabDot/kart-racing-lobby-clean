--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: TeammateMarker
--[[@description:
	Client-only nameplate over every other kart, cloned from the authored
	ReplicatedStorage.Assets.Templates.Nameplate. Team source: kart Model `TeamId` attribute.
	Every kart's name reads at any range; teammates additionally read THROUGH the map (Friend
	gradient, AlwaysOnTop) while an enemy plate stays occluded by geometry. Practice dummies are the
	one near-only plate.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Scripts = ReplicatedStorage:WaitForChild("Scripts")
local Karts = require(Scripts:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Karts"))
local MatchLayer = require(Scripts:WaitForChild("MatchLayer"))
local MatchScene = require(Scripts:WaitForChild("MatchScene"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local DisplayName = Import("Scripts/DisplayName")
local Zones = Import("Scripts/Zones")
local PlayerState = Import("PlayerState")
local Conns = Import("Conns")

local TeammateMarker = {}

local DUMMY_NEAR_STUDS = 100 -- practice dummies only: a training field of 🎯 plates is noise, not info
local STUDS_OFFSET_Y = 5
-- The authored plate is sized in STUDS, so on screen it shrinks with distance like anything else in
-- the world -- at race spacing a name is a smudge. Past FULL_SIZE_STUDS the plate is grown by the
-- same factor it would have shrunk, holding a constant on-screen size out to the growth ceiling.
local FULL_SIZE_STUDS = 70
local MAX_PLATE_GROWTH = 9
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
	friend: UIGradient,
	enemy: UIGradient,
	isDummy: boolean,
	baseSize: UDim2,
	growth: number,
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
	-- Player display name, else the AI racer's rolled one. The model name is the last resort and reads
	-- as "Kart3" over someone's head, which is the tell the persona exists to remove.
	local display = DisplayName.forKart(kart)
	return display or kart.Name
end

type Plate = { gui: BillboardGui, label: TextLabel, friend: UIGradient, enemy: UIGradient }

local function buildPlate(kart: Model, body: BasePart): Plate?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	local tpl = templates and templates:FindFirstChild("Nameplate")
	if not (tpl and tpl:IsA("BillboardGui")) then
		warn("[TeammateMarker] missing ReplicatedStorage.Assets.Templates.Nameplate")
		return nil
	end

	local gui = tpl:Clone()
	local labelChild = gui:FindFirstChild("Username")
	local label = if labelChild and labelChild:IsA("TextLabel") then labelChild else nil
	local friendChild = label and label:FindFirstChild("Friend")
	local friend = if friendChild and friendChild:IsA("UIGradient") then friendChild else nil
	local enemyChild = label and label:FindFirstChild("Enemy")
	local enemy = if enemyChild and enemyChild:IsA("UIGradient") then enemyChild else nil
	if not (label and friend and enemy) then
		gui:Destroy()
		warn("[TeammateMarker] Nameplate template needs Username -> Friend/Enemy gradients")
		return nil
	end
	
	gui.Name = "TeammateMarker"
	gui.Adornee = body
	-- Out of the hit test entirely — Active alone only covers the root. See NameTagController.
	gui.Active = false
	for _, d in gui:GetDescendants() do
		if d:IsA("GuiObject") then
			d.Interactable = false
		end
	end
	gui.StudsOffsetWorldSpace = Vector3.new(0, STUDS_OFFSET_Y, 0)
	gui.ResetOnSpawn = false
	DisplayName.fit(label)
	label.Text = ownerNameFor(kart)
	gui.Parent = markerFolder() or body
	return { gui = gui, label = label, friend = friend, enemy = enemy }
end

local function paint(entry: Entry)
	local ally = not entry.isDummy and Karts.areAllies(Karts.findByOwner(localPlayer.UserId), entry.kart)
	entry.friend.Enabled = ally
	entry.enemy.Enabled = not ally
	entry.gui.MaxDistance = if entry.isDummy then DUMMY_NEAR_STUDS else math.huge
	-- Teammates read through the map; an enemy plate popping through walls would give their position away.
	entry.gui.AlwaysOnTop = ally
end

-- Keeping the plate's BOTTOM edge where it sits at native size, so a grown plate rises off the kart
-- instead of swallowing it.
local function resize(entry: Entry, growth: number)
	if math.abs(growth - entry.growth) < 0.02 then
		return
	end
	entry.growth = growth
	local base = entry.baseSize
	entry.gui.Size = UDim2.new(
		base.X.Scale * growth, base.X.Offset * growth,
		base.Y.Scale * growth, base.Y.Offset * growth
	)
	local halfHeight = base.Y.Scale * 0.5
	entry.gui.StudsOffsetWorldSpace = Vector3.new(0, STUDS_OFFSET_Y - halfHeight + halfHeight * growth, 0)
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

	local plate = buildPlate(kart, body)
	if not plate then return end

	local isDummy = kart:GetAttribute("IsTrainingDummy") == true
	if isDummy then plate.label.Text = "🎯 DUMMY" end

	local entry: Entry = {
		kart = kart,
		body = body,
		gui = plate.gui,
		label = plate.label,
		friend = plate.friend,
		enemy = plate.enemy,
		isDummy = isDummy,
		baseSize = plate.gui.Size,
		growth = 1,
		teamConn = kart:GetAttributeChangedSignal("TeamId"):Connect(function()
			local e = entries[kart]
			if e then paint(e) end
		end),
	}
	entries[kart] = entry
	paint(entry)
end

function TeammateMarker.detach(kart: Model)
	local e = entries[kart]
	if not e then return end
	e.teamConn:Disconnect()
	if e.gui.Parent then e.gui:Destroy() end
	entries[kart] = nil
end

-- Friend/enemy is relative to the local kart, so a flip of our own team repaints every plate.
local function rescanAll()
	for _, entry in entries do
		paint(entry)
	end
end

local function watchLocalTeamChanges()
	local function hookKart(kart: Model)
		if kart:GetAttribute("OwnerUserId") ~= localPlayer.UserId then return end
		Conns.instance(kart, kart:GetAttributeChangedSignal("TeamId"):Connect(rescanAll))
		rescanAll() -- local team may already be set before we hooked
	end
	teamObserveStop = MatchScene.observeKarts(hookKart, function() end)
end

local function updateVisibility()
	local lp = Players.LocalPlayer
	local zone = PlayerState.get()
	local zoneAllows = Zones.isKarting(zone) or zone == Zones.Zone.Spectate

	local viewLayer = MatchLayer.viewLayer(lp)
	local camera = workspace.CurrentCamera
	local eye = if camera then camera.CFrame.Position else nil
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
		-- Range is BillboardGui.MaxDistance's job (see paint), not this loop's.
		e.gui.Enabled = MatchLayer.perceives(MatchLayer.kartLayer(e.kart), viewLayer)
			and not Karts.isCloaked(e.kart)
		if e.gui.Enabled and eye and not e.isDummy then
			resize(e, math.clamp((e.body.Position - eye).Magnitude / FULL_SIZE_STUDS, 1, MAX_PLATE_GROWTH))
		end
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
