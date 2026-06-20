--!nonstrict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@title: SelectionController
--@author: Catalinz9
--[[@description:
	Post-vote loadout picker. Driven by the RoundPhase remote: opens when the server
	enters Enums.Phase.Selection (between Voting and Loading), closes on any other phase.

	Now built on the shared GridSelector helper (a tabbed grid over the authored
	SelectorUI design) instead of a bespoke 3D-preview garage. One Selection screen with
	(1 + DEFAULT_SLOTS) tabs:
		Tab 1  = KART  — the full kart roster (catalog, not owned data),
		Tab 2+ = Q / E / R — one tab per ability slot, showing the ability roster; the
		         picked ability is assigned to that slot.

	Roster is the CATALOG (karts always show); equips still route through the existing
	server-gated remotes (ownership is enforced server-side), so spawnKartsAtMap reads
	the result at Loading; no pick = keep current loadout / Default backup):
		ReplicatedStorage.Events.KartEquipRequest(kartId)
		ReplicatedStorage.Events.AbilityEquipRequest(abilityId, slotIndex)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local Enums = require(Shared:WaitForChild("Enums"))
local KartConfigs = require(Shared:WaitForChild("Kart"):WaitForChild("Config"):WaitForChild("KartConfigs"))
local AbilityConfigs = require(Shared:WaitForChild("Abilities"))
local AbilitySlotConfig = require(Shared:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("AbilitySlotConfig"))

local GridSelector = require(script.Parent:WaitForChild("GridSelector"))
local BootGate = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("BootGate"))

local SelectionController = {}

local SLOT_COUNT = AbilitySlotConfig.DEFAULT_SLOTS -- 3 (Q/E/R)

-- karts hidden from the roster (Default/Heavy are backups, never picked directly)
local HIDDEN_KARTS = { Default = true, Heavy = true }

-- state
local isOpen = false
local endsAt: number? = nil
local activeTab = 1 -- 1 = KART, 2..(1+SLOT_COUNT) = ability slots
local selectedKart: string? = nil
local slotAbilities: { string } = {} -- local mirror of EquippedAbilities, length SLOT_COUNT

-- ── equip remotes ─────────────────────────────────────────────────────────────
local function fireEquip(remoteName: string, ...)
	local f = ReplicatedStorage:FindFirstChild("Events")
	local remote = f and f:FindFirstChild(remoteName)
	if remote and remote:IsA("RemoteEvent") then
		remote:FireServer(...)
	else
		warn("[SelectionController] " .. remoteName .. " not replicated yet; ignoring")
	end
end

-- ── tab rendering ────────────────────────────────────────────────────────────
-- KART roster from the catalog (allDescriptors minus the backup karts).
local function renderKarts()
	local items = {}
	for _, desc in KartConfigs.allDescriptors() do
		if HIDDEN_KARTS[desc.Id] then continue end
		table.insert(items, {
			id = desc.Id,
			name = desc.Name or desc.Id,
			icon = desc.Icon,
			badge = desc.Rarity and desc.Rarity:sub(1, 1) or nil,
		})
	end
	GridSelector.setItems(items)
	GridSelector.setSelected(selectedKart) -- nil until the player picks (empty first)
end

-- One ability slot's roster. Abilities already chosen in ANOTHER slot are hidden, so the
-- loadout stays unique (the server enforces this too). selection = what's in this slot.
local function renderSlot(slotIndex: number)
	local items = {}
	for _, id in AbilityConfigs.playerIds() do
		local cfg = AbilityConfigs.get(id)
		if not cfg then continue end
		local takenElsewhere = false
		for j = 1, SLOT_COUNT do
			if j ~= slotIndex and slotAbilities[j] == id then
				takenElsewhere = true
				break
			end
		end
		if takenElsewhere then continue end
		table.insert(items, {
			id = id,
			name = cfg.Name or id,
			icon = cfg.Icon,
		})
	end
	GridSelector.setItems(items)

	local equipped = slotAbilities[slotIndex]
	GridSelector.setSelected((equipped ~= nil and equipped ~= "") and equipped or nil)
end

local function renderActiveTab()
	if activeTab == 1 then
		renderKarts()
	else
		renderSlot(activeTab - 1)
	end
end

-- Header text for the current step, so the loadout reads one-by-one (KART -> Q -> E -> R).
local function titleForTab(index: number): string
	if index == 1 then
		return "CHOOSE YOUR KART"
	end
	local label = AbilitySlotConfig.LABELS[index - 1] or tostring(index - 1)
	return ("CHOOSE ABILITY  %s"):format(label)
end

local function selectTab(index: number)
	activeTab = index
	GridSelector.setActiveTab(index)
	GridSelector.setTitle(titleForTab(index))
	renderActiveTab()
end

-- Look up a kart's icon (emoji) from the catalog.
local function kartIcon(id: string?): string?
	if type(id) ~= "string" then return nil end
	for _, desc in KartConfigs.allDescriptors() do
		if desc.Id == id then return desc.Icon end
	end
	return nil
end

-- Mirror the loadout into the upper tab bar: KART tab shows the chosen kart's icon, each
-- ability tab shows the icon of the ability picked for that slot (else the Q/E/R label).
local function refreshTabIcons()
	GridSelector.setTabContent(1, kartIcon(selectedKart) or "KART")
	for i = 1, SLOT_COUNT do
		local label = AbilitySlotConfig.LABELS[i] or tostring(i)
		local abilityId = slotAbilities[i]
		local cfg = (type(abilityId) == "string" and abilityId ~= "") and AbilityConfigs.get(abilityId) or nil
		GridSelector.setTabContent(i + 1, (cfg and cfg.Icon) or label)
	end
end

-- ── tile pick dispatch ────────────────────────────────────────────────────────
local function onPick(id: string)
	if activeTab == 1 then
		-- equip kart (server gates ownership)
		fireEquip("KartEquipRequest", id)
		selectedKart = id
		GridSelector.setSelected(id)
	else
		local slotIndex = activeTab - 1
		fireEquip("AbilityEquipRequest", id, slotIndex)
		slotAbilities[slotIndex] = id -- optimistic; OnChange re-asserts
		GridSelector.setSelected(id)
	end
	refreshTabIcons() -- reflect the pick in the upper tab bar
	-- Sequential flow: after picking, step to the next tab (KART -> Q -> E -> R) so the
	-- player fills the loadout in order. Stops on the last tab; a brief beat lets the pick
	-- register first, and we only advance if they haven't switched tabs meanwhile.
	local fromTab = activeTab
	if fromTab < (1 + SLOT_COUNT) then
		task.delay(0.18, function()
			if isOpen and activeTab == fromTab then
				selectTab(fromTab + 1)
			end
		end)
	else
		-- Last slot picked: the loadout is set. The round spawns the kart at the Loading
		-- phase; until then we wait out the rest of the Selection timer for other players.
		GridSelector.setTitle("LOADOUT SET \226\128\148 WAITING FOR PLAYERS\226\128\166")
	end
end

-- ── open / close ──────────────────────────────────────────────────────────────
local function open(duration: number?)
	if not GridSelector.isBound() then return end
	-- Idempotent: a re-sync or duplicate Selection broadcast must NOT reset us to tab 1
	-- (that was the "loops back to the first" bug). Just refresh the timer and bail.
	if isOpen then
		if type(duration) == "number" then endsAt = os.clock() + duration end
		return
	end
	isOpen = true
	endsAt = if type(duration) == "number" then os.clock() + duration else nil
	activeTab = 1
	-- Start EMPTY — the player fills the loadout as they pick (no default pre-fill).
	selectedKart = nil
	slotAbilities = {}

	local labels = { "KART" }
	for i = 1, SLOT_COUNT do
		labels[i + 1] = AbilitySlotConfig.LABELS[i] or tostring(i)
	end

	-- KART/ABILITY layout lives in StarterGui.SelectorUI.KartSelector (design it there).
	GridSelector.open({
		title = titleForTab(1),
		tabs = labels,
		mode = "kart",
		onTab = selectTab,
		onSelect = onPick,
	})

	GridSelector.setTimer(if endsAt then tostring(math.ceil(duration or 0)) .. "s" else "")
	selectTab(1)
	refreshTabIcons()
end

local function close()
	isOpen = false
	endsAt = nil
	selectedKart = nil
	slotAbilities = {}
	activeTab = 1
	GridSelector.close()
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then return end
	-- Don't open under the join loading screen; BootGate.onRelease re-syncs once it's gone.
	if BootGate.isActive() then return end
	if payload.phase == Enums.Phase.Selection then
		open(payload.duration)
	elseif isOpen then
		close()
	end
end

function SelectionController:Init()
	if not GridSelector.bind() then
		warn("[SelectionController] GridSelector failed to bind; selection disabled")
	end
end

function SelectionController:Start()
	if not GridSelector.isBound() then
		warn("[SelectionController] GridSelector not bound; selection disabled")
		return
	end

	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
	pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)

	BootGate.onRelease(function()
		pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)
	end)

	-- No server-data re-render: the loadout UI is driven by the player's own picks (the
	-- session), so re-rendering on every EquippedAbilities change just fought the
	-- auto-advance (the "click -> next -> back" flicker).

	task.spawn(function()
		while true do
			task.wait(0.25)
			if isOpen and endsAt then
				GridSelector.setTimer(math.max(0, math.floor(endsAt - os.clock() + 0.5)) .. "s")
			end
		end
	end)
end

return SelectionController
