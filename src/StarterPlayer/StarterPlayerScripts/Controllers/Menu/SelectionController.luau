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
local DataController = require(script.Parent.Parent:WaitForChild("DataController"))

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

-- ── data reads ────────────────────────────────────────────────────────────────
local function refreshSlotMirror()
	local eq = DataController:Get("EquippedAbilities")
	slotAbilities = {}
	for i = 1, SLOT_COUNT do
		slotAbilities[i] = if type(eq) == "table" and type(eq[i]) == "string" then eq[i] else ""
	end
end

local function currentKart(): string?
	local equipped = DataController:Get("EquippedKart")
	if type(equipped) == "string" and KartConfigs.exists(equipped) and not HIDDEN_KARTS[equipped] then
		return equipped
	end
	return selectedKart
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

	local sel = currentKart()
	if not sel and items[1] then sel = items[1].id end
	selectedKart = sel
	GridSelector.setSelected(sel)
end

-- One ability slot's roster (full player ability roster); selection = what's in slot.
local function renderSlot(slotIndex: number)
	local items = {}
	for _, id in AbilityConfigs.playerIds() do
		local cfg = AbilityConfigs.get(id)
		if not cfg then continue end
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

local function selectTab(index: number)
	activeTab = index
	GridSelector.setActiveTab(index)
	renderActiveTab()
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
end

-- ── open / close ──────────────────────────────────────────────────────────────
local function open(duration: number?)
	if not GridSelector.isBound() then return end
	isOpen = true
	endsAt = if type(duration) == "number" then os.clock() + duration else nil
	activeTab = 1
	refreshSlotMirror()

	local labels = { "KART" }
	for i = 1, SLOT_COUNT do
		labels[i + 1] = AbilitySlotConfig.LABELS[i] or tostring(i)
	end

	GridSelector.open({
		title = "SELECT LOADOUT",
		tabs = labels,
		onTab = selectTab,
		onSelect = onPick,
	})

	GridSelector.setActiveTab(1)
	GridSelector.setTimer(if endsAt then tostring(math.ceil(duration or 0)) .. "s" else "")
	renderActiveTab()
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

	-- OnChange needs the replica; defer until data is ready (it errors otherwise).
	DataController:OnReady(function()
		-- Data may have arrived AFTER the panel opened (replica lag / a glitched
		-- session) — refresh the current tab now that player data exists.
		if isOpen then
			refreshSlotMirror()
			renderActiveTab()
		end
		DataController:OnChange("EquippedAbilities", function()
			if isOpen then
				refreshSlotMirror()
				renderActiveTab()
			end
		end)
	end)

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
