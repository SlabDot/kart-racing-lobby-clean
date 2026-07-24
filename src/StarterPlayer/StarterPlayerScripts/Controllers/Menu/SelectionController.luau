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
		Tab 1  = KART  — read-only: the kart already equipped in the lobby. Its icon shows
		         in the tab bar but the tab is not a picker (the kart is chosen in the lobby).
		Tab 2+ = Q / E / R — one tab per ability slot, showing the ability roster; the
		         picked ability is assigned to that slot.

	Only abilities are picked here; the kart stays whatever was equipped in the lobby, so
	spawnKartsAtMap reads that at Loading. Ability equips route through the existing
	server-gated remote (ownership enforced server-side):
		ReplicatedStorage.Events.AbilityEquipRequest(abilityId, slotIndex)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local Enums = require(Shared:WaitForChild("Enums"))
local KartConfigs = require(Shared:WaitForChild("Kart"):WaitForChild("Config"):WaitForChild("KartConfigs"))
local Config = ReplicatedStorage:WaitForChild("Config")
local KartSkinConfig = require(Config:WaitForChild("KartSkinConfig"))
local AbilitySkinConfig = require(Config:WaitForChild("AbilitySkinConfig"))
local AbilityConfigs = require(Shared:WaitForChild("Abilities"))
local AbilitySlotConfig = require(Shared:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("AbilitySlotConfig"))

local GridSelector = require(script.Parent:WaitForChild("GridSelector"))
local BootGate = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("BootGate"))
local DataController = require(script.Parent.Parent:WaitForChild("DataController"))
local Keybinds = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("Keybinds"))

local SelectionController = {}

local SLOT_COUNT = AbilitySlotConfig.DEFAULT_SLOTS -- 3 (Q/E/R)

-- The first pickable tab (Q). Tab 1 is the read-only kart display.
local FIRST_ABILITY_TAB = 2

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

-- ── icon resolution ───────────────────────────────────────────────────────────
-- An equipped ability skin's Icon is the art the player actually plays with, so it wins over the
-- base ability's Image (AbilitySkinConfig: a nil Icon means "inherit the parent ability's").
local function abilityImage(abilityId: string?): string?
	if type(abilityId) ~= "string" or abilityId == "" then
		return nil
	end
	local equipped = DataController:Get("EquippedAbilitySkins")
	local skinId = if type(equipped) == "table" then equipped[abilityId] else nil
	if type(skinId) == "string" and skinId ~= "" then
		local skin = AbilitySkinConfig.skinById(abilityId, skinId)
		if skin and type(skin.Icon) == "string" and skin.Icon ~= "" then
			return skin.Icon
		end
	end
	local cfg = AbilityConfigs.get(abilityId)
	return cfg and cfg.Image
end

-- ── tab rendering ────────────────────────────────────────────────────────────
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
			image = abilityImage(id),
		})
	end
	GridSelector.setItems(items)

	local equipped = slotAbilities[slotIndex]
	GridSelector.setSelected((equipped ~= nil and equipped ~= "") and equipped or nil)
end

local function renderActiveTab()
	renderSlot(activeTab - 1)
end

-- Header text for the current step, so the loadout reads one-by-one (KART -> Q -> E -> R).
local function titleForTab(index: number): string
	if index == 1 then
		return "CHOOSE YOUR KART"
	end
	local label = Keybinds.slotLabel(index - 1)
	return ("CHOOSE ABILITY  %s"):format(label)
end

local function selectTab(index: number)
	-- Tab 1 (KART) is a read-only display of the lobby-equipped kart, not a picker.
	if index < FIRST_ABILITY_TAB then
		return
	end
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

-- What the KART tab shows. The equipped model skin's tile art wins: only skins carry a real
-- rbxassetid Icon, so without this a skinned kart fell back to the base kart's emoji — and those
-- collide (Default/Kart4 are both 🏎️), which is why every kart looked like the stock one.
local function kartTabContent(id: string?): { image: string?, text: string? }
	if type(id) ~= "string" or id == "" then
		return { text = "KART" }
	end
	local equipped = DataController:Get("EquippedKartModelSkins")
	local skinId = if type(equipped) == "table" then equipped[id] else nil
	local skin = (type(skinId) == "string" and skinId ~= "" and skinId ~= "Default")
		and KartSkinConfig.skinById(id, skinId)
		or nil
	local icon = skin and skin.Icon
	if type(icon) == "string" and icon ~= "" then
		return { image = icon, text = skin.Name }
	end
	return { text = kartIcon(id) or "KART" }
end

-- Mirror the loadout into the upper tab bar with the real asset icons: the KART tab shows the
-- lobby kart (skin art if it has any, else its emoji), each ability tab shows the picked ability's
-- Image (falling back to its emoji, then the Q/E/R label for an empty slot).
local function refreshTabIcons()
	GridSelector.setTabContent(1, kartTabContent(selectedKart))
	for i = 1, SLOT_COUNT do
		local label = Keybinds.slotLabel(i)
		local abilityId = slotAbilities[i]
		local cfg = (type(abilityId) == "string" and abilityId ~= "") and AbilityConfigs.get(abilityId) or nil
		GridSelector.setTabContent(i + 1, { image = abilityImage(abilityId), text = (cfg and cfg.Icon) or label })
	end
end

-- ── tile pick dispatch ────────────────────────────────────────────────────────
local function onPick(id: string)
	-- Kart is fixed to the lobby choice; only ability slots are pickable here.
	local slotIndex = activeTab - 1
	fireEquip("AbilityEquipRequest", id, slotIndex)
	slotAbilities[slotIndex] = id -- optimistic; OnChange re-asserts
	GridSelector.setSelected(id)
	refreshTabIcons() -- reflect the pick in the upper tab bar
	-- Sequential flow: after picking, step to the next ability tab (Q -> E -> R) so the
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
		-- Last slot picked: the loadout is set. Tell the server we're ready so Selection can end as
		-- soon as everyone's locked in (rather than burning the whole timer), then it's karts + countdown.
		fireEquip("SelectionReady")
		GridSelector.setTitle("LOADOUT SET \226\128\148 WAITING FOR PLAYERS\226\128\166")
	end
end

-- ── open / close ──────────────────────────────────────────────────────────────
local function open(duration: number?)
	if not GridSelector.isBound() then return end
	-- Idempotent: a re-sync or duplicate Selection broadcast must NOT reset us to the first
	-- tab (that was the "loops back to the first" bug). Just refresh the timer and bail.
	if isOpen then
		if type(duration) == "number" then endsAt = os.clock() + duration end
		return
	end
	isOpen = true
	endsAt = if type(duration) == "number" then os.clock() + duration else nil
	activeTab = FIRST_ABILITY_TAB
	-- Kart is fixed to the lobby pick (shown read-only on tab 1); abilities start empty.
	selectedKart = DataController:Get("EquippedKart")
	slotAbilities = {}

	local labels = { "KART" }
	for i = 1, SLOT_COUNT do
		labels[i + 1] = Keybinds.slotLabel(i)
	end

	-- KART/ABILITY layout lives in StarterGui.SelectorUI.KartSelector (design it there).
	GridSelector.open({
		title = titleForTab(FIRST_ABILITY_TAB),
		tabs = labels,
		mode = "kart",
		onTab = selectTab,
		onSelect = onPick,
	})

	GridSelector.setTimer(if endsAt then tostring(math.ceil(duration or 0)) .. "s" else "")
	selectTab(FIRST_ABILITY_TAB)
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
