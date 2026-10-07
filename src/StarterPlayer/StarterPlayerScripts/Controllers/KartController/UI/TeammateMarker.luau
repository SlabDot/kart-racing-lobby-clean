--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: TeammateMarker
--[[@description:
	Client-only nameplate over every OTHER kart, cloned from Assets.Templates.Nameplate: the name at
	any range, plus the driver's win streak and rack as one reveal that closes REVEAL_SECONDS past GO.
	A teammate's plate reads through the map, an enemy's stays occluded. Off via Setting_HideNames.
]]

local Players = game:GetService("Players")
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
local Loop = Import("Loop")
local PropAnim = Import("PropAnim")

local TeammateMarker = {}

local DUMMY_NEAR_STUDS = 100 -- practice dummies only: a training field of 🎯 plates is noise, not info
local STUDS_OFFSET_Y = 5
-- The authored plate is sized in STUDS, so it shrinks with distance and a name at race spacing is a
-- smudge. Past FULL_SIZE_STUDS it is grown by the factor it would have shrunk, up to the ceiling.
local FULL_SIZE_STUDS = 70
local MAX_PLATE_GROWTH = 9
local VISIBILITY_HZ = 20
local PERF_HZ = 10 -- phones: the plate is a name, and it can lag the kart by a frame
local FOLDER_NAME = "TeammateMarkers"
local SHOWCASE_HIDDEN_ATTR = "ShowcaseHidden"
-- Stamped on the kart by AbilityService.stampLoadout: the only channel that reaches a non-driver.
local ABILITY_ATTR = { "Ability1", "Ability2", "Ability3" }
-- Long enough to read three cards, gone before the first corner. Opens at Loading, not at "3".
local REVEAL_SECONDS = 5
-- The rack hangs below the plate, which rests on the roof: lift it so the cards read against sky.
local REVEAL_LIFT_STUDS = 2.5
local STREAK_ATTR = "WinStreak" -- DataService publishes it on the Player; every client can read it
-- Opt-in, so an unstamped attribute leaves every plate up. Dummies keep theirs -- not a racer's name.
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
	shown: boolean?,
	rack: boolean?,
	standIn: (BasePart | false)?,
	teamConn: RBXScriptConnection,
	conns: { RBXScriptConnection },
}

local entries: { [Model]: Entry } = {}
local template: BillboardGui? = nil
local showcaseConns: { [Model]: RBXScriptConnection } = {}
local folder: Folder? = nil
local loop: { stop: () -> () }? = nil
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
	-- The model name is the last resort: it reads as "Kart3" over a head, which the persona exists to hide.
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

-- The three cards share a name AND a LayoutOrder, so child order says nothing: their authored X does.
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

local function nameplateTemplate(): BillboardGui?
	if template then
		return template
	end
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	local tpl = templates and templates:FindFirstChild("Nameplate")
	if not (tpl and tpl:IsA("BillboardGui")) then
		warn("[TeammateMarker] missing ReplicatedStorage.Assets.Templates.Nameplate")
		return nil
	end
	template = tpl :: BillboardGui
	return template
end

local function buildPlate(kart: Model, body: BasePart): Plate?
	local tpl = nameplateTemplate()
	if not tpl then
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

-- Off the base ability, never AbilityIcon: that resolves through the LOCAL player's equipped skins,
-- which paints our Tomato over their Slime Throw.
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
		-- Painted, not scrolled: a travelling ramp is a per-frame cost for art that lasts five seconds.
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
	-- The reveal is latched, so a streak that lands while it is up has to push its own visibility.
	if entry.rack then
		streak.Visible = count > 0
	end
end

-- The own kart as the observer handed it: the owner index hears of a new kart on the same deferred signal,
-- so a repaint that asked it first read "no kart, no allies" and painted a teammate as an enemy for good.
local myKart: Model? = nil

local function paint(entry: Entry)
	local mine = if myKart and myKart.Parent then myKart else Karts.findByOwner(localPlayer.UserId)
	local ally = not entry.isDummy and Karts.areAllies(mine, entry.kart)
	entry.friend.Enabled = ally
	entry.enemy.Enabled = not ally
	entry.gui.MaxDistance = if entry.isDummy then DUMMY_NEAR_STUDS else math.huge
	-- Teammates read through the map; an enemy plate popping through walls would give their position away.
	entry.gui.AlwaysOnTop = ally
end

-- Holds the plate's BOTTOM edge at its native spot, so a grown plate rises instead of swallowing the kart.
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
	if kart:GetAttribute("OwnerUserId") == localPlayer.UserId then return end
	-- ShowcasePrep only hides the model; this billboard lives under PlayerGui, out of its reach.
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
		-- The stamp can land after the model parents, so the cards fill on the attribute, not on build.
		for _, attr in ABILITY_ATTR do
			table.insert(entry.conns, kart:GetAttributeChangedSignal(attr):Connect(function()
				fillAbilities(entry)
			end))
		end
		fillAbilities(entry)
		local uid = kart:GetAttribute("OwnerUserId")
		local owner = if type(uid) == "number" and uid > 0 then Players:GetPlayerByUserId(uid) else nil
		if owner then
			table.insert(entry.conns, Conns.player(owner, owner:GetAttributeChangedSignal(STREAK_ATTR)
				:Connect(function()
					fillStreak(entry)
				end)))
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
		myKart = kart
		Conns.instance(kart, kart:GetAttributeChangedSignal("TeamId"):Connect(rescanAll))
		rescanAll() -- local team may already be set before we hooked
	end
	teamObserveStop = MatchScene.observeKarts(hookKart, function() end)
end

-- Two tests because they cover different halves: the phase covers the grid before the lights (there is
-- no CountdownEndsAt yet), the release instant covers the run-off after GO, on every client at once.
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

local function setShown(e: Entry, on: boolean)
	if e.shown ~= on then
		e.shown = on
		e.gui.Enabled = on
	end
end

local function setRack(e: Entry, on: boolean)
	if e.rack == on then
		return
	end
	e.rack = on
	if e.bar then
		e.bar.Visible = on
	end
	if e.streak then
		e.streak.Visible = on and e.streakCount > 0
	end
	e.lift = if on then REVEAL_LIFT_STUDS else 0
	applyOffset(e)
end

-- A roll copy or wreck ragdoll draws the kart somewhere else; `false` hides the plate while nothing does.
function TeammateMarker.follow(kart: Model, part: BasePart | false)
	local e = entries[kart]
	if not e then return end
	e.standIn = part
	e.gui.Adornee = if part then part else e.body
	if part == false then setShown(e, false) end
end

-- Only the stand-in that is still current lets go, so a wreck taking over a roll keeps its own.
function TeammateMarker.unfollow(kart: Model, part: BasePart | false)
	local e = entries[kart]
	if not e or e.standIn ~= part then return end
	e.standIn = nil
	e.gui.Adornee = e.body
end

-- Per kart this is attribute reads and writes skipped unless the value changed: a grid of sixteen
-- otherwise rewrote three GuiObject properties each, twenty times a second, all unchanged.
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
			setShown(e, false)
			continue
		end
		-- LayerVisibilityController never reaches a PlayerGui billboard, and AlwaysOnTop would betray a
		-- cloaked teammate through walls. Range stays BillboardGui.MaxDistance's job (see paint).
		local standIn = e.standIn
		local shown = standIn ~= false and MatchLayer.perceives(MatchLayer.kartLayer(e.kart), viewLayer)
			and not Karts.isCloaked(e.kart)
		setShown(e, shown)
		setRack(e, racks and not e.isDummy)
		if shown and eye and not e.isDummy then
			local anchor: BasePart = if standIn then standIn :: BasePart else e.body
			resize(e, math.clamp((anchor.Position - eye).Magnitude / FULL_SIZE_STUDS, 1, MAX_PLATE_GROWTH))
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
	-- A thin bot grafted late (layer not perceived yet on join) was plated on its parked probe: rebuild on the real Body.
	Conns.instance(kart, kart:GetAttributeChangedSignal("_visualGrafted"):Connect(function()
		task.defer(function()
			if entries[kart] then
				TeammateMarker.detach(kart)
			end
			if kart.Parent then
				attach(kart)
			end
		end)
	end))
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
	kartObserveStop = MatchScene.observeKarts(onKart, onKartGone)

	watchLocalTeamChanges()

	-- Parked while there is no plate to draw, instead of a Heartbeat that early-returns in the lobby, the
	-- garage and every menu for the session. Loop labels the body for the profiler.
	loop = Loop.every(1 / (if PropAnim.perf() then PERF_HZ else VISIBILITY_HZ), updateVisibility, {
		active = function()
			return next(entries) ~= nil
		end,
	})
end

function TeammateMarker.stop()
	if loop then loop.stop(); loop = nil end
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
