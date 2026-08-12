--!nonstrict
--@title: WinStatsController
--[[@description:
	The stat cards of the authored win screen — StarterGui.WinPanel.Panels:
		Slot1   -- centre readout: YOU in a team match, 1st place in FFA
		Slot2   -- 2nd place (FFA only)
		Slot3   -- 3rd place (FFA only)
	Each slot is a full authored panel — UserPanel (DisplayName / @Username / place / avatar bust) and
	Stats.Main.Content, whose rows carry a `Stat` attribute (PLACE / TIME / LAPS / VOLTS) naming which
	value goes in. Everything about the screen is Studio's: slot placement, row order, row labels,
	fonts, sizes. This fills the VALUES and runs the reveal, nothing else.

	Two modes off the same design, decided from the results' team sizes:
	  * TEAM (any team has >1 member): Slot1 = you; the other slots stay hidden.
	  * FFA (everyone their own team): the top 3 fill the slots by the slot's own `Rank` attribute.

	Driven by Scoreboard (Match.luau in-lobby, RoundService on a match server). The other two WinPanel
	sections are owned elsewhere: `Banner` by WinnerShowcaseController, `Actions` (rematch / leave /
	player card) by RematchBarController. Coexists with the MatchOnly RaceResults card. A missing
	authored node disables it gracefully.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local DisplayName = require(Shared.DisplayName)

local SharedUI = script.Parent.Parent:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Money = require(SharedUI:WaitForChild("Money"))

local WinStatsController = {}

local player = Players.LocalPlayer

local screen: Frame?
local slots: { [number]: Frame } = {} -- finish rank -> authored panel

-- Walk a name path, nil if any link is missing (authored trees vary; never assume).
local function pathTo(root: Instance?, ...): any
	local node: any = root
	for _, name in { ... } do
		if not node then
			return nil
		end
		node = node:FindFirstChild(name)
	end
	return node
end

local function setText(label: TextLabel?, text: string)
	if label then
		label.Text = text
	end
end

-- Authored widgets ship their text as a Title + Shadow pair.
local function setPair(holder: Instance?, text: string)
	if not holder then
		return
	end
	setText(holder:FindFirstChild("Title"), text)
	setText(holder:FindFirstChild("Shadow"), text)
end

local function ordinal(n: number): string
	local two = n % 100
	if two >= 11 and two <= 13 then
		return `{n}th`
	end
	local suffix = ({ "st", "nd", "rd" })[n % 10] or "th"
	return `{n}{suffix}`
end

local function formatTime(sec: number): string
	local m = math.floor(sec / 60)
	return string.format("%d:%04.1f", m, sec - m * 60)
end

-- ── panels ──────────────────────────────────────────────────────────────────
local function rowsOf(panel: Frame?): { Frame }
	local out: { Frame } = {}
	local content = pathTo(panel, "Stats", "Main", "Content")
	if content then
		for _, c in content:GetChildren() do
			if c:IsA("Frame") then
				table.insert(out, c)
			end
		end
	end
	return out
end

-- Which value a row wants. The authored `Stat` attribute is the contract; the row's name is the
-- fallback so a slot cloned in Studio without the attribute still fills.
local function statKey(row: Frame): string
	local attr = row:GetAttribute("Stat")
	return string.upper(if type(attr) == "string" and attr ~= "" then attr else row.Name)
end

local function statValue(key: string, entry: any): string?
	if key == "PLACE" then
		return ordinal(tonumber(entry.position) or 0)
	elseif key == "TIME" then
		return if type(entry.raceTime) == "number" then formatTime(entry.raceTime) else "DNF"
	elseif key == "LAPS" then
		return Money.comma(tonumber(entry.lap) or 0)
	elseif key == "VOLTS" then
		return `+{Money.comma(tonumber(entry.coins) or 0)}`
	end
	return nil -- a row we have no number for keeps whatever Studio put in it
end

-- The row's readout: `Value` is the name to author, `Assists` the one the imported design shipped with.
local function valueOf(row: Frame): Instance?
	return row:FindFirstChild("Value") or row:FindFirstChild("Assists")
end

local function fillPanel(panel: Frame?, entry: any)
	if not (panel and entry) then
		return
	end
	local uid = tonumber(entry.userId) or 0
	local p = Players:GetPlayerByUserId(uid)
	local display = (p and p.DisplayName) or entry.name or "Racer"
	local place = ordinal(tonumber(entry.position) or 0)

	setPair(pathTo(panel, "UserPanel", "User", "DisplayName"), DisplayName.clip(display))
	-- entry.user is an AI racer's rolled handle; its row reads like a player's rather than a blank.
	local handle = if p then p.Name elseif typeof(entry.user) == "string" then entry.user else nil
	setText(pathTo(panel, "UserPanel", "User", "Username", "Title"), if handle then DisplayName.clipUser(handle) else "")
	setPair(pathTo(panel, "UserPanel", "Tier", "Tier"), place)
	local avatar = pathTo(panel, "UserPanel", "Model")
	if avatar then
		-- An AI racer's own id is negative, but when its name came off a real account that account's
		-- bust is what belongs here. entry.avatarId carries it; 0 / nil = draw nothing.
		local avatarId = if uid > 0 then uid else (tonumber(entry.avatarId) or 0)
		avatar.Image = if avatarId > 0 then ("rbxthumb://type=AvatarBust&id=%d&w=420&h=420"):format(avatarId) else ""
	end

	for _, row in rowsOf(panel) do
		local value = statValue(statKey(row), entry)
		if value then
			setPair(valueOf(row), value)
		end
	end
end

-- REVEAL ---------------------------------------------------------------------
-- The screen used to appear whole, in one frame, in silence. It is the payoff for a whole race, so
-- it is dealt out instead: panels arrive worst-place first so the run builds to the winner, each
-- panel's stat rows fade in behind it, and the VOLTS reward counts up rather than being printed.
--
-- NOTHING here scales a card or a row. Every label on this screen is TextScaled under an authored
-- UITextSizeConstraint, so a UIScale anywhere above it resizes the TEXT -- and a scale left parked by
-- an interrupted spring leaves it permanently oversized. Motion is position + transparency only;
-- accents are strokes and sound.
local PANEL_LEAD = 0.08 -- before the first card, so its cue clears the screen's own open whoosh
local PANEL_GAP = 0.16 -- between panels
local WINNER_HOLD = 0.22 -- extra pause before the winner's card. The pause IS the drum roll
local CARD_FADE = 0.18 -- a card's own fade-in, under its slide
local VOLTS_LEAD = 0.24 -- after a card lands, before its reward starts counting
local BUTTONS_BEAT = 0.3 -- after the winner's reward lands, before anything asks for a click
local VOLTS_COUNT_TIME = 0.7
local VOLTS_TICK_GAP = 0.09 -- between count-up ticks; below UiSound's own throttle it just drops them
local EXIT_FADE = 0.18
local RISE_DEFAULT = 46
local revealToken = 0
local rise = RISE_DEFAULT -- px a card flies up from; authored as Panels.RiseOffset

-- When the card for `rank` lands, counting from the moment the results arrive. Worst place first, so
-- the run builds; the winner's card gets an extra hold in front of it rather than arriving on the same
-- metronome as the rest. One function so the reveal and `revealTime` below can never drift apart.
local function landAt(shown: number, rank: number): number
	local at = PANEL_LEAD + PANEL_GAP * (shown - rank)
	return if rank == 1 and shown > 1 then at + WINNER_HOLD else at
end

-- The card travels (it is absolutely placed in Panels) and fades in as ONE unit. Two things it does
-- NOT do, both learned the hard way:
--   * It does not scale -- see REVEAL.
--   * It does not run a second fade rooted on the stat rows. A fadeTree walks the whole subtree, so a
--     row-rooted fade and this one both drive the same labels, and each tracks its own alpha: the row
--     that started last snapped back to invisible after this fade had already brought it up.
local function revealPanel(panel: Frame, delay: number, token: number, pitch: number, hero: boolean)
	UIAnim.fadeTree(panel, 1, 0)
	task.delay(delay, function()
		if token ~= revealToken or not panel.Parent then
			return
		end
		-- TRAVEL FIRST, THEN FADE. Both stamp the same `_uiAnimGen` on the node and an in-flight fade
		-- stops the moment that stamp changes, so fading before the slide left the card parked at the
		-- alpha 1 set above -- the card art invisible, only the rows lit by their own fades. That was
		-- the win screen rendering as bare text floating over the world.
		UIAnim.slideIn(panel, Vector2.new(0, rise), { skipFade = true })
		UIAnim.fadeTree(panel, 0, CARD_FADE)
		UiSound.play(UiSound.TICK, if hero then 0.45 else 0.3, pitch)
		if hero then
			-- The card this whole screen is about. A rim flash on the panel behind the name, so the
			-- landing is marked without scaling anything (every label here is TextScaled).
			local plate = panel:FindFirstChild("UserPanel")
			UIAnim.flash(if plate and plate:IsA("GuiObject") then plate else panel)
		end
	end)
end

local function voltsRow(panel: Frame): Frame?
	for _, r in rowsOf(panel) do
		if statKey(r) == "VOLTS" then
			return r
		end
	end
	return nil
end

-- Count the reward up. It is the one number on this screen the player actually earned, and printing
-- it instantly wastes it. Written straight (not sprung): the label is text, not a numeric property.
-- It TICKS as it climbs and lands on a coin -- silent digits scrolling read as a loading spinner.
-- The landing accent is a stroke flash, never a scale punch: the row is TextScaled (see REVEAL).
local function countVolts(panel: Frame, total: number, delay: number, token: number)
	local row = if total > 0 then voltsRow(panel) else nil
	if not row then
		return
	end
	local holder = valueOf(row)
	task.delay(delay, function()
		if token ~= revealToken or not row.Parent then
			return
		end
		local t0 = os.clock()
		local nextTick = 0
		while os.clock() - t0 < VOLTS_COUNT_TIME do
			if token ~= revealToken then
				return
			end
			local elapsed = os.clock() - t0
			local a = elapsed / VOLTS_COUNT_TIME
			local shown = math.floor(total * a * a * (3 - 2 * a)) -- smoothstep, so it eases to the total
			setPair(holder, `+{Money.comma(shown)}`)
			if elapsed >= nextTick then
				nextTick = elapsed + VOLTS_TICK_GAP
				UiSound.play(UiSound.TICK, 0.16, 1.5 + a * 0.5)
			end
			task.wait()
		end
		setPair(holder, `+{Money.comma(total)}`)
		if row.Parent then
			local bg = row:FindFirstChild("Bg") -- the row's authored fill, so the stroke follows its corners
			UIAnim.flash(if bg and bg:IsA("GuiObject") then bg else row)
			UiSound.play(UiSound.REWARD, 0.5)
		end
	end)
end

-- Fill + reveal `ranked` (1st..nth) into the authored slots. Ordered by RANK, not by slot: last place
-- lands first and the winner last, so the reveal builds instead of arriving left-to-right.
local function showPanels(ranked: { any })
	local n = #ranked
	local token = revealToken
	for rank, panel in slots do
		local entry = ranked[rank]
		panel.Visible = entry ~= nil
		if entry then
			fillPanel(panel, entry)
			local coins = tonumber(entry.coins) or 0
			local vrow = if coins > 0 then voltsRow(panel) else nil
			if vrow then
				setPair(valueOf(vrow), "+0") -- fillPanel wrote the total; the count-up starts from zero
			end
			local at = landAt(n, rank)
			revealPanel(panel, at, token, 1 + (n - rank) * 0.09, rank == 1)
			countVolts(panel, coins, at + VOLTS_LEAD, token)
		end
	end
end

-- ── results plumbing ──────────────────────────────────────────────────────────
-- FFA = no team has more than one member (each racer their own team).
local function isFFA(results: { any }): boolean
	local sizes: { [any]: number } = {}
	local maxSize = 0
	for _, e in results do
		local key = if e.teamId ~= nil then e.teamId else e.userId
		sizes[key] = (sizes[key] or 0) + 1
		maxSize = math.max(maxSize, sizes[key])
	end
	return maxSize <= 1
end

local function findMine(results: { any }): any?
	for _, e in results do
		if e.userId == player.UserId then
			return e
		end
	end
	return nil
end

local function sortedByPosition(results: { any }): { any }
	local out: { any } = {}
	for _, e in results do
		table.insert(out, e)
	end
	table.sort(out, function(a, b)
		return (tonumber(a.position) or 99) < (tonumber(b.position) or 99)
	end)
	return out
end

-- WinPanel is the only post-race screen. RaceResultsController — the card's owner — is gone, and no
-- place ships a RaceResults ScreenGui any more, so this normally finds nothing. Kept as a belt: a
-- leftover copy in some published place would otherwise sit over the win screen with nobody to take
-- it down, since the controller that used to is no longer there to do it.
local function suppressOldPanel()
	local old = UI.get("RaceResults")
	if old and old:IsA("ScreenGui") then
		old.Enabled = false
	end
end

-- Fade the CARDS rather than the Panels frame above them: the reveal fades those same subtrees, and
-- two fades rooted at different ancestors would both be writing one label's transparency -- whichever
-- lost would leave it parked. Same root = the fade's own generation guard settles it.
local function hide()
	revealToken += 1 -- retire any in-flight reveal so it can't animate a screen that is gone
	local s = screen
	if not (s and s.Visible) then
		return
	end
	local token = revealToken
	for _, panel in slots do
		if panel.Visible then
			UIAnim.fadeTree(panel, 1, EXIT_FADE)
		end
	end
	task.delay(EXIT_FADE, function()
		if token == revealToken then
			s.Visible = false
		end
	end)
end

-- The stat cards, drawn along the bottom over the frozen showcase karts (the server sends Scoreboard
-- DURING the showcase, while the fixed camera holds on them — the middle of the screen stays clear).
local function onScoreboard(results: any)
	if type(results) ~= "table" or not screen then
		return
	end
	suppressOldPanel()

	-- Any reveal still running from a previous scoreboard is retired here; without this a re-sent
	-- Scoreboard would leave two count-ups fighting over the same VOLTS label.
	revealToken += 1
	local mine = findMine(results)
	if isFFA(results) then
		local ranked = sortedByPosition(results)
		local top: { any } = {}
		for i = 1, math.min(3, #ranked) do
			top[i] = ranked[i]
		end
		if #top == 0 then
			return
		end
		showPanels(top)
	else
		if not mine then
			return -- spectated a team match: nothing of "yours" to show
		end
		showPanels({ mine }) -- your row in the centre slot; the podium slots stay dark
	end
	screen.Visible = true
	UiSound.play(UiSound.OPEN, 0.45)
end

-- How long the reveal runs for `results`, measured from the Scoreboard packet: the winner's card
-- landing plus its reward finishing counting, plus a beat. RematchBarController waits this out before
-- flying its buttons in, so nothing asks for a click while the result is still being dealt. Derived
-- from the same constants and the same landAt() the reveal uses, so the two cannot drift.
function WinStatsController.revealTime(results: { any }?): number
	if type(results) ~= "table" then
		return PANEL_LEAD + BUTTONS_BEAT
	end
	local shown, hero
	if isFFA(results) then
		local ranked = sortedByPosition(results)
		shown, hero = math.min(3, #ranked), ranked[1]
	else
		hero = findMine(results)
		shown = if hero then 1 else 0
	end
	if shown == 0 then
		return 0 -- nothing of yours to show (a spectated team match): don't hold the buttons back
	end
	local counting = hero and (tonumber(hero.coins) or 0) > 0
	return landAt(shown, 1) + (if counting then VOLTS_LEAD + VOLTS_COUNT_TIME else 0) + BUTTONS_BEAT
end

-- Dismissal from outside the phase loop: the Rematch / Leave click fires before the phase packet, and
-- RematchBarController closes the whole screen off that click. Exported so the cards still FADE on
-- that path instead of being blinked out by a hard Visible = false.
function WinStatsController.dismiss()
	hide()
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local phase = payload.phase
	if phase == Enums.Phase.Intermission or phase == Enums.Phase.Voting or phase == Enums.Phase.Racing then
		hide()
	end
end

function WinStatsController:Init()
	local root = UI.wait("WinPanel", 10)
	local found = (root and root:FindFirstChild("Panels")) :: Frame?
	if not found then
		warn("[WinStats] WinPanel.Panels missing; win screen disabled")
		return
	end
	screen = found
	found.Visible = false -- layering is the section's ZIndex inside WinPanel, not a DisplayOrder
	local authoredRise = found:GetAttribute("RiseOffset")
	rise = if type(authoredRise) == "number" then authoredRise else RISE_DEFAULT

	-- Each authored panel declares the finish rank it holds, so the slots can be re-ordered or a
	-- fourth one added in Studio without touching this file.
	for _, panel in found:GetChildren() do
		local rank = tonumber(panel:GetAttribute("Rank"))
		if panel:IsA("Frame") and rank then
			slots[rank] = panel
		end
	end

	if not slots[1] then
		warn("[WinStats] authored Panels.Slot1 missing; win screen disabled")
		screen = nil
	end
end

function WinStatsController:Start()
	if not screen then
		return
	end
	suppressOldPanel()
	Network.OnClientEvent("Scoreboard"):Connect(onScoreboard)
	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
end

return WinStatsController
