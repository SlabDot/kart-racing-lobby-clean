--@title: AbilitySwitchPanel
--[[@description: Training-area ability switcher. Press T while in the training area to open the
	loadout editor: one tab per slot (Q/E/R…), pick an owned ability to equip into it
	(AbilityEquipRequest). On its own key (T) because Q/E/R are the ability CAST binds and Q opens
	the kart switcher.

	Renders through the shared GridSelector (same tabbed-grid UI the matchmaking Selection phase
	uses) instead of a bespoke panel, so training and matchmaking pick abilities in one look.
	Differences from the match picker: opened by T (or the mobile close button to leave), gated on
	being in the training area, picks auto-advance Q→E→R then close, and it runs as an exclusive
	overlay (UI "abilityPick" context) that hides the rest of the UI until closed. Live-updates from
	DataController. ]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local AbilityConfigs = require(Shared.Abilities)
local AbilitySlotConfig = require(Shared.Abilities.Util.AbilitySlotConfig)

local GridSelector = require(script.Parent.Parent:WaitForChild("Menu"):WaitForChild("GridSelector"))
local DataController = require(script.Parent.Parent.DataController)
local InteractionController = require(script.Parent.Parent.InteractionController)
local UI = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UI"))
local Keybinds = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("Keybinds"))
local Transitions = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("Transitions"))
local AbilityIcon = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("AbilityIcon"))

local AbilitySwitchPanel = {}

local OPEN_KEY = Enum.KeyCode.T

-- GridSelector has 4 authored tab holders; a player with more unlocked slots edits the
-- first 4 here (matchmaking uses 3). Past that needs more authored tabs, not code.
local MAX_TABS = 4

-- Beat between an auto-advancing pick and the next tab, so the selection reads before it moves.
local ADVANCE_DELAY = 0.18

local player = Players.LocalPlayer
local inTraining = false
local isOpen = false
local activeSlot = 1
local close -- forward decl: onPick auto-advances into it, and open() wires the close button

local function loadout(): { string }
	local l = DataController:Get("EquippedAbilities")
	return if type(l) == "table" then l else {}
end

local function owned(): { string }
	local o = DataController:Get("OwnedAbilities")
	return if type(o) == "table" then o else {}
end

local function slotCount(): number
	local width = math.clamp(#loadout(), AbilitySlotConfig.DEFAULT_SLOTS, AbilitySlotConfig.MAX_SLOTS)
	return math.min(width, MAX_TABS)
end

-- One slot's roster: owned abilities, minus any equipped in ANOTHER slot (loadout stays
-- unique — the server enforces this too), with the slot's current ability highlighted.
local function renderSlot(slotIndex: number)
	local equipped = loadout()
	local items = {}
	for _, id in owned() do
		local cfg = AbilityConfigs.get(id)
		if not cfg or AbilityConfigs.isDisabled(id) or AbilityConfigs.isAdminOnly(id) then
			continue
		end
		local takenElsewhere = false
		for j = 1, slotCount() do
			if j ~= slotIndex and equipped[j] == id then
				takenElsewhere = true
				break
			end
		end
		if takenElsewhere then continue end
		table.insert(items, { id = id, name = cfg.Name or id, icon = cfg.Icon, image = AbilityIcon.image(id) })
	end
	GridSelector.setItems(items)

	local here = equipped[slotIndex]
	GridSelector.setSelected((type(here) == "string" and here ~= "") and here or nil)
end

-- Mirror each slot's equipped ability into its tab (real Image, falling back to the emoji,
-- then the Q/E/R label for an empty slot).
local function refreshTabIcons()
	local equipped = loadout()
	for i = 1, slotCount() do
		local label = Keybinds.slotLabel(i)
		local id = equipped[i]
		local cfg = (type(id) == "string" and id ~= "") and AbilityConfigs.get(id) or nil
		GridSelector.setTabContent(i, { image = cfg and AbilityIcon.image(id), text = (cfg and cfg.Icon) or label })
	end
end

local function titleForSlot(index: number): string
	return ("CHANGE ABILITY  %s"):format(Keybinds.slotLabel(index))
end

local function selectTab(index: number)
	if index < 1 or index > slotCount() then return end
	activeSlot = index
	GridSelector.setActiveTab(index)
	GridSelector.setTitle(titleForSlot(index))
	renderSlot(index)
end

local function onPick(id: string)
	Network:FireServer("AbilityEquipRequest", id, activeSlot)
	GridSelector.setSelected(id) -- optimistic; the DataController change re-asserts
	refreshTabIcons()
	-- Auto-advance Q→E→R, then close on the last slot — fill the loadout fast, one tap per slot.
	-- Guard on the slot not having changed (a manual tab click mid-beat cancels the auto-step).
	local from = activeSlot
	task.delay(ADVANCE_DELAY, function()
		if not isOpen or activeSlot ~= from then return end
		if from < slotCount() then
			selectTab(from + 1)
		else
			close()
		end
	end)
end

local function open()
	if isOpen or not GridSelector.isBound() then return end
	isOpen = true
	activeSlot = 1

	local labels = {}
	for i = 1, slotCount() do
		labels[i] = Keybinds.slotLabel(i)
	end

	InteractionController.suppress()
	UI.setContext("abilityPick", true, "AbilitySwitchPanel") -- exclusive overlay: hide the rest of the UI until closed
	GridSelector.open({
		title = titleForSlot(1),
		tabs = labels,
		mode = "kart", -- the KartSelector frame; same layout matchmaking's ability picker uses
		onTab = selectTab,
		onSelect = onPick,
		onClose = function() close() end, -- mobile has no T key; the match picker omits this
	})
	GridSelector.setTimer("")
	selectTab(1)
	refreshTabIcons()
end

function close()
	if not isOpen then return end
	isOpen = false
	GridSelector.close()
	UI.setContext("abilityPick", false, "AbilitySwitchPanel")
	InteractionController.notifyClosed()
end

function AbilitySwitchPanel:Init()
	-- Idempotent bind (SelectionController may also bind); no-op if already bound.
	GridSelector.bind()
end

function AbilitySwitchPanel:Start()
	Network.OnClientEvent("TrainingState"):Connect(function(state)
		inTraining = state == true
		if not inTraining then
			close()
		end
	end)
	DataController:OnReady(function()
		DataController:OnChange("EquippedAbilities", function()
			if isOpen then
				renderSlot(activeSlot)
				refreshTabIcons()
			end
		end)
	end)
	-- Backstop for the TrainingState remote above: the panel holds the EXCLUSIVE "abilityPick"
	-- context, so a training exit that never delivers the remote (pulled straight into a match)
	-- would suppress every other UI for the rest of the session.
	Transitions.register("AbilitySwitchPanel", {
		zones = { Transitions.Zone.Training },
		exit = function()
			inTraining = false
			close()
		end,
		audit = function()
			return if isOpen then "ability picker still open outside training" else nil
		end,
	})

	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or input.KeyCode ~= OPEN_KEY then
			return
		end
		if isOpen then
			close()
		elseif inTraining then
			open()
		end
	end)
end

return AbilitySwitchPanel
