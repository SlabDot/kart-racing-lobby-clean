--@title: AbilitySwitchPanel
--[[@description: Training-area ability switcher. Opens on entering the training area, and on T
	while there: one tab per slot (Q/E/R…), pick an owned ability to equip into it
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

local FootballConfig = require(ReplicatedStorage.Config.FootballConfig)
local RarityConfig = require(ReplicatedStorage.Config.RarityConfig)
local AbilityShopConfig = require(ReplicatedStorage.Config.AbilityShopConfig)

local GridSelector = require(script.Parent.Parent:WaitForChild("Menu"):WaitForChild("GridSelector"))
local DataController = require(script.Parent.Parent.DataController)
local InteractionController = require(script.Parent.Parent.InteractionController)
local UI = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UI"))
local MenuManager = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("MenuManager"))
local AssetPreload = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("AssetPreload"))
local Keybinds = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("Keybinds"))
local GamepadNav = require(script.Parent.Parent:WaitForChild("System"):WaitForChild("GamepadNavController"))
local InputGather = require(script.Parent.Parent:WaitForChild("KartController"):WaitForChild("Input"):WaitForChild("InputGather"))
local Transitions = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("Transitions"))
local AbilityIcon = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("AbilityIcon"))
local StockAccess = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("StockAccess"))

local AbilitySwitchPanel = {}

local OPEN_KEY = Enum.KeyCode.T
-- D-pad ↑, free now that steering is stick-only and slots 4-5 (which nobody has — DEFAULT_SLOTS is 3)
-- gave their binds back. Mirrors the lobby, where ↑ is the Backpack: up is where your loadout lives.
-- The lobby shortcut itself stands down while you hold a kart, so the two never both answer a press.
local OPEN_PAD = Enum.KeyCode.DPadUp
-- Published so the training hint bar names the real key on both devices instead of its own copy of it.
AbilitySwitchPanel.OPEN_KEY, AbilitySwitchPanel.OPEN_PAD = OPEN_KEY, OPEN_PAD

-- Beat between an auto-advancing pick and the next tab, so the selection reads before it moves.
local ADVANCE_DELAY = 0.18

-- Minimum spacing between T presses. The screen behind this is a WIPE (ScreenManager), so a toggle
-- faster than one is asking the manager to reverse a transition still on its way out; longer than the
-- wipe by a margin, and short enough that a deliberate open-close-open never feels blocked.
local TOGGLE_COOLDOWN = 0.35
local lastToggle = -math.huge

local player = Players.LocalPlayer
local inTraining = false
local isOpen = false
local activeSlot = 1
local close -- forward decl: onPick auto-advances into it, and open() wires the close button

-- NOT a MenuManager menu, unlike every other screen that raises an exclusive context. It would have to
-- join the "panel" group to be mutually exclusive with the garage, and UIController closes every menu
-- whenever the player leaves the LOBBY SIDE — which training is not. Entering training is both the
-- thing that fires that close and the thing that opens this picker, so membership would race the two.
-- The collision it WOULD have solved is real, though — the M prompt is not the only way into the garage,
-- and two screens that each hold an exclusive context stacked cleanly. Mutual exclusion is done by hand
-- instead: open() stands down while a menu is up, and the observe() in Start closes this for one that
-- opens over it. The Transitions backstop at the bottom covers a stranded context.

local function loadout(): { string }
	local l = DataController:Get("EquippedAbilities")
	return if type(l) == "table" then l else {}
end

-- Owned, plus what the stock shelf is LENDING this cycle. Training is where a loan is worth taking:
-- the server allows the equip and the cast on the same shelf (AbilityService.hasAccess), so this is
-- somewhere to actually try one before the timer on its tile runs out.
-- The temporary abilities still running: abilityId -> the instant it ends. Rented out of the
-- inventory (Config/TokenConfig); training is where one is worth spending, so they list here beside
-- the shelf's loans.
local function rentals(): { [string]: number }
	local raw = DataController:Get("TempAbilities")
	if type(raw) ~= "table" then
		return {}
	end
	local now = StockAccess.now()
	local out: { [string]: number } = {}
	for id, endsAt in raw do
		if type(id) == "string" and type(endsAt) == "number" and endsAt > now then
			out[id] = endsAt
		end
	end
	return out
end

local function owned(): { string }
	local o = DataController:Get("OwnedAbilities")
	local list = if type(o) == "table" then table.clone(o) else {}
	for _, id in StockAccess.ids() do
		if not table.find(list, id) then
			table.insert(list, id)
		end
	end
	for id in rentals() do
		if not table.find(list, id) then
			table.insert(list, id)
		end
	end
	return list
end

-- A tile's clock, or nil. Never on an ability the player owns outright: a shelved one they bought is
-- theirs for good, and a countdown on it would say the opposite.
local function loanStamp(id: string): number?
	local o = DataController:Get("OwnedAbilities")
	if type(o) == "table" and table.find(o, id) then
		return nil
	end
	-- A rental runs to its own instant; the shelf's reset says nothing about it.
	local rental = rentals()[id]
	if rental then
		return rental
	end
	return if StockAccess.has(id) then StockAccess.resetsAt() else nil
end

-- The authored tab bar caps how many slots are editable; a player with more unlocked slots edits
-- the first N here. Past that needs more authored tabs, not code.
local function slotCount(): number
	local width = math.clamp(#loadout(), AbilitySlotConfig.DEFAULT_SLOTS, AbilitySlotConfig.MAX_SLOTS)
	return math.min(width, GridSelector.slotCount())
end

-- On the football pitch slot 1 is Jump for everyone and only the other two are yours to pick, so
-- that tab shows what's in it and offers nothing (the server refuses the equip either way). The
-- FootballTeam attribute is the server's stamp for "on the pitch".
local function lockedSlot(): number?
	return if player:GetAttribute("FootballTeam") then FootballConfig.LockedSlot else nil
end

-- PinnedOrder leads, then Common first, Mythic last, then alphabetical — the same aisle the match picker
-- and the garage rail use. Ranked on the ability's OWN tier, not the equipped skin's, so a skin can't
-- move the tile it's worn on.
local function byRarity(a, b): boolean
	local pa, pb = AbilityShopConfig.pinRank(a.id), AbilityShopConfig.pinRank(b.id)
	if pa or pb then
		return if pa and pb then pa < pb else pa ~= nil
	end
	local ra, rb = RarityConfig.rank(AbilityShopConfig.rarityOf(a.id)), RarityConfig.rank(AbilityShopConfig.rarityOf(b.id))
	if ra ~= rb then
		return ra < rb
	end
	return a.name < b.name
end

-- One slot's roster: owned abilities, with any equipped in ANOTHER slot dimmed rather than removed, so
-- switching tabs doesn't reflow the grid (loadout stays unique — the server enforces this too). The
-- slot's current ability is highlighted.
local function renderSlot(slotIndex: number)
	local equipped = loadout()
	if slotIndex == lockedSlot() then
		GridSelector.setItems({})
		GridSelector.setSelected(nil)
		return
	end
	local items = {}
	for _, id in owned() do
		local cfg = AbilityConfigs.get(id)
		-- No admin-only filter: this walks what the player OWNS, and an admin ability only gets into a
		-- profile by being handed over deliberately (AdminGifts). Hiding it here would leave a gift that
		-- can be equipped everywhere except the place you go to try it out.
		if not cfg or AbilityConfigs.isDisabled(id) then
			continue
		end
		local takenElsewhere = false
		for j = 1, slotCount() do
			if j ~= slotIndex and equipped[j] == id then
				takenElsewhere = true
				break
			end
		end
		table.insert(items, {
			id = id,
			name = AbilityIcon.name(id) or cfg.Name or id,
			image = AbilityIcon.image(id),
			disabled = takenElsewhere,
			loanUntil = loanStamp(id),
		})
	end
	table.sort(items, byRarity)
	GridSelector.setItems(items)

	local here = equipped[slotIndex]
	GridSelector.setSelected((type(here) == "string" and here ~= "") and here or nil)
end

-- Mirror each slot's equipped ability into its tab — art and tier (blank while the slot is empty — the
-- authored tab carries its own key badge).
local function refreshTabIcons()
	local equipped = loadout()
	for i = 1, slotCount() do
		GridSelector.setTabContent(i, equipped[i])
	end
end

local function titleForSlot(index: number): string
	local key = Keybinds.slotLabel(index) -- empty on touch: the card is the button, there is no key
	if index == lockedSlot() then
		local locked = ("%s  LOCKED FOR FOOTBALL"):format(FootballConfig.LockedAbility:upper())
		return if #key > 0 then ("%s  %s"):format(key, locked) else locked
	end
	return if #key > 0 then ("CHANGE ABILITY  %s"):format(key) else "CHANGE ABILITY"
end

local function selectTab(index: number)
	if index < 1 or index > slotCount() then return end
	activeSlot = index
	GridSelector.setActiveTab(index)
	GridSelector.setTitle(titleForSlot(index))
	renderSlot(index)
end

local function nextEditableSlot(after: number): number?
	local locked = lockedSlot()
	for i = after + 1, slotCount() do
		if i ~= locked then
			return i
		end
	end
	return nil
end

local function firstEditableSlot(): number
	return nextEditableSlot(0) or 1
end

local onPick: (id: string) -> ()

-- The Random tile: one of the cards this slot could actually have taken. Drawn from the same roster
-- the grid is showing, so it never lands on a disabled ability, one already in another slot, or
-- anything at all while the slot is locked for football.
local function onShuffle()
	if activeSlot == lockedSlot() then
		return
	end
	local equipped = loadout()
	local choices: { string } = {}
	for _, id in owned() do
		if not AbilityConfigs.get(id) or AbilityConfigs.isDisabled(id) then
			continue
		end
		local taken = false
		for j = 1, slotCount() do
			if j ~= activeSlot and equipped[j] == id then
				taken = true
				break
			end
		end
		if not taken and id ~= equipped[activeSlot] then
			table.insert(choices, id)
		end
	end
	if #choices > 0 then
		onPick(choices[math.random(1, #choices)])
	end
end

function onPick(id: string)
	Network:FireServer("AbilityEquipRequest", id, activeSlot)
	GridSelector.setSelected(id) -- optimistic; the DataController change re-asserts
	AssetPreload.warmAbility(id)
	refreshTabIcons()
	-- Auto-advance Q→E→R, then close on the last slot — fill the loadout fast, one tap per slot.
	-- Guard on the slot not having changed (a manual tab click mid-beat cancels the auto-step).
	local from = activeSlot
	task.delay(ADVANCE_DELAY, function()
		if not isOpen or activeSlot ~= from then return end
		local nextSlot = nextEditableSlot(from)
		if nextSlot then
			selectTab(nextSlot)
		else
			close()
		end
	end)
end

local function open()
	if isOpen or not inTraining or not GridSelector.isBound() then return end
	-- Never on top of a menu. Not being one itself, this panel is invisible to MenuManager's exclusivity
	-- AND exempt from its own blanking (an open menu's roots are whitelisted), so a garage opened on M
	-- and a picker opened on T simply stack — and whichever is torn down first takes its context with it.
	if MenuManager.anyOpen() then return end
	-- A panel that was closed a moment ago (the garage, on the T that got us here) is still tearing
	-- down behind its own fade. Rising into that fade is what left the two screens interleaved.
	MenuManager.awaitPending()
	if isOpen or not inTraining or MenuManager.anyOpen() then return end -- re-asked: the wait yields
	isOpen = true
	local start = firstEditableSlot()
	activeSlot = start

	local labels = {}
	for i = 1, slotCount() do
		labels[i] = Keybinds.slotLabel(i)
	end

	InteractionController.suppress()
	UI.setContext("abilityPick", true, "AbilitySwitchPanel") -- exclusive overlay: hide the rest of the UI until closed
	GridSelector.open({
		title = titleForSlot(start),
		tabs = labels,
		onTab = selectTab,
		onSelect = onPick,
		onShuffle = onShuffle,
		onClose = function() close() end, -- mobile has no T key; the match picker omits this
	})
	GridSelector.setTimer("")
	selectTab(start)
	refreshTabIcons()

	-- Same deal as the match Selection screen: not a MenuManager panel, so the gamepad pointer has to be
	-- asked for by name — and the player is sitting in a drivable kart the whole time this is up.
	GamepadNav.claimPointer()
	InputGather.uiLocked = true
end

function close()
	-- Cleared BEFORE the isOpen guard, unlike everything below it. These two are GLOBAL state, not this
	-- panel's, and a close arriving when the panel is already shut (leaving training, a second close from
	-- the X after the auto-advance already fired) is exactly the case where a leaked pointer or a stuck
	-- input lock needs clearing. Training has no countdown to act as the backstop the race gets.
	GamepadNav.releasePointer()
	InputGather.uiLocked = false
	if not isOpen then return end
	isOpen = false
	GridSelector.close()
	UI.setContext("abilityPick", false, "AbilitySwitchPanel")
	InteractionController.notifyClosed()
end

-- The T press as a function, so the training bar's touch button is the SAME press rather than its own
-- copy of the rule: one press, one screen change — close what this opened, or clear a menu that is up,
-- or open. Callers own the "is T even ours right now" question; this owns the cooldown.
function AbilitySwitchPanel.toggle()
	if os.clock() - lastToggle < TOGGLE_COOLDOWN then
		return
	end
	lastToggle = os.clock()
	if isOpen then
		close()
	elseif MenuManager.anyOpen() then
		MenuManager.closeAll() -- the next press opens the picker
	else
		open()
	end
end

function AbilitySwitchPanel:Init()
	-- Idempotent bind (SelectionController may also bind); no-op if already bound.
	GridSelector.bind()
end

function AbilitySwitchPanel:Start()
	-- Same as the match picker: a shelf reset while this is open takes the loaned tiles away and
	-- re-reads the clocks on what is left.
	StockAccess.onChange(function()
		if isOpen then
			renderSlot(activeSlot)
		end
	end)

	Network.onClient("TrainingState", function(state)
		local wasInTraining = inTraining
		inTraining = state == true
		if not inTraining then
			close()
		elseif not wasInTraining then
			-- Entering training opens the picker straight away: pick Q→E→R (onPick auto-advances and
			-- closes on the last slot) before driving. Deferred until data is ready, else the grid
			-- opens against an empty OwnedAbilities.
			DataController:OnReady(function()
				if not inTraining then
					return
				end
				-- The picker can be closed without touching a slot, so warm what's already
				-- equipped too -- onPick only covers what they change.
				for _, id in loadout() do
					AssetPreload.warmAbility(id)
				end
				if not isOpen then
					-- A lobby panel still up (the zone change closes them, but this remote can beat
					-- that observer) would make open() stand down and skip the entry picker entirely.
					MenuManager.closeAll()
					open()
				end
			end)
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

	-- The other half of the open() guard above: a menu reached while this is up (the garage on M, the
	-- backpack from the hotbar, a gamepad shortcut) hands the screen over rather than sharing it.
	MenuManager.observe(function(_, menuOpen)
		if menuOpen and isOpen then
			close()
		end
	end)

	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		-- Pad presses reach past gameProcessed, as everywhere else a controller has to: the flag rides
		-- every face button while anything is selectable, and a pad has no typing to protect.
		local pad = string.sub(input.UserInputType.Name, 1, 7) == "Gamepad"
		if gameProcessed and not pad then
			return
		end
		if input.KeyCode ~= OPEN_KEY and not (pad and input.KeyCode == OPEN_PAD) then
			return
		end
		if not inTraining and not isOpen then
			return -- T is an ability CAST key outside here (KeybindConfig.ABILITY_KEYS)
		end
		AbilitySwitchPanel.toggle()
	end)
end

return AbilitySwitchPanel
