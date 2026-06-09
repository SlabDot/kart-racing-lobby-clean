--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: AbilityHUD
--[[@description:
	Driver-facing ability HUD: a bottom-center row of three slot cards for the
	loadout (EquippedAbilities[1..3], keys Q/E/R), each with an independent cooldown
	ring. K toggles a dev panel to drop any ability into a chosen slot mid-race via
	AbilityDevSetEquipped (server-gated by workspace.AbilityDevMode). The HUD does
	not own activation - it forwards to AbilityActivateRequest and starts a slot's
	visual cooldown only on a confirmed AbilityActivateResult success.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local AbilityConfigs = require(ReplicatedStorage.Shared.Abilities)
local DataController = require(script.Parent.Parent.DataController)
local MenuManager = require(script.Parent.Parent:WaitForChild("MenuManager"))
local SlotConfig = require(ReplicatedStorage.Shared.Abilities.Util.AbilitySlotConfig)
local SlotState = require(script.Parent:WaitForChild("AbilitySlotState"))

local AbilityHUD = {}

export type Handle = { detach: () -> () }

local DEV_PANEL_KEY = Enum.KeyCode.K
local MAX_SLOTS = SlotConfig.MAX_SLOTS

local function findRemote(name: string): RemoteEvent?
	local events = ReplicatedStorage:FindFirstChild("Events")
	if not events then return nil end
	local r = events:FindFirstChild(name)
	return if r and r:IsA("RemoteEvent") then r else nil
end

local function makeRounded(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
end

local function makeStroke(parent: Instance, thickness: number, color: Color3): UIStroke
	local s = Instance.new("UIStroke")
	s.Thickness = thickness
	s.Color = color
	s.Parent = parent
	return s
end

type SlotUI = {
	abilityId: string?,
	cdEndsAt: number,
	cdTotal: number,
	icon: TextLabel,
	name: TextLabel,
	cdOverlay: Frame,
	stroke: UIStroke,
	card: Frame,
}

function AbilityHUD.attach(): Handle
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui") :: PlayerGui
	local conns: { RBXScriptConnection } = {}

	-- Bind an Events RemoteEvent's OnClientEvent now, or as soon as it replicates. The
	-- Events remotes can land AFTER the HUD attaches (it attaches in KartController:Init,
	-- before the server's AbilityService finishes creating them); without this fallback
	-- the listener silently never binds — which is exactly why the cooldown bar wasn't
	-- showing.
	local function bindRemote(name: string, fn: (...any) -> ())
		local r = findRemote(name)
		if r then
			table.insert(conns, r.OnClientEvent:Connect(fn))
			return
		end
		local events = ReplicatedStorage:FindFirstChild("Events")
		if not events then
			return
		end
		local addConn: RBXScriptConnection
		addConn = events.ChildAdded:Connect(function(child)
			if child:IsA("RemoteEvent") and child.Name == name then
				addConn:Disconnect()
				table.insert(conns, child.OnClientEvent:Connect(fn))
			end
		end)
		table.insert(conns, addConn)
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "AbilityHUD"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Parent = playerGui

	-- Bottom-center row holding the 3 slot cards.
	local row = Instance.new("Frame")
	row.Name = "AbilityRow"
	row.AnchorPoint = Vector2.new(0.5, 1)
	row.Position = UDim2.new(0.5, 0, 1, -20)
	row.Size = UDim2.new(0, 0, 0, 148)
	row.AutomaticSize = Enum.AutomaticSize.X
	row.BackgroundTransparency = 1
	row.Parent = gui

	local rowLayout = Instance.new("UIListLayout")
	rowLayout.FillDirection = Enum.FillDirection.Horizontal
	rowLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	rowLayout.VerticalAlignment = Enum.VerticalAlignment.Bottom
	rowLayout.Padding = UDim.new(0, 14)
	rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowLayout.Parent = row

	local slots: { SlotUI } = {}

	-- Build one slot card; fireFn(slot) runs on click (keybind path is in
	-- AbilityClient). Returns the SlotUI refs the renderer/cooldown drive.
	local function makeSlotCard(slot: number, fireFn: (number) -> ()): SlotUI
		local card = Instance.new("Frame")
		card.Name = "Slot" .. slot
		card.Size = UDim2.new(0, 132, 0, 148)
		card.BackgroundColor3 = Color3.fromRGB(20, 20, 28)
		card.BackgroundTransparency = 0.15
		card.BorderSizePixel = 0
		card.LayoutOrder = slot
		card.Parent = row
		makeRounded(card, 16)
		local stroke = makeStroke(card, 2, Color3.fromRGB(120, 200, 255))

		local keyBadge = Instance.new("TextLabel")
		keyBadge.Name = "Key"
		keyBadge.AnchorPoint = Vector2.new(0, 0)
		keyBadge.Position = UDim2.new(0, 6, 0, 6)
		keyBadge.Size = UDim2.new(0, 22, 0, 18)
		keyBadge.BackgroundColor3 = Color3.fromRGB(40, 44, 58)
		keyBadge.BackgroundTransparency = 0.2
		keyBadge.Text = SlotConfig.LABELS[slot] or tostring(slot)
		keyBadge.Font = Enum.Font.GothamBold
		keyBadge.TextSize = 12
		keyBadge.TextColor3 = Color3.fromRGB(200, 220, 255)
		keyBadge.ZIndex = 8
		keyBadge.Parent = card
		makeRounded(keyBadge, 5)

		local iconLabel = Instance.new("TextLabel")
		iconLabel.Name = "Icon"
		iconLabel.AnchorPoint = Vector2.new(0.5, 0)
		iconLabel.Position = UDim2.new(0.5, 0, 0, 16)
		iconLabel.Size = UDim2.new(1, -16, 0, 64)
		iconLabel.BackgroundTransparency = 1
		iconLabel.Text = "·"
		iconLabel.TextScaled = true
		iconLabel.Font = Enum.Font.GothamBold
		iconLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
		iconLabel.Parent = card

		local nameLabel = Instance.new("TextLabel")
		nameLabel.Name = "AbilityName"
		nameLabel.AnchorPoint = Vector2.new(0.5, 1)
		nameLabel.Position = UDim2.new(0.5, 0, 1, -8)
		nameLabel.Size = UDim2.new(1, -8, 0, 16)
		nameLabel.BackgroundTransparency = 1
		nameLabel.Text = "—"
		nameLabel.TextScaled = true
		nameLabel.Font = Enum.Font.GothamMedium
		nameLabel.TextColor3 = Color3.fromRGB(220, 220, 230)
		nameLabel.Parent = card

		-- Dark rect shrinking top-to-bottom while CD is active.
		local cdOverlay = Instance.new("Frame")
		cdOverlay.Name = "Cooldown"
		cdOverlay.AnchorPoint = Vector2.new(0, 0)
		cdOverlay.Position = UDim2.new(0, 0, 0, 0)
		cdOverlay.Size = UDim2.new(1, 0, 0, 0)
		cdOverlay.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
		cdOverlay.BackgroundTransparency = 0.45
		cdOverlay.BorderSizePixel = 0
		cdOverlay.ZIndex = 5
		cdOverlay.Parent = card
		makeRounded(cdOverlay, 16)

		local fireBtn = Instance.new("TextButton")
		fireBtn.Name = "FireBtn"
		fireBtn.BackgroundTransparency = 1
		fireBtn.Size = UDim2.new(1, 0, 1, 0)
		fireBtn.Text = ""
		fireBtn.ZIndex = 10
		fireBtn.AutoButtonColor = false
		fireBtn.Parent = card
		table.insert(conns, fireBtn.Activated:Connect(function()
			fireFn(slot)
		end))

		return {
			abilityId = nil,
			cdEndsAt = 0.0,
			cdTotal = 0.0,
			icon = iconLabel,
			name = nameLabel,
			cdOverlay = cdOverlay,
			stroke = stroke,
			card = card,
		}
	end

	-- Activation request for slot `i` (click path). Cooldown starts only on the
	-- confirmed success, not here, so a refused cast doesn't burn the bar.
	local function fireSlot(i: number)
		local loadout: any = nil
		pcall(function() loadout = DataController:Get("EquippedAbilities") end)
		local equipped: any = if type(loadout) == "table" then loadout[i] else nil
		if (type(equipped) ~= "string" or #equipped == 0) and i == 1 then
			pcall(function() equipped = DataController:Get("EquippedAbility") end)
		end
		if type(equipped) ~= "string" or #equipped == 0 then return end
		if not AbilityConfigs.get(equipped) then return end
		if os.clock() < slots[i].cdEndsAt then return end
		local req = findRemote("AbilityActivateRequest")
		if req then req:FireServer(equipped) end
	end

	for i = 1, MAX_SLOTS do
		slots[i] = makeSlotCard(i, fireSlot)
	end

	-- Render a slot from EquippedAbilities[i]; slot 1 falls back to the legacy
	-- single EquippedAbility while a profile loads.
	local function renderSlot(i: number)
		local loadout: any = nil
		pcall(function() loadout = DataController:Get("EquippedAbilities") end)
		local id: any = if type(loadout) == "table" then loadout[i] else nil
		if type(id) ~= "string" and i == 1 then
			pcall(function() id = DataController:Get("EquippedAbility") end)
		end
		if type(id) ~= "string" then id = nil end
		slots[i].abilityId = id
		local cfg = id and AbilityConfigs.get(id) or nil
		slots[i].icon.Text = cfg and cfg.Icon or "·"
		slots[i].name.Text = cfg and cfg.Name or "—"
	end

	local function renderAll()
		for i = 1, MAX_SLOTS do
			renderSlot(i)
		end
	end

	DataController:OnReady(function()
		renderAll()
		-- GOTCHA: re-render off the replica's GENERAL change listener; a per-key
		-- OnSet on the EquippedAbilities ARRAY only refreshes slot 1. Falls back to
		-- per-key listeners if the raw replica isn't exposed.
		local replica: any = nil
		pcall(function()
			replica = DataController:GetReplica()
		end)
		if replica and type(replica.OnChange) == "function" then
			pcall(function()
				replica:OnChange(function(_action: any, path: any)
					local key = if type(path) == "table" then path[1] else nil
					if key == "EquippedAbilities" or key == "EquippedAbility" then
						renderAll()
					end
				end)
			end)
		else
			pcall(function()
				DataController:OnChange("EquippedAbilities", renderAll)
			end)
			pcall(function()
				DataController:OnChange("EquippedAbility", renderAll)
			end)
		end
	end)

	-- Dev panel: target-slot selector + ability list.
	local selectedSlot = 1

	local panel = Instance.new("Frame")
	panel.Name = "DevPanel"
	panel.AnchorPoint = Vector2.new(1, 1)
	panel.Position = UDim2.new(1, -16, 1, -180)
	panel.Size = UDim2.new(0, 230, 0, 380)
	panel.BackgroundColor3 = Color3.fromRGB(15, 16, 22)
	panel.BackgroundTransparency = 0.1
	panel.BorderSizePixel = 0
	panel.Visible = false
	panel.Parent = gui
	makeRounded(panel, 12)
	makeStroke(panel, 1.5, Color3.fromRGB(80, 90, 110))

	local panelTitle = Instance.new("TextLabel")
	panelTitle.Size = UDim2.new(1, -12, 0, 22)
	panelTitle.Position = UDim2.new(0, 6, 0, 6)
	panelTitle.BackgroundTransparency = 1
	panelTitle.Text = "Equip -> Slot 1 (dev)"
	panelTitle.Font = Enum.Font.GothamBold
	panelTitle.TextSize = 14
	panelTitle.TextXAlignment = Enum.TextXAlignment.Left
	panelTitle.TextColor3 = Color3.fromRGB(220, 220, 230)
	panelTitle.Parent = panel

	-- Slot selector row (which slot a clicked ability is dropped into).
	local slotBtns: { TextButton } = {}
	local function refreshSlotButtons()
		panelTitle.Text = string.format("Equip -> Slot %d (dev)", selectedSlot)
		for i, btn in slotBtns do
			local on = i == selectedSlot
			btn.BackgroundColor3 = if on then Color3.fromRGB(70, 110, 180) else Color3.fromRGB(35, 38, 50)
			btn.TextColor3 = if on then Color3.fromRGB(255, 255, 255) else Color3.fromRGB(190, 195, 205)
		end
	end
	for i = 1, MAX_SLOTS do
		local btn = Instance.new("TextButton")
		btn.Name = "SelectSlot" .. i
		btn.Size = UDim2.new(0, 66, 0, 24)
		btn.Position = UDim2.new(0, 6 + ((i - 1) % 3) * 72, 0, 32 + math.floor((i - 1) / 3) * 28)
		btn.BackgroundColor3 = Color3.fromRGB(35, 38, 50)
		btn.BorderSizePixel = 0
		btn.Text = string.format("Slot %d (%s)", i, SlotConfig.LABELS[i] or tostring(i))
		btn.Font = Enum.Font.GothamMedium
		btn.TextSize = 11
		btn.TextColor3 = Color3.fromRGB(190, 195, 205)
		btn.Parent = panel
		makeRounded(btn, 6)
		slotBtns[i] = btn
		table.insert(conns, btn.Activated:Connect(function()
			selectedSlot = i
			refreshSlotButtons()
		end))
	end

	local scroll = Instance.new("ScrollingFrame")
	scroll.AnchorPoint = Vector2.new(0, 0)
	scroll.Position = UDim2.new(0, 6, 0, 64)
	scroll.Size = UDim2.new(1, -12, 1, -70)
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.ScrollBarThickness = 4
	scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.Parent = panel

	local listLayout = Instance.new("UIListLayout")
	listLayout.SortOrder = Enum.SortOrder.LayoutOrder
	listLayout.Padding = UDim.new(0, 4)
	listLayout.Parent = scroll

	-- playerIds() excludes admin-only abilities (Abilities/Admin/*).
	for i, id in AbilityConfigs.playerIds() do
		local cfg = AbilityConfigs.get(id)
		if not cfg then continue end
		local rowBtn = Instance.new("TextButton")
		rowBtn.Name = id
		rowBtn.Size = UDim2.new(1, -4, 0, 28)
		rowBtn.BackgroundColor3 = Color3.fromRGB(35, 38, 50)
		rowBtn.BackgroundTransparency = 0.2
		rowBtn.BorderSizePixel = 0
		rowBtn.Text = string.format("  %s  %s", cfg.Icon, cfg.Name)
		rowBtn.TextXAlignment = Enum.TextXAlignment.Left
		rowBtn.Font = Enum.Font.Gotham
		rowBtn.TextSize = 13
		rowBtn.TextColor3 = Color3.fromRGB(220, 225, 235)
		rowBtn.LayoutOrder = i
		rowBtn.AutoButtonColor = true
		rowBtn.Parent = scroll
		makeRounded(rowBtn, 6)
		table.insert(conns, rowBtn.Activated:Connect(function()
			local devEquip = findRemote("AbilityDevSetEquipped")
			if devEquip then
				devEquip:FireServer(id, selectedSlot)
				-- Optimistic: update the target slot card now for instant feedback;
				-- replicated EquippedAbilities stays the source of truth.
				local s = slots[selectedSlot]
				if s then
					s.abilityId = id
					s.icon.Text = cfg.Icon
					s.name.Text = cfg.Name
				end
			else
				print("[AbilityHUD] dev equip remote not available")
			end
		end))
	end
	refreshSlotButtons()

	-- Dynamic slot count: only `activeCount` cards + slot-buttons show; SlotState widens
	-- it live when the admin grants this player >3 abilities.
	local activeCount = SlotState.get()
	local function applyActive()
		for i, s in slots do
			s.card.Visible = i <= activeCount
		end
		for i, btn in slotBtns do
			btn.Visible = i <= activeCount
		end
		if selectedSlot > activeCount then
			selectedSlot = activeCount
			refreshSlotButtons()
		end
		local rows = math.ceil(activeCount / 3)
		local top = 32 + rows * 28 + 8
		scroll.Position = UDim2.new(0, 6, 0, top)
		scroll.Size = UDim2.new(1, -12, 1, -(top + 6))
	end
	applyActive()
	table.insert(conns, { Disconnect = SlotState.subscribe(function(n)
		activeCount = n
		applyActive()
		renderAll()
	end) } :: any)

	-- Spectator FX: every client (incl. the activator) sees the ability's world VFX
	-- on the activator's kart, keyed off the broadcast abilityId.
	local ABILITY_TINT: { [string]: Color3 } = {
		NitroBoost = Color3.fromRGB(255, 130, 40),
		Jump = Color3.fromRGB(120, 220, 255),
		Shield = Color3.fromRGB(100, 200, 255),
		Shockwave = Color3.fromRGB(180, 80, 255),
		BlackHole = Color3.fromRGB(60, 30, 90),
		Invisibility = Color3.fromRGB(200, 200, 220),
		BalloonBoost = Color3.fromRGB(255, 200, 100),
		MiniMode = Color3.fromRGB(200, 255, 180),
		TNTDrop = Color3.fromRGB(255, 80, 40),
		TripMine = Color3.fromRGB(255, 230, 60),
		OilSpill = Color3.fromRGB(30, 30, 30),
		SpikeStrip = Color3.fromRGB(180, 180, 200),
		SmokeScreen = Color3.fromRGB(200, 200, 200),
		Magnetizer = Color3.fromRGB(120, 220, 255),
		BEWARE = Color3.fromRGB(255, 200, 30),
		CutTheBrakes = Color3.fromRGB(255, 60, 60),
		SlimeThrow = Color3.fromRGB(100, 255, 100),
		CloneCar = Color3.fromRGB(160, 160, 255),
		FreakyFriday = Color3.fromRGB(255, 100, 200),
		Rocket = Color3.fromRGB(255, 140, 30),
		GiantMode = Color3.fromRGB(255, 170, 60),
	}

	local function findKartByOwner(ownerId: number): Model?
		local kartsFolder = Workspace:FindFirstChild("Karts")
		if not kartsFolder then return nil end
		for _, child in kartsFolder:GetChildren() do
			if child:IsA("Model") and child:GetAttribute("OwnerUserId") == ownerId then
				return child
			end
		end
		return nil
	end

	local function playActivationFX(ownerId: number, abilityId: string, forcedVictimId: number?, act: any?)
		local kart = findKartByOwner(ownerId)
		local cfg = AbilityConfigs.get(abilityId)
		if cfg and cfg.OnActivated then
			local ctx = if forcedVictimId or act then { forcedVictimId = forcedVictimId, act = act } else nil
			local ok, err = pcall(cfg.OnActivated, ownerId, abilityId, kart, ctx)
			if not ok then
				warn(string.format("[AbilityHUD] OnActivated for %s errored: %s", abilityId, tostring(err)))
			end
			return
		end
		if not kart then return end
		local body = kart:FindFirstChild("Body") :: BasePart?
		if not body then return end
		local color = ABILITY_TINT[abilityId] or Color3.fromRGB(255, 255, 255)
		local burst = Instance.new("Part")
		burst.Name = "_AbilityBurst"
		burst.Shape = Enum.PartType.Ball
		burst.Material = Enum.Material.Neon
		burst.Color = color
		burst.Size = Vector3.new(2, 2, 2)
		burst.Anchored = true
		burst.CanCollide = false
		burst.CanQuery = false
		burst.CanTouch = false
		burst.CFrame = body.CFrame
		burst.Transparency = 0.2
		burst.Parent = Workspace
		local expand = TweenService:Create(burst, TweenInfo.new(
			0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out
		), {
			Size = Vector3.new(14, 14, 14),
			Transparency = 1,
		})
		expand:Play()
		task.delay(0.55, function()
			if burst and burst.Parent then burst:Destroy() end
		end)
	end

	local function onActivated(ownerId, abilityId, forcedVictimId, act)
		if type(ownerId) ~= "number" or type(abilityId) ~= "string" then return end
		playActivationFX(ownerId, abilityId,
			if type(forcedVictimId) == "number" then forcedVictimId else nil,
			if type(act) == "table" then act else nil)
	end

	bindRemote("AbilityActivated", onActivated)

	-- Start the visual cooldown on slot(s) holding the just-confirmed ability.
	-- Keyboard (AbilityClient) and click paths both land here via the broadcast.
	bindRemote("AbilityActivateResult", function(success, abilityId, _reason, cdRemain)
		if not success or type(abilityId) ~= "string" or #abilityId == 0 then return end
		local cfg = AbilityConfigs.get(abilityId)
		if not cfg then return end
		-- Prefer the server's actual remaining (honours admin cooldown%); fall back to cfg.
		local dur = if type(cdRemain) == "number" and cdRemain > 0 then cdRemain else math.max(0.05, cfg.Cooldown)
		for i = 1, MAX_SLOTS do
			if slots[i].abilityId == abilityId then
				slots[i].cdTotal = dur
				slots[i].cdEndsAt = os.clock() + dur
			end
		end
	end)

	-- Managed menu: MenuManager owns the K hotkey, Escape-to-close, and the
	-- one-panel-open-at-a-time group.
	MenuManager.register("AbilityLoadout", {
		key = DEV_PANEL_KEY,
		group = "panel",
		setOpen = function(open)
			panel.Visible = open
		end,
	})

	-- Per-frame per-slot cooldown overlay.
	table.insert(conns, RunService.RenderStepped:Connect(function()
		local now = os.clock()
		for i = 1, MAX_SLOTS do
			local s = slots[i]
			local remaining = s.cdEndsAt - now
			if remaining <= 0 then
				s.cdOverlay.Size = UDim2.new(1, 0, 0, 0)
			else
				s.cdOverlay.Size = UDim2.new(1, 0, math.clamp(remaining / s.cdTotal, 0, 1), 0)
			end
		end
	end))

	return {
		detach = function()
			MenuManager.unregister("AbilityLoadout")
			for _, c in conns do c:Disconnect() end
			conns = {}
			if gui and gui.Parent then gui:Destroy() end
		end,
	}
end

return AbilityHUD
