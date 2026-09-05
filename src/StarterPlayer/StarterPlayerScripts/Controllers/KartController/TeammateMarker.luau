--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: TeammateMarker
--[[@description:
	Client-only nameplate over every other kart, cloned from the authored
	ReplicatedStorage.Assets.Templates.Nameplate. Team source: kart Model `TeamId` attribute.
	Settings > Interface > Hide Racer Names (`Setting_HideNames`) takes every one of them down.
	Every kart's name reads at any range; teammates additionally read THROUGH the map (Friend
	gradient, AlwaysOnTop) while an enemy plate stays occluded by geometry. Practice dummies are the
	one near-only plate.

	The plate carries three things: the name, the driver's WIN STREAK, and the rack they are carrying,
	read off the kart's own Ability1..3 attributes. Streak and rack are one OPENING reveal -- up from
	the moment the grid forms until REVEAL_SECONDS past GO, then gone for the rest of the race. None of
	it is ever built over your own kart: this is what the OTHERS see.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Scripts = ReplicatedStorage:WaitForChild("Scripts")
local Karts = require(Scripts:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Karts"))
local MatchLayer = require(Scripts:WaitForChild("MatchLayer"))
local MatchScene = require(Scripts:WaitForChild("MatchScene"))
local Enums = require(Scripts:WaitForChild("Enums"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local DisplayName = Import("Scripts/DisplayName")
local Zones = Import("Scripts/Zones")
local PlayerState = Import("PlayerState")
local Conns = Import("Conns")
local AbilityCard = Import("AbilityCard")
local AbilityConfigs = require(Scripts:WaitForChild("Abilities"))
local AbilitySkinConfig = Import("Config/AbilitySkinConfig")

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
-- The rack rides the kart (AbilityService.stampLoadout), which is the only channel that reaches a
-- client who is not the driver.
local ABILITY_ATTR = { "Ability1", "Ability2", "Ability3" }
-- How long the reveal stays up past the release: long enough to read three cards, gone before the
-- first corner. It opens the moment the grid forms (Loading), not at "3" -- the karts sit there for a
-- beat before the countdown and that beat is free reading time.
local REVEAL_SECONDS = 5
-- The rack hangs off the bottom of the plate, which at rest is right on the kart's roof. Lift the
-- whole plate while it is up so the cards read against sky instead of bodywork.
local REVEAL_LIFT_STUDS = 2.5
local STREAK_ATTR = "WinStreak" -- DataService publishes it on the Player; every client can read it
-- Settings > Interface. Opt-in, so an unstamped attribute leaves every plate up. Dummies keep theirs:
-- the target marker is not a racer's name.
local HIDE_PREF = "Setting_HideNames"

local localPlayer = Players.LocalPlayer
assert(localPlayer, "TeammateMarker must run on a client")

type Slot = { frame: Frame, icon: ImageLabel?, name: TextLabel? }

type Entry = {
	kart: Model,
	body: BasePart,
	gui: BillboardGui,
	label: TextLabel,
	friend: UIGradient,
	enemy: UIGradient,
	isDummy: boolean,
	bar: Frame?,
	slots: { Slot },
	streak: GuiObject?,
	streakLabel: TextLabel?,
	streakCount: number,
	baseSize: UDim2,
	growth: number,
	lift: number,
	teamConn: RBXScriptConnection,
	conns: { RBXScriptConnection },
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

type Plate = {
	gui: BillboardGui,
	label: TextLabel,
	friend: UIGradient,
	enemy: UIGradient,
	bar: Frame?,
	slots: { Slot },
	streak: GuiObject?,
	streakLabel: TextLabel?,
}

-- The three cards are clones of one another -- same name, same LayoutOrder -- so the order they come
-- back in says nothing about the order they are DRAWN in. Their authored X is what does.
local function abilitySlots(bar: Frame): { Slot }
	local out: { Slot } = {}
	for _, child in bar:GetChildren() do
		if child:IsA("Frame") and child.Name == "Ability" then
			local icon = child:FindFirstChild("AbilityIcon", true)
			local name = child:FindFirstChild("Ability", true)
			table.insert(out, {
				frame = child,
				icon = if icon and icon:IsA("ImageLabel") then icon else nil,
				name = if name and name:IsA("TextLabel") then name else nil,
			})
		end
	end
	table.sort(out, function(a, b)
		return a.frame.Position.X.Scale < b.frame.Position.X.Scale
	end)
	return out
end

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

	local barChild = gui:FindFirstChild("AbilityBar")
	local bar = if barChild and barChild:IsA("Frame") then barChild else nil
	local streakChild = gui:FindFirstChild("Streak")
	local streak = if streakChild and streakChild:IsA("GuiObject") then streakChild else nil
	local streakLabel = streak and streak:FindFirstChild("Level", true)
	if bar then
		bar.Visible = false
	end
	if streak then
		streak.Visible = false
	end
	return {
		gui = gui,
		label = label,
		friend = friend,
		enemy = enemy,
		bar = bar,
		slots = if bar then abilitySlots(bar) else {},
		streak = streak,
		streakLabel = if streakLabel and streakLabel:IsA("TextLabel") then streakLabel else nil,
	}
end

-- Their rack, in THEIR art: the icon and tier come off the base ability, never AbilityIcon, which
-- resolves an ability through the LOCAL player's equipped skins -- our Tomato over their Slime Throw.
local function fillAbilities(entry: Entry)
	for i, slot in entry.slots do
		local raw = entry.kart:GetAttribute(ABILITY_ATTR[i])
		local abilityId = if type(raw) == "string" and raw ~= "" then raw else nil
		slot.frame.Visible = abilityId ~= nil
		if not abilityId then
			continue
		end
		local cfg = AbilityConfigs.get(abilityId)
		if slot.icon then
			slot.icon.Image = (cfg and cfg.Image) or ""
		end
		if slot.name then
			slot.name.Text = (cfg and cfg.Name) or abilityId
		end
		-- Painted, not scrolled: a tier ramp travelling on three cards over every kart on the grid is
		-- a per-frame cost for art that is on screen for five seconds.
		AbilityCard.paint(slot.frame, AbilitySkinConfig.rarityOf(abilityId, nil))
	end
end

-- A bot owns no profile, so it wears no streak rather than a made-up one.
local function fillStreak(entry: Entry)
	local streak = entry.streak
	if not streak then
		return
	end
	local uid = entry.kart:GetAttribute("OwnerUserId")
	local owner = if type(uid) == "number" and uid > 0 then Players:GetPlayerByUserId(uid) else nil
	local count = if owner then tonumber(owner:GetAttribute(STREAK_ATTR)) or 0 else 0
	entry.streakCount = count
	if entry.streakLabel then
		entry.streakLabel.Text = tostring(count)
	end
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
local function applyOffset(entry: Entry)
	local halfHeight = entry.baseSize.Y.Scale * 0.5
	entry.gui.StudsOffsetWorldSpace =
		Vector3.new(0, STUDS_OFFSET_Y + entry.lift - halfHeight + halfHeight * entry.growth, 0)
end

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
	applyOffset(entry)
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
		bar = plate.bar,
		slots = plate.slots,
		streak = plate.streak,
		streakLabel = plate.streakLabel,
		streakCount = 0,
		baseSize = plate.gui.Size,
		growth = 1,
		lift = 0,
		conns = {},
		teamConn = kart:GetAttributeChangedSignal("TeamId"):Connect(function()
			local e = entries[kart]
			if e then paint(e) end
		end),
	}
	entries[kart] = entry
	paint(entry)
	if not isDummy then
		-- The rack is stamped during the spawn, which can land after the model is parented, so the
		-- cards fill on the attribute rather than on the frame the plate is built.
		for _, attr in ABILITY_ATTR do
			table.insert(entry.conns, kart:GetAttributeChangedSignal(attr):Connect(function()
				fillAbilities(entry)
			end))
		end
		fillAbilities(entry)
		local uid = kart:GetAttribute("OwnerUserId")
		local owner = if type(uid) == "number" and uid > 0 then Players:GetPlayerByUserId(uid) else nil
		if owner then
			-- A win lands mid-session, and the plate outlives the race that moved it.
			table.insert(entry.conns, owner:GetAttributeChangedSignal(STREAK_ATTR):Connect(function()
				fillStreak(entry)
			end))
		end
		fillStreak(entry)
	end
end

function TeammateMarker.detach(kart: Model)
	local e = entries[kart]
	if not e then return end
	e.teamConn:Disconnect()
	for _, c in e.conns do
		c:Disconnect()
	end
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

-- Are we inside the opening of a race? Two answers, because they cover different halves of it: the
-- phase covers the grid before the lights (CountdownEndsAt does not exist yet), and the release
-- instant -- the same clock the 3-2-1 overlay is anchored to -- covers the run-off after GO, on every
-- client at once. No scene (lobby, training) means no reveal.
local function racksShown(): boolean
	local layer = MatchLayer.perceivedLayer(localPlayer)
	local scene = if layer ~= "" then MatchScene.scene(layer) else nil
	if not scene then
		return false
	end
	local phase = scene:GetAttribute("Phase")
	if phase == Enums.Phase.Loading or phase == Enums.Phase.Countdown then
		return true
	end
	local releaseAt = scene:GetAttribute("CountdownEndsAt")
	if typeof(releaseAt) ~= "number" then
		return false
	end
	return workspace:GetServerTimeNow() <= releaseAt + REVEAL_SECONDS
end

local function updateVisibility()
	local lp = Players.LocalPlayer
	local zone = PlayerState.get()
	local zoneAllows = Zones.isKarting(zone) or zone == Zones.Zone.Spectate

	local viewLayer = MatchLayer.viewLayer(lp)
	local hideNames = lp:GetAttribute(HIDE_PREF) == true
	local racks = racksShown()
	local camera = workspace.CurrentCamera
	local eye = if camera then camera.CFrame.Position else nil
	for _, e in entries do
		if not e.body.Parent then
			TeammateMarker.detach(e.kart)
			continue
		end
		if not zoneAllows or (hideNames and not e.isDummy) then
			e.gui.Enabled = false
			continue
		end
		-- Hidden for a kart on a different match layer (this billboard lives under PlayerGui, so
		-- LayerVisibilityController never touches it) or a cloaked teammate (AlwaysOnTop would
		-- betray an invisible kart's position through walls).
		-- Range is BillboardGui.MaxDistance's job (see paint), not this loop's.
		e.gui.Enabled = MatchLayer.perceives(MatchLayer.kartLayer(e.kart), viewLayer)
			and not Karts.isCloaked(e.kart)
		local showRack = racks and not e.isDummy
		if e.bar then
			e.bar.Visible = showRack
		end
		if e.streak then
			e.streak.Visible = showRack and e.streakCount > 0
		end
		local lift = if showRack then REVEAL_LIFT_STUDS else 0
		if e.lift ~= lift then
			e.lift = lift
			applyOffset(e)
		end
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
