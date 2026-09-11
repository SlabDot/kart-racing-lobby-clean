--!nonstrict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@title: SelectionController
--@author: Catalinz9
--[[@description:
	Post-vote loadout picker. Driven by the RoundPhase remote: opens when the server
	enters Enums.Phase.Selection (between Voting and Loading), closes on any other phase.

	Now built on the shared GridSelector helper (the authored SelectorUI.KartSelector design)
	instead of a bespoke 3D-preview garage. One tab per ability slot (Q / E / R), each showing
	the ability roster; the picked ability is assigned to that slot.

	Only abilities are picked here; the kart stays whatever was equipped in the garage, so
	spawnKartsAtMap reads that at Loading. Ability equips route through the existing
	server-gated remote (ownership enforced server-side):
		ReplicatedStorage.Events.AbilityEquipRequest(abilityId, slotIndex)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Config = ReplicatedStorage:WaitForChild("Config")
local Network = require(Shared:WaitForChild("Network"))
local Enums = require(Shared:WaitForChild("Enums"))
local RarityConfig = require(Config:WaitForChild("RarityConfig"))
local DuoConfig = require(Config:WaitForChild("DuoConfig"))
local RankConfig = require(Config:WaitForChild("RankConfig"))
local AbilityShopConfig = require(Config:WaitForChild("AbilityShopConfig"))
local AbilityConfigs = require(Shared:WaitForChild("Abilities"))
local AbilitySlotConfig = require(Shared:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("AbilitySlotConfig"))
-- WaitForChild like every other require here: a bare index races replication on a slow client and
-- throws during boot, which is the whole reason this file is written this way.
local TutorialConfig = require(Config:WaitForChild("TutorialConfig"))

local GridSelector = require(script.Parent:WaitForChild("GridSelector"))
local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)
local MatchView = require(script.Parent:WaitForChild("MatchViewController"))
local UI = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UI"))
local Loop = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("Loop"))
local UiSound = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UiSound"))
local GamepadNav = require(script:FindFirstAncestor("Controllers"):WaitForChild("System"):WaitForChild("GamepadNavController"))
local InputGather = require(script:FindFirstAncestor("Controllers"):WaitForChild("KartController"):WaitForChild("Input"):WaitForChild("InputGather"))
local BootGate = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("BootGate"))
local Keybinds = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("Keybinds"))
local AbilityIcon = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("AbilityIcon"))
local DataController = require(script.Parent.Parent:WaitForChild("DataController"))
local AssetPreload = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("AssetPreload"))
local StockAccess = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("StockAccess"))
local StockShopConfig = require(Config:WaitForChild("StockShopConfig"))
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))

local SelectionController = {}

-- state
local isOpen = false
local endsAt: number? = nil
local activeSlot = 1
local URGENT_AT = 5 -- seconds left when the clock turns red and starts ticking
local LOCKIN_HOLD = 1.4 -- beat between the last pick and telling the server we're ready
-- ...but not in a FIRST race. That beat is there to let a player admire a loadout they chose between
-- alternatives; the tutorial pins exactly three abilities into three slots, so there was no choice to
-- sit with -- and a first-timer sitting on a dead screen waiting for something to happen is the worst
-- possible answer to "what do I do now". Selection ends the moment the server sees this, so it is
-- what makes the countdown start straight after the last pick.
local TUTORIAL_LOCKIN_HOLD = 0.2
-- Between a pick and the tab stepping to the next slot. Long enough that the pick is seen landing on
-- the slot it was made in, short enough not to read as lag: ~4 frames.
local ADVANCE_BEAT = 0.07
local LOCKIN_DIM = 0.22 -- and the shorter one before the grid greys out, so the pick's punch finishes
local VOTE_HANDOFF_WAIT = 3 -- ceiling on waiting for the map vote to clear before we draw over it
-- Below this a replayed ban is a screen that closes as it opens, so the picker just takes the time.
local BAN_REPLAY_FLOOR = 1.5
local lockedIn = false -- the whole loadout is set; stops the lock-in celebration repeating
-- THE BAN VOTE (ranked only), run on this same screen at the head of Selection: no tabs, the whole
-- ability roster, one press. `banned` outlives it -- the picker below must not offer what was taken.
local banMode = false
local banSpent = false
local banned: { string } = {}
-- The beat between the last vote and the picker (RankConfig.Ban.RevealSeconds): the grid is still the
-- ban roster, stamped with what went, and no packet may reopen it underneath the reveal.
local banRevealing = false
-- The vote is broadcast ONCE, and on a teleported match server it lands while the join screen is
-- still up. Held here instead of dropped, then replayed with the clock it has left.
local heldBan: { payload: any, at: number }? = nil
local slotAbilities: { string } = {} -- local mirror of EquippedAbilities
local close: () -> () -- onPick dismisses the screen itself on lock-in

-- ONE NEW ABILITY PER ROUND IN A TUTORIAL: round 1 offers slot 1 alone, round 2 offers the one they
-- already have plus the next, and so on. Narrowing only -- the authored tab bar still caps the top end.
-- The server refuses an equip into any slot past this anyway (TutorialService.lockedSlots), so a tab
-- drawn here that it would decline reads as a pick that silently did not take.
-- The series round this picker is opening for, or nil when this is not a tutorial.
local function tutorialRound(): number?
	if Players.LocalPlayer:GetAttribute("InTutorial") ~= true then
		return nil
	end
	local matchId = Players.LocalPlayer:GetAttribute("MatchId")
	local scene = if MatchLayer.isMatch(matchId) then MatchScene.scene(matchId :: string) else nil
	local round = scene and tonumber(scene:GetAttribute("SeriesRound"))
	return math.max(if type(round) == "number" then math.floor(round) else 1, 1)
end

local function tutorialSlotCap(): number?
	local round = tutorialRound()
	return if round then math.clamp(round, 1, AbilitySlotConfig.DEFAULT_SLOTS) else nil
end

-- What the grid may OFFER this round. Read off the LESSONS, because they are what actually hands an
-- ability over -- AllowedAbilities is the whole tutorial rack and says nothing about when. An ability
-- whose beat has not come round is not dimmed, it is absent: a first-timer shown a card they cannot
-- have spends the pick wondering why it will not take.
local function tutorialOffer(round: number): { string }
	local out: { string } = {}
	for _, lesson in TutorialConfig.Lessons do
		if (lesson.round or 1) <= round and not table.find(out, lesson.ability) then
			table.insert(out, lesson.ability)
		end
	end
	return out
end

-- The authored tab bar caps how many slots this screen can edit; past that needs more authored
-- tabs, not code.
local function slotCount(): number
	return math.min(AbilitySlotConfig.DEFAULT_SLOTS, GridSelector.slotCount(), tutorialSlotCap() or math.huge)
end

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

local abilityImage = AbilityIcon.image

-- ── tab rendering ────────────────────────────────────────────────────────────
-- One ability slot's roster. Every tab shows the SAME abilities in the same order — the ones already
-- chosen in another slot come back dimmed and unpickable rather than being pulled out of the grid.
-- Removing them re-flowed every tile on each pick, which read as the whole screen refreshing.
-- (The unique-loadout rule is enforced server-side either way.)
-- AbilityShopConfig.PinnedOrder leads, then Common first, Mythic last, then alphabetical — the same
-- low-to-high aisle the garage rail lays out, because playerIds() is catalogue order and reads as random
-- tiers. Ranked on the ability's OWN tier, not the equipped skin's: a skin would otherwise move the tile
-- it is worn on to a different row of the grid.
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

-- What this player may choose from. Normally everything they own; during a tutorial race, only
-- TutorialConfig.AllowedAbilities — the server refuses anything else anyway (AbilityService), so
-- offering it here would just be a tile that silently fails.
-- Does the shelf lend into the race this picker is opening for? Casual and training, yes; ranked and
-- the tutorial, no. Asked of the SAME rule the server enforces (StockShopConfig.lendsIn), so the grid
-- never offers a tile AbilityEquipRequest is about to refuse -- the tile picks optimistically and then
-- auto-advances, so an offer the server declines reads as a pick that silently did not take.
local function loansAllowed(): boolean
	local matchId = Players.LocalPlayer:GetAttribute("MatchId")
	local scene = if MatchLayer.isMatch(matchId) then MatchScene.scene(matchId :: string) else nil
	local mode = scene and scene:GetAttribute("Mode")
	return StockShopConfig.lendsIn(
		if typeof(mode) == "string" then mode else nil,
		Players.LocalPlayer:GetAttribute("InTutorial") == true)
end

-- The temporary abilities still running: abilityId -> the instant it ends. Rented out of the
-- inventory (Config/TokenConfig), and refused in exactly the places a stock loan is -- so this is
-- read behind the same `loansAllowed` gate, which is what keeps a rental out of ranked.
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

-- A tile's clock, or nil. Only for an ability the player does NOT own: a shelved one they bought is
-- theirs for good, and putting a countdown on it would say the opposite.
local function loanStamp(id: string): number?
	local o = DataController:Get("OwnedAbilities")
	if type(o) == "table" and table.find(o, id) then
		return nil
	end
	if not loansAllowed() then
		return nil
	end
	-- A RENTAL runs to its own instant, not to the shelf reset: the two clocks are unrelated, and a
	-- rented ability wearing the shelf's countdown expires on screen an hour before it really does.
	local rental = rentals()[id]
	if rental then
		return rental
	end
	return if StockAccess.has(id) then StockAccess.resetsAt() else nil
end

-- ...plus whatever the stock shelf is LENDING this cycle. The server gates equip and cast on the same
-- shelf (AbilityService.hasAccess), so these are real picks, not an advert -- they simply stop working
-- when the shelf turns over, which is what the tile's clock counts down to.
local function owned(): { string }
	local o = DataController:Get("OwnedAbilities")
	local list = if type(o) == "table" then table.clone(o) else {}
	if loansAllowed() then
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
	end
	local round = tutorialRound()
	if not round then
		return list
	end
	local offer = tutorialOffer(round)
	if #offer == 0 then
		offer = TutorialConfig.AllowedAbilities -- a rack with no lessons behind it still has to be pickable
	end
	local out: { string } = {}
	for _, id in offer do
		if table.find(list, id) then
			table.insert(out, id)
		end
	end
	return if #out > 0 then out else list
end

-- Walk what the player OWNS, not the catalogue: AbilityEquipRequest refuses anything else
-- ("not-owned") while the tile picks optimistically and auto-advances, so an unowned tile reads
-- as equipped here and then races with the old loadout. No admin-only filter for the same reason
-- the training picker skips one -- an admin ability only enters a profile by being handed over.
-- A BANNED ability stays in the grid, stamped and unpickable, rather than being dropped out of it.
-- Pulling it left the vote with nothing to show for itself on this screen: the card the opponent took
-- was simply not where the player had always found it, which reads as a bug and not as a ban.
local function renderSlot(slotIndex: number)
	local items = {}
	for _, id in owned() do
		local cfg = if type(id) == "string" then AbilityConfigs.get(id) else nil
		if not cfg or cfg.Disabled then continue end
		local isBanned = table.find(banned, id) ~= nil
		local takenElsewhere = false
		for j = 1, slotCount() do
			if j ~= slotIndex and slotAbilities[j] == id then
				takenElsewhere = true
				break
			end
		end
		table.insert(items, {
			id = id,
			name = AbilityIcon.name(id) or cfg.Name or id,
			image = abilityImage(id),
			disabled = takenElsewhere or isBanned,
			banned = isBanned,
			loanUntil = loanStamp(id),
		})
	end
	table.sort(items, byRarity)
	GridSelector.setItems(items)

	local equipped = slotAbilities[slotIndex]
	GridSelector.setSelected((equipped ~= nil and equipped ~= "") and equipped or nil)
end

-- Header text for the current step, so the loadout reads one-by-one (Q -> E -> R).
local function titleForSlot(index: number): string
	-- No key on touch, and the header must not carry the gap where one would have been.
	local key = Keybinds.slotLabel(index)
	return if #key > 0 then ("Choose Ability (%s)"):format(key) else "Choose Ability"
end

-- The card to point at for `slotIndex`: this slot's recommendation, unless the player already put it
-- in ANOTHER slot -- picking their own order is allowed, and a hint on a card that is now dimmed is
-- an instruction they cannot follow. Falls through to any allowed ability still free, and to nothing
-- once the slot is filled or every option is spoken for.
local function tutorialHintFor(slotIndex: number): string?
	local function freeElsewhere(id: string?): boolean
		if not id then
			return false
		end
		for j = 1, slotCount() do
			if j ~= slotIndex and slotAbilities[j] == id then
				return false
			end
		end
		return slotAbilities[slotIndex] ~= id
	end
	local pick = TutorialConfig.RecommendedAbilities[slotIndex]
	if freeElsewhere(pick) then
		return pick
	end
	for _, id in TutorialConfig.RecommendedAbilities do
		if freeElsewhere(id) then
			return id
		end
	end
	return nil
end

local applyTutorialHint: () -> ()

local function selectTab(index: number)
	if index < 1 or index > slotCount() then
		return
	end
	activeSlot = index
	GridSelector.setActiveTab(index)
	GridSelector.setTitle(titleForSlot(index))
	renderSlot(index)
	-- Tutorial: point at the card for this slot and leave it pulsing until they pick. renderSlot has
	-- to run first — the highlight attaches to a tile, and the tiles for this slot were just rebuilt.
	--
	-- InTutorial is stamped by TutorialService on the SERVER; if it has not replicated to this client
	-- yet (or the race was started by hand rather than by the tutorial) there is no hint at all, which
	-- is the first thing to check when the picker shows no click icon.
	applyTutorialHint()
end

-- Point at this slot's recommended card, if the player is in a tutorial and one is still free. Its own
-- function because the answer can change while the tab stays put: InTutorial lands from the server and
-- can arrive AFTER the picker has opened, which is a first race with no hint anywhere.
function applyTutorialHint()
	if not isOpen then
		return
	end
	local inTutorial = Players.LocalPlayer:GetAttribute("InTutorial") == true
	local hint = if inTutorial then tutorialHintFor(activeSlot) else nil
	Log.printf("[Selection] tab %d | InTutorial=%s hint=%s equipped=%s", activeSlot, tostring(inTutorial),
		tostring(hint), tostring(slotAbilities[activeSlot]))
	if inTutorial then
		GridSelector.highlight(hint)
	end
end

-- Mirror the loadout into the upper tab bar: each tab shows the art AND the tier of the ability sitting
-- in that slot (blank while it's empty — the authored tab carries its own key badge).
local function refreshTabIcons()
	for i = 1, slotCount() do
		GridSelector.setTabContent(i, slotAbilities[i])
	end
end

-- ── tile pick dispatch ────────────────────────────────────────────────────────
local onPick: (id: string) -> ()

-- The Random tile: take one of the cards this slot could actually have taken. Drawn from the same
-- filtered roster the grid is showing, so it can never land on a banned ability, one the tutorial
-- disallows, or one already sitting in another slot -- picking those is what a dimmed tile means.
local function onShuffle()
	local choices: { string } = {}
	for _, id in owned() do
		local cfg = if type(id) == "string" then AbilityConfigs.get(id) else nil
		if not cfg or cfg.Disabled or table.find(banned, id) then continue end
		local taken = false
		for j = 1, slotCount() do
			if j ~= activeSlot and slotAbilities[j] == id then
				taken = true
				break
			end
		end
		if not taken and id ~= slotAbilities[activeSlot] then
			table.insert(choices, id)
		end
	end
	if #choices > 0 then
		onPick(choices[math.random(1, #choices)])
	end
end

function onPick(id: string)
	local slotIndex = activeSlot
	fireEquip("AbilityEquipRequest", id, slotIndex)
	slotAbilities[slotIndex] = id -- optimistic; OnChange re-asserts
	AssetPreload.warmAbility(id) -- the grid is still up; cache it before the grid spawns
	GridSelector.setSelected(id)
	-- This slot is decided, whichever card they took — stop pointing at once rather than waiting for
	-- the tab to advance. On ANY pick, not just the hinted one: the last slot never auto-advances, so
	-- a hint left up there would pulse forever on a slot that is already filled.
	GridSelector.highlight(nil)
	refreshTabIcons() -- reflect the pick in the upper tab bar
	-- Sequential flow: after picking, step to the next ability tab (Q -> E -> R) so the player fills
	-- the loadout in order. Stops on the last tab, and only advances if they haven't switched tabs
	-- meanwhile. The pick blip belongs to GridSelector now (it owns the tile that was clicked).
	--
	-- ADVANCE_BEAT is the whole "why does this feel laggy": everything else about a pick lands on the
	-- click frame (the blip, the tile punch, the glow, the tab icon), so this delay IS the click's
	-- visible result and 0.18s of it reads as the UI thinking about it. Not zero, though -- the next
	-- slot's grid arrives under a cursor that has just clicked, and a double-click would spend two
	-- slots in one gesture.
	local fromTab = activeSlot
	if fromTab < slotCount() then
		task.delay(ADVANCE_BEAT, function()
			if isOpen and activeSlot == fromTab then
				selectTab(fromTab + 1)
			end
		end)
	else
		-- Last slot picked: the loadout is set. Tell the server we're ready so Selection can end as
		-- soon as everyone's locked in (rather than burning the whole timer), then drop the picker and
		-- give the view to our own kart — it's been sitting on the grid since Selection opened, so
		-- there's nothing to wait for locally while the rest of the lobby finishes picking.
		-- The LOCKIN_HOLD beat is the only thing that buys the player time to see their own loadout
		-- confirmed before the screen leaves.
		-- Committing the last slot is the one real milestone here; guarded so re-picking a slot
		-- afterwards does not re-fire the fanfare.
		if not lockedIn then
			lockedIn = true
			-- Gray the whole grid, the card just taken included: for LOCKIN_HOLD the screen is still up
			-- with nothing left to do on it, and a bright hoverable card there invites a click that goes
			-- nowhere. After a beat, because setSelected's punch IS the pick landing and locking settles
			-- every tile to rest — do it in the same frame and the confirmation is cut off at the knees.
			task.delay(LOCKIN_DIM, function()
				if isOpen then
					GridSelector.setLocked(true)
				end
			end)
			-- Every slot is chosen: give the kart back now rather than at close(), so the LOCKIN_HOLD beat
			-- is spent admiring a loadout you can already move with.
			InputGather.uiLocked = false
			UiSound.play(UiSound.REWARD, 0.55)
			local hold = if Players.LocalPlayer:GetAttribute("InTutorial") == true
				then TUTORIAL_LOCKIN_HOLD
				else LOCKIN_HOLD
			task.delay(hold, function()
				if not isOpen then return end
				fireEquip("SelectionReady")
				close()
				MatchView.releaseToKart()
			end)
		end
		GridSelector.setTitle("LOADOUT SET!") -- SHORT on purpose: the header is TextScaled with a
		-- 44px cap, so the old 38-char "LOADOUT SET - WAITING FOR PLAYERS..." rendered at less than
		-- half the size of every other title on this screen and could not be read.
	end
end

-- ── the clock ─────────────────────────────────────────────────────────────────
-- One rounding rule for every caller. present() used to ceil while the poll loop floored, so opening
-- the picker showed a second that corrected itself a quarter-second later -- now that the clock ticks
-- audibly that reads as a stutter on the first beat.
local function pushTimer()
	if not endsAt then
		GridSelector.setTimer("")
		return
	end
	local left = math.max(0, math.floor(endsAt - os.clock() + 0.5))
	GridSelector.setTimer(left .. "s", left <= URGENT_AT)
end

-- ── open / close ──────────────────────────────────────────────────────────────
-- The VISUAL half of opening, split out so it can be held back behind the map vote's winner screen.
-- State (isOpen / endsAt / the loadout) is set in open() the moment the phase arrives, so the
-- countdown stays honest no matter how long this waits.
local function present()
	Log.print(("[SelProbe] present() slotCount=%d exclusive=%s"):format(slotCount(), tostring(UI.exclusiveActive())))
	local labels = {}
	for i = 1, slotCount() do
		labels[i] = Keybinds.slotLabel(i)
	end

	-- Claim the screen BEFORE the selector shows itself. SelectorUI is a unit an exclusive context can
	-- blank, and one is routinely still up when a match forms (`matchmaking` is held while queueing) —
	-- unclaimed, the picker was hidden the frame it opened and, being SELF_OWNED, never handed back.
	UI.setContext("selection", true, "Selection")

	-- The whole layout lives in StarterGui.ModalUI.SelectorUI.KartSelector (design it there).
	GridSelector.open({
		title = titleForSlot(1),
		tabs = labels,
		onTab = selectTab,
		onSelect = onPick,
		onShuffle = onShuffle,
	})

	-- AFTER open, which rebuilds the tab list. nil outside a tutorial, so this restores the full bar
	-- as well as narrowing it.
	GridSelector.setTabLimit(tutorialSlotCap())

	-- Read the remaining time off endsAt rather than the original duration: any wait above has
	-- already eaten into it, and showing the full duration here would start the clock on a lie.
	pushTimer()
	selectTab(1)
	refreshTabIcons()

	-- A grid of cards on a timer is the worst possible screen to step through one selection at a time,
	-- and this is not a MenuManager panel, so the pointer has to be asked for by name. Claimed rather
	-- than toggled: Selection runs inside the match zone, where the pointer is normally taken away.
	GamepadNav.claimPointer()
	-- You are already sitting in your kart on the grid while this is up, so without this you can drive
	-- off and cast during the picker — with whatever loadout the last race left you.
	InputGather.uiLocked = true
end

-- One card per ability in the match's roster, blocked ones dimmed. Every ability, not just the
-- player's: the ban worth spending is usually on something the opponent brought.
--
-- `gone` is the subset that is blocked because it was actually BANNED, which is the only kind worth
-- stamping: the rest of `blocked` is the rack-protection rule, and a deny sign there would read as a
-- ban nobody spent.
local function renderBan(candidates: { string }, blocked: { [string]: boolean }, gone: { string })
	local items = {}
	for _, id in candidates do
		local cfg = AbilityConfigs.get(id)
		if not cfg or cfg.Disabled then continue end
		table.insert(items, {
			id = id,
			name = AbilityIcon.name(id) or cfg.Name or id,
			image = abilityImage(id),
			disabled = blocked[id] == true,
			banned = table.find(gone, id) ~= nil,
		})
	end
	table.sort(items, byRarity)
	GridSelector.setItems(items)
end

-- `theirs` is a ban already spent by a teammate: the screen settles the same way, but there is
-- nothing to tell the server.
--
-- THE STAMP SAYS BANNED, so the header no longer has to. It says what the player is now doing instead
-- -- waiting -- which is the question a locked grid with no clock left on it actually raises. The
-- deny sign lands here rather than on the server's echo so it answers the press on the frame it
-- happened; the echo re-asserts it a round trip later and agrees.
local function showBan(id: string, theirs: boolean?)
	if banSpent then
		return
	end
	banSpent = true
	if not theirs then
		fireEquip(RankConfig.Ban.PickRemote, id)
	end
	if not table.find(banned, id) then
		table.insert(banned, id)
	end
	GridSelector.setSelected(id)
	GridSelector.setBanned(id)
	GridSelector.setLocked(true)
	GridSelector.setTitle(if theirs then "TEAMMATE BANNED IT - WAITING FOR OPPONENT"
		else "WAITING FOR OPPONENT TO BAN")
end

local function open(duration: number?)
	Log.print(("[SelProbe] open() bound=%s isOpen=%s voteActive=%s dur=%s")
		:format(tostring(GridSelector.isBound()), tostring(isOpen), tostring(UI.contextActive("vote")), tostring(duration)))
	if not GridSelector.isBound() then return end
	-- Idempotent: a re-sync or duplicate Selection broadcast must NOT reset us to the first
	-- tab (that was the "loops back to the first" bug). Just refresh the timer and bail.
	if isOpen then
		if type(duration) == "number" then endsAt = os.clock() + duration end
		return
	end
	isOpen = true
	lockedIn = false
	endsAt = if type(duration) == "number" then os.clock() + duration else nil
	activeSlot = 1
	slotAbilities = {}

	-- The map vote holds its winner on screen for a beat after resolving, so opening now would draw
	-- the picker straight over the map grid -- both screens live at once, which is exactly what you
	-- see as "the map behind". Wait for the vote to release its context first. Bounded, so a stuck
	-- vote context can never swallow the selection screen entirely.
	if UI.contextActive("vote") then
		task.spawn(function()
			local deadline = os.clock() + VOTE_HANDOFF_WAIT
			while UI.contextActive("vote") and os.clock() < deadline do
				task.wait(0.05)
			end
			if isOpen then
				present()
			end
		end)
		return
	end
	present()
end

function close()
	isOpen = false
	banMode = false
	banSpent = false
	banRevealing = false
	banned = {}
	lockedIn = false
	endsAt = nil
	slotAbilities = {}
	activeSlot = 1
	GridSelector.close()
	UI.setContext("selection", false, "Selection")
	GamepadNav.releasePointer() -- the race is next; a pointer must not survive into it
	-- Unconditional, not just on lock-in: the timer running out closes this too, and a player who never
	-- picked must still be able to drive.
	InputGather.uiLocked = false
end

-- The ban screen. Opened by the server's own packet rather than by the phase: the vote is the head of
-- Selection, and the picker must not draw over it.
local function onBanOpen(payload: any)
	if type(payload) ~= "table" then
		return
	end
	if BootGate.isActive() then
		heldBan = { payload = payload, at = os.clock() }
		return
	end
	-- The vote is over and the result is being read. A late re-deal here would swap the stamps out
	-- from under the reveal and then hand the screen to the picker anyway.
	if banRevealing then
		return
	end
	local duration = tonumber(payload.duration) or 0
	local gone = if type(payload.banned) == "table" then payload.banned else {}
	-- A re-deal (someone else banned a card out from under us) carries no clock: the one already
	-- running is the same window, and restarting it here would add seconds nobody has.
	if banMode then
		if duration > 0 then
			endsAt = os.clock() + duration
		end
		banned = gone
		renderBan(payload.candidates or {}, payload.blocked or {}, gone)
		-- AFTER the re-render, never before: setItems would overwrite the selection showBan just drew.
		if type(payload.taken) == "string" then
			showBan(payload.taken, true)
		end
		return
	end
	isOpen, banMode, banSpent = true, true, false
	banned = gone
	endsAt = if duration > 0 then os.clock() + duration else nil
	UI.setContext("selection", true, "Selection")
	GridSelector.open({
		title = "BAN AN ABILITY",
		tabs = {},
		onSelect = function(id: string)
			showBan(id)
		end,
	})
	renderBan(payload.candidates or {}, payload.blocked or {}, gone)
	pushTimer()
	GamepadNav.claimPointer()
	InputGather.uiLocked = true
	if type(payload.taken) == "string" then
		showBan(payload.taken, true) -- a teammate got there first
	end
end

-- What the OTHER sides took. `mine` is this side's own ban, and no two sides can hold the same id, so
-- taking it out leaves exactly the news: the thing the player did not choose and has to race without.
local function theirBan(payload: any): string?
	if type(payload.bans) ~= "table" then
		return nil
	end
	local out: string? = nil
	for _, ban in payload.bans do
		if type(ban) == "table" and type(ban.id) == "string" and ban.id ~= payload.mine then
			if out then
				return nil -- more than one opposing ban; the stamps say it better than a header could
			end
			out = ban.id
		end
	end
	return out
end

-- The vote closed. Straight into the loadout picker on the same screen -- closing and reopening it
-- would sink the widget away and bring it back for no reason the player can see.
--
-- ...but not on the same FRAME. The bans are held up for a beat first: the grid keeps every card it
-- was already showing and the ones that went get the deny sign, so the player reads the result on the
-- screen they were looking at. Without it the only trace of the opponent's ban was an ability quietly
-- absent from a picker that had just replaced the grid.
local function onBanState(payload: any)
	if type(payload) ~= "table" then
		return
	end
	heldBan = nil -- the window is over; a held packet must not draw the ban over the picker
	banned = if type(payload.banned) == "table" then payload.banned else {}
	if not banMode then
		return
	end
	banMode = false
	lockedIn = false
	activeSlot = 1
	slotAbilities = {}
	-- Off the packet, not off the end of the beat: the server started the Selection clock when it sent
	-- this, so the reveal is spent out of it. Counting from present() would promise seconds that are
	-- already gone and leave the picker still up when the phase ends.
	endsAt = os.clock() + (tonumber(payload.selectionTime) or 0)

	for _, id in banned do
		GridSelector.setBanned(id)
	end
	GridSelector.setSelected(nil) -- the halo said "your pick"; the stamps say it for both sides now
	GridSelector.setLocked(true)
	local theirs = theirBan(payload)
	GridSelector.setTitle(if theirs then ("BANNED: %s"):format(AbilityIcon.name(theirs) or theirs)
		else "ABILITIES BANNED")

	banRevealing = true
	task.delay(RankConfig.Ban.RevealSeconds, function()
		if not banRevealing then
			return -- the screen closed under us (phase ended, player left the match)
		end
		banRevealing = false
		present()
	end)
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then return end
	Log.print(("[SelProbe] RoundPhase=%s boot=%s duo=%s"):format(tostring(payload.phase), tostring(BootGate.isActive()),
		tostring(type(payload.data) == "table" and payload.data.duo)))
	-- Don't open under the join loading screen; BootGate.onRelease re-syncs once it's gone.
	if BootGate.isActive() then return end
	if payload.phase == Enums.Phase.Selection then
		-- A duo match spends the head of Selection on the seat pick, and the gunner never picks
		-- abilities at all — so the picker opens on the role packet (below), not on the phase.
		-- Ranked spends it on the ban vote, which opens on its own packet for the same reason.
		if type(payload.data) == "table" and (payload.data.duo or payload.data.ban) then
			return
		end
		open(payload.duration)
		return
	end
	if isOpen then
		close()
	end
	-- The grid is built and every racer's rack is stamped on their kart by now, and nobody can cast
	-- until GO — so this is the last quiet moment before the abilities in this match are needed. Warms
	-- what the FIELD carries, not just what we picked: the cast that stutters is usually the one aimed
	-- at us. Off the phase, not off close(), so a duo match and the tutorial get it too.
	if payload.phase == Enums.Phase.Loading or payload.phase == Enums.Phase.Countdown then
		task.spawn(AssetPreload.warmRacers)
	end
end

local function onDuoRole(payload: any)
	if type(payload) ~= "table" or payload.role ~= DuoConfig.Driver then
		return
	end
	if BootGate.isActive() then
		return
	end
	open(tonumber(payload.selectionTime))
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

	-- The shelf can turn over with the picker up: the tiles it was lending have to leave the grid the
	-- moment they stop working, and the clocks on the rest re-read the new reset.
	StockAccess.onChange(function()
		if isOpen and not banMode then
			renderSlot(activeSlot)
		end
	end)

	Network.onClient("RoundPhase", onRoundPhase)
	Network.onClient(DuoConfig.StateRemote, onDuoRole)
	Network.onClient(RankConfig.Ban.OpenRemote, onBanOpen)
	Network.onClient(RankConfig.Ban.StateRemote, onBanState)
	pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)

	BootGate.onRelease(function()
		local held = heldBan
		heldBan = nil
		if held and not banMode then
			local left = (tonumber(held.payload.duration) or 0) - (os.clock() - held.at)
			if left > BAN_REPLAY_FLOOR then
				held.payload.duration = left
				onBanOpen(held.payload)
			end
		end
		pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)
	end)

	-- The tutorial flag is stamped server-side and can land after the picker is already up (a teleported
	-- match server stamps it on arrival), and the roster is filtered on it too — so re-ask instead of
	-- living with whatever was true the instant the tab opened.
	Players.LocalPlayer:GetAttributeChangedSignal("InTutorial"):Connect(function()
		if isOpen then
			renderSlot(activeSlot)
			applyTutorialHint()
		end
	end)

	-- No server-data re-render: the loadout UI is driven by the player's own picks (the
	-- session), so re-rendering on every EquippedAbilities change just fought the
	-- auto-advance (the "click -> next -> back" flicker).
	-- The roster is the exception -- it IS server data now that the grid lists only what's owned,
	-- and a gift landing mid-selection must not leave the picker showing a stale set.
	-- Behind OnReady: OnChange needs the replica and hard-errors without it, and Start runs on the boot
	-- thread, which can beat the profile down the wire. That threw during Start and took the whole
	-- controller with it, so the picker lost its timer loop and its phase wiring too -- a roster refresh
	-- is not worth failing boot over. OnReady fires immediately when the data is already in.
	DataController:OnReady(function()
		DataController:OnChange("OwnedAbilities", function()
			if isOpen then
				renderSlot(activeSlot)
			end
		end)
	end)

	Loop.every(0.25, pushTimer, { active = function()
		return isOpen and endsAt ~= nil
	end })
end

return SelectionController
