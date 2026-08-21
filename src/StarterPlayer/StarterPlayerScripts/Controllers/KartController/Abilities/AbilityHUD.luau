--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AbilityHUD
--[[@description:
	Driver ability HUD: a row of slot cards for the loadout, each with a cooldown ring.
	K toggles a dev panel that drops any ability into a chosen slot via AbilityDevSetEquipped
	(server-gated by workspace.AbilityDevMode). The HUD forwards to AbilityActivateRequest and
	starts a slot's visual cooldown only on a confirmed AbilityActivateResult success.
	Visuals are authored at StarterGui.AbilityHUD (SlotTemplate / SlotSelectTemplate /
	AbilityRowTemplate); this driver clones those templates and binds data/events.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
-- NOTE: the spectator ability VFX (AbilityActivated → OnActivated) now lives in the sibling AbilityFX
-- module so it survives without this authored HUD; this file only drives the loadout cards + dev panel.

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local AbilityConfigs = Import("Scripts/Abilities")
local MatchScene = Import("Scripts/MatchScene")
local Log = Import("Scripts/Log")
local DataController = Import("DataController")
local MenuManager = Import("MenuManager")
local SlotConfig = Import("Scripts/Abilities/Util/AbilitySlotConfig")
local Keybinds = Import("Keybinds")
local InputMode = Import("InputMode")
local SlotState = require(script.Parent:WaitForChild("AbilitySlotState"))
local UIAnim = Import("UIAnim")
local HudScale = Import("HudScale")
local PlayerState = Import("PlayerState")
local RemoteKartView = Import("RemoteKartView")
local IconBadge = Import("IconBadge")
local AbilityIcon = Import("AbilityIcon")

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

-- The live slot cards, so something outside can point at one (the tutorial). Module scope because
-- there is only ever one local HUD; cleared on detach so a stale card can never be pulsed.
local live: { any }? = nil
local highlightStops: { () -> () } = {}

local HIGHLIGHT_SCALE = 1.18 -- these cards are thumb-sized in the corner; 1.10 there reads as a jitter
local HIGHLIGHT_PERIOD = 0.8

-- Pulse the ACTUAL ability card for `slot`, or nil to clear. This is the showcase: the thing that
-- moves is the card the player presses, not a banner describing it. Most places ship the unified
-- InGameHud rather than this driver's authored HUD, in which case the cards aren't ours and the call
-- is forwarded — see below.
function AbilityHUD.highlight(slot: number?)
	for _, stop in highlightStops do
		stop()
	end
	table.clear(highlightStops)
	local s = if live then live[slot or 0] else nil
	if not (live and s) then
		-- This place ships the unified InGameHud, so those cards are AbilitySlots' — and so is the
		-- cooldown state that decides whether pointing at one is honest. Pulsing them from here drove
		-- the same UIScale AbilitySlots' own animations use, from a module that couldn't see a veil:
		-- a held card breathed as if ready and a cast card kept breathing over its own punch.
		-- Lazily required: this runs long after boot, and a top-level import would cross HUD trees.
		local ok, slots = pcall(Import, "AbilitySlots")
		if ok and type(slots) == "table" then
			slots.highlight(slot)
		end
		return
	end
	table.insert(highlightStops, UIAnim.pulse(s.card, HIGHLIGHT_SCALE, HIGHLIGHT_PERIOD))
end

function AbilityHUD.attach(): Handle
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui") :: PlayerGui
	local conns: { RBXScriptConnection } = {}
	local clones: { Instance } = {} -- cloned cards/buttons/rows, torn down on detach

	-- Bind an Events RemoteEvent's OnClientEvent now, or as soon as it replicates: the
	-- remotes can land after the HUD attaches (KartController:Init runs before the
	-- server's AbilityService creates them), so without the fallback the listener
	-- would silently never bind.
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

	-- Authored GUI (StarterGui.AbilityHUD). Missing → disable the HUD gracefully.
	local gui = playerGui:WaitForChild("MatchUI", 10) and playerGui:FindFirstChild("AbilityHUD", true) :: Frame?
	local row = gui and gui:FindFirstChild("AbilityRow") :: Frame?
	local slotTemplate = row and row:FindFirstChild("SlotTemplate") :: Frame?
	local panel = gui and gui:FindFirstChild("DevPanel") :: Frame?
	if not (gui and row and slotTemplate and panel) then
		-- No authored card frame here (e.g. this place ships the unified InGameHUD instead, whose
		-- AbilityBar is the loadout). Not an error: the VFX lives in AbilityFX and the cast path in
		-- AbilityClient, so there's simply nothing for this card driver to do.
		return { detach = function() end }
	end

	-- Visibility is gated on actually owning a kart: hidden during voting/intermission
	-- and whenever you have no kart (benched), shown once your kart spawns.
	local function localHasKart(): boolean
		return MatchScene.findByOwner(player.UserId) ~= nil
	end
	-- ...AND on being in a zone where you drive it. Kart presence alone left these cards over the
	-- lobby whenever the model outlived the match on this client, since nothing else here hides them.
	local function refreshVisible()
		gui.Visible = localHasKart() and PlayerState.isKarting()
	end

	-- Watch the Karts folder so the HUD appears/disappears with the local kart. The
	-- OwnerUserId attribute can land a frame after the model, so refresh again when it
	-- arrives on a freshly added kart.
	local function watchKart(model: Instance)
		if not model:IsA("Model") then return end
		refreshVisible()
		if model:GetAttribute("OwnerUserId") == nil then
			model:GetAttributeChangedSignal("OwnerUserId"):Once(refreshVisible)
		end
	end
	table.insert(conns, { Disconnect = MatchScene.observeKarts(watchKart, refreshVisible) } :: any)
	table.insert(conns, PlayerState.Changed:Connect(refreshVisible))
	refreshVisible()

	-- Shrink the card row + dev panel on small / mobile viewports (designed at ~1280×800).
	HudScale.attach(row, { min = 0.65, max = 1.0, group = "hud" })
	HudScale.attach(panel, { min = 0.6, max = 1.0, group = "hud" })

	-- Device-aware placement: authored as a mid-right column (PC); on touch the
	-- bottom-right is taken by Gas/Brake/Drift, so lift the column above that cluster.
	local function placeRow()
		if InputMode.isTouch() then
			row.AnchorPoint = Vector2.new(1, 1)
			row.Position = UDim2.new(1, -14, 1, -210) -- bottom edge ~10px above the Drift button
		else
			row.AnchorPoint = Vector2.new(1, 0.5)
			row.Position = UDim2.new(1, -14, 0.5, 0)
		end
	end
	placeRow()
	-- Re-place on a live device swap (and on the MobileHudForce override, which InputMode owns).
	table.insert(conns, { Disconnect = InputMode.changed(placeRow) } :: any)

	local slots: { SlotUI } = {}
	live = slots

	-- Clone the authored slot template; fireFn(slot) runs on click (keybind path is in
	-- AbilityClient). Returns the SlotUI refs the renderer/cooldown drive.
	local function makeSlotCard(slot: number, fireFn: (number) -> ()): SlotUI
		-- Reuse the authored default cards (Slot1..DEFAULT_SLOTS, visible in Studio);
		-- clone the hidden template for any admin-widened overflow slots.
		local card = row:FindFirstChild("Slot" .. slot) :: Frame?
		if not card then
			card = slotTemplate:Clone()
			card.Name = "Slot" .. slot
			card.LayoutOrder = slot
			card.Parent = row
			table.insert(clones, card) -- only torn down on detach; authored cards persist
		end
		card.Visible = true

		local keyBadge = card:FindFirstChild("Key") :: TextLabel
		keyBadge.Text = Keybinds.slotLabel(slot)
		local iconLabel = card:FindFirstChild("Icon") :: TextLabel
		local nameLabel = card:FindFirstChild("AbilityName") :: TextLabel
		local cdOverlay = card:FindFirstChild("Cooldown") :: Frame
		local stroke = card:FindFirstChildOfClass("UIStroke") :: UIStroke
		local fireBtn = card:FindFirstChild("FireBtn") :: TextButton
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
		-- Legacy single only when the array doesn't exist yet; an empty slot in a live array is empty.
		if type(loadout) ~= "table" and i == 1 then
			pcall(function() equipped = DataController:Get("EquippedAbility") end)
		end
		if type(equipped) ~= "string" or #equipped == 0 then return end
		if not AbilityConfigs.get(equipped) then return end
		if os.clock() < slots[i].cdEndsAt then return end
		local req = findRemote("AbilityActivateRequest")
		if req then req:FireServer(equipped, { aimTime = workspace:GetServerTimeNow() - RemoteKartView.renderDelay() }) end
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
		if type(loadout) ~= "table" and i == 1 then
			pcall(function() id = DataController:Get("EquippedAbility") end)
		end
		if type(id) ~= "string" then id = nil end
		slots[i].abilityId = id
		local cfg = id and AbilityConfigs.get(id) or nil
		IconBadge.apply(slots[i].icon, AbilityIcon.image(id), cfg and cfg.Icon or "·")
		slots[i].name.Text = AbilityIcon.name(id) or "—"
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
					-- EquippedAbilitySkins too: a skin swap changes the icon/name of an ability that is
					-- already equipped, so the slot has to repaint even though the loadout didn't move.
					if key == "EquippedAbilities" or key == "EquippedAbility" or key == "EquippedAbilitySkins" then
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
			pcall(function()
				DataController:OnChange("EquippedAbilitySkins", renderAll)
			end)
		end
	end)

	-- Dev panel: target-slot selector + ability list (templates authored in DevPanel).
	local selectedSlot = 1
	local panelTitle = panel:FindFirstChild("Title") :: TextLabel
	local slotSelectTemplate = panel:FindFirstChild("SlotSelectTemplate") :: TextButton
	local scroll = panel:FindFirstChild("Scroll") :: ScrollingFrame
	local abilityRowTemplate = scroll and scroll:FindFirstChild("AbilityRowTemplate") :: TextButton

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
		local btn = slotSelectTemplate:Clone()
		btn.Name = "SelectSlot" .. i
		btn.Visible = true
		btn.Position = UDim2.new(0, 6 + ((i - 1) % 3) * 72, 0, 32 + math.floor((i - 1) / 3) * 28)
		btn.Text = string.format("Slot %d (%s)", i, Keybinds.slotLabel(i))
		btn.Parent = panel
		table.insert(clones, btn)
		slotBtns[i] = btn
		table.insert(conns, btn.Activated:Connect(function()
			selectedSlot = i
			refreshSlotButtons()
		end))
	end

	-- playerIds() excludes admin-only abilities (Abilities/Admin/*).
	if abilityRowTemplate then
		for i, id in AbilityConfigs.playerIds() do
			local cfg = AbilityConfigs.get(id)
			if not cfg then continue end
			local rowBtn = abilityRowTemplate:Clone()
			rowBtn.Name = id
			rowBtn.Visible = true
			rowBtn.Text = string.format("  %s  %s", cfg.Icon, cfg.Name)
			rowBtn.LayoutOrder = i
			rowBtn.Parent = scroll
			table.insert(clones, rowBtn)
			table.insert(conns, rowBtn.Activated:Connect(function()
				local devEquip = findRemote("AbilityDevSetEquipped")
				if devEquip then
					devEquip:FireServer(id, selectedSlot)
					-- Optimistic: update the target slot card now for instant feedback;
					-- replicated EquippedAbilities stays the source of truth.
					local s = slots[selectedSlot]
					if s then
						s.abilityId = id
						IconBadge.apply(s.icon, AbilityIcon.image(id), cfg.Icon)
						s.name.Text = AbilityIcon.name(id) or cfg.Name
					end
				else
					Log.print("[AbilityHUD] dev equip remote not available")
				end
			end))
		end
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

	local function startSlotCooldown(abilityId: string, dur: number)
		for i = 1, MAX_SLOTS do
			if slots[i].abilityId == abilityId then
				slots[i].cdTotal = dur
				slots[i].cdEndsAt = os.clock() + dur
			end
		end
	end

	-- Start the visual cooldown on slot(s) holding the just-confirmed ability.
	-- Keyboard (AbilityClient) and click paths both land here via the broadcast.
	bindRemote("AbilityActivateResult", function(success, abilityId, _reason, cdRemain)
		if not success or type(abilityId) ~= "string" or #abilityId == 0 then return end
		local cfg = AbilityConfigs.get(abilityId)
		if not cfg then return end
		-- Prefer the server's actual remaining (honours admin cooldown%); fall back to cfg.
		local dur = if type(cdRemain) == "number" and cdRemain > 0 then cdRemain else math.max(0.05, cfg.Cooldown)
		startSlotCooldown(abilityId, dur)
	end)

	-- Race start (GO) seeds every equipped slot's cooldown so the ring shows the opening lockout.
	bindRemote("AbilityCooldownSet", function(abilityId, dur)
		if type(abilityId) ~= "string" or #abilityId == 0 then return end
		local d = tonumber(dur)
		if d and d > 0 then
			startSlotCooldown(abilityId, d)
		end
	end)

	-- Managed menu: MenuManager owns the K hotkey, X-to-close, and the
	-- one-panel-open-at-a-time group. Studio only — AbilityDevSetEquipped is refused on a live
	-- server anyway, so binding K there just hands players a panel that does nothing.
	panel.Visible = false
	if RunService:IsStudio() then
		MenuManager.register("AbilityLoadout", {
			key = DEV_PANEL_KEY,
			group = "panel",
			roots = { panel :: Instance },
			setOpen = function(open)
				panel.Visible = open
			end,
		})
	end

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
			AbilityHUD.highlight(nil)
			live = nil
			MenuManager.unregister("AbilityLoadout")
			for _, c in conns do c:Disconnect() end
			conns = {}
			-- Tear down clones but keep the authored ScreenGui + templates intact.
			for _, inst in clones do
				if inst and inst.Parent then inst:Destroy() end
			end
			clones = {}
			if panel then panel.Visible = false end
		end,
	}
end

return AbilityHUD
