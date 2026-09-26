--!nonstrict
--@title: WinStatsController
--[[@description:
	The authored win screen — StarterGui.WinPanel. One result: yours, or the winner's when you watched
	the race instead of racing it (a spectator gets the card alone, no wash and no word):
		WashState  -- full-screen tint behind everything; GREEN when you won, RED when you lost
		Result     -- the word, one label carrying a `Win` and a `Lose` UIGradient; we swap the text
		              and enable the matching ramp (a GuiObject honours only one gradient at a time)
		Holder     -- the single player card: headshot, name, level, and a row per stat
	A stat row is `<Row>{ Title (header), Results (value) }`; the header's own text names the stat
	(PLACE / VOLTS / LAPS / TIME), so rows can be re-ordered, added or dropped in Studio without
	touching this file. An authored `Stat` attribute on the row overrides that.

	Driven by Scoreboard (Match.luau in-lobby, RoundService on a match server). `Actions` (rematch /
	leave) is owned by RematchBarController. A missing authored node disables the part that needs it.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Log = require(Shared.Log)
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local DisplayName = require(Shared.DisplayName)
local RankConfig = require(ReplicatedStorage.Config.RankConfig)
local LobbyGuideConfig = require(ReplicatedStorage.Config.LobbyGuideConfig)
local AbilityShopConfig = require(ReplicatedStorage.Config.AbilityShopConfig)
local AbilityConfigs = require(Shared.Abilities)
local KartShopConfig = require(ReplicatedStorage.Config.KartShopConfig)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Money = require(SharedUI:WaitForChild("Money"))
local IconBadge = require(SharedUI:WaitForChild("IconBadge"))
local CountUp = require(SharedUI:WaitForChild("CountUp"))
-- Same-folder sibling, so a direct index rather than WaitForChild: this module SHIPS beside this
-- one, and a yield here would hang Init forever if it ever went missing instead of saying so.
local WinLevelReveal = require(script.Parent.WinLevelReveal)
local Haptics = require(SharedUI:WaitForChild("Haptics"))
local PlayerData = require(Controllers:WaitForChild("DataController"):WaitForChild("PlayerData"))
local GarageData = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("GarageData"))

local WinStatsController = {}

local player = Players.LocalPlayer

-- THE FIRST RACE ENDS ON A BAR GOING NOWHERE. It lands half way to level 2 by design (Match.payout),
-- so the one result screen every new player is guaranteed to see has no card on it -- while the very
-- next thing that happens to them is an arrow pointing at a shelf selling this ability. So the card
-- names it here, where they are still looking at the screen.
--
-- READ OFF THE RESULT, not off the InTutorial attribute. That attribute is cleared when the coach
-- stops, which is match TEARDOWN -- the same few seconds this screen is being built in -- so keying the
-- card on it made the one card in the game that must appear depend on a race with a cleanup thread.
-- `entry.tutorial` is the mode the race ran in, stamped in Match.payout; the level-1-with-no-XP test
-- stays as the second answer, for a first race that reaches this screen without the stamp.
--
-- The unlock is the thing becoming BUYABLE, and the lobby beat outside is what buys it. Same ids as
-- those beats, read off the same config, so the two cannot name different things -- and it is skipped
-- outright for anyone who already owns it.
--
-- The SPRAY is the server's call (`entry.unlock`, LobbyGuideService.unlockAfterRace): which race opens
-- the garage beat is guide state this screen cannot see.
local function shopTeaser(entry: any): any?
	if type(entry) ~= "table" then
		return nil
	end
	local unlock = entry.unlock
	if type(unlock) == "table" and unlock.kind == "Paints" and type(unlock.id) == "string" then
		local skin = KartShopConfig.skinById(unlock.id)
		return {
			title = "NEW SPRAY UNLOCKED",
			tiles = { {
				image = IconConfig.KART,
				amount = 1,
				label = if skin then skin.Name else unlock.id,
				rarity = KartShopConfig.rarityOf(unlock.id),
			} },
		}
	end
	local first = entry.tutorial == true
		or ((tonumber(entry.levelBefore) or 0) == 1 and (tonumber(entry.xpBefore) or -1) == 0)
	Log.printf("[LevelUp] teaser? tutorial=%s levelBefore=%s xpBefore=%s -> first=%s",
		tostring(entry.tutorial), tostring(entry.levelBefore), tostring(entry.xpBefore), tostring(first))
	if not first then
		return nil
	end
	local id = LobbyGuideConfig.ShopItem
	local ability = AbilityConfigs.get(id)
	if not ability then
		Log.printf("[LevelUp] teaser dropped: %q names no ability", tostring(id))
		return nil
	end
	-- Owning it is the one thing that silences the card -- and every account that can run /testwin owns
	-- it, which is why the preview looked broken. `preview` is set by that command alone (AdminTestWin).
	if entry.previewTeaser ~= true and GarageData.owns("Abilities", id) then
		Log.printf("[LevelUp] teaser dropped: %s is already owned", id)
		return nil
	end
	Log.printf("[LevelUp] teaser ON: %s", id)
	return {
		title = "NEW ABILITY UNLOCKED",
		tiles = { {
			image = ability.Image or "",
			amount = 1,
			label = ability.Name or id,
			rarity = AbilityShopConfig.rarityOf(id),
		} },
	}
end

-- The result, in colour. Overridable per screen with WinColor / LoseColor attributes on WashState.
local WIN_COLOR = Color3.fromRGB(46, 224, 118)
local LOSE_COLOR = Color3.fromRGB(249, 0, 39)
-- The wording lives on the Result label as WinText / LoseText attributes, so it can be rewritten in
-- Studio next to the art. These are the fallbacks, not the source of truth.
local WIN_TEXT = "YOU WON!"
local LOSE_TEXT = "YOU LOST :("

type StatRow = { row: Frame, key: string, value: TextLabel, title: TextLabel? }

local root: Instance? -- StarterGui.WinPanel
local panels: Frame? -- the card's section, the thing we show and hide
local card: Frame?
local wash: ImageLabel?
local result: TextLabel?
local winRamp: UIGradient?
local loseRamp: UIGradient?
local statRows: { StatRow } = {}
-- Is the end screen OURS right now? UI's exclusive restore asks this before handing a node it blanked
-- back on: PLAY AGAIN drops `results` and then queues, so the search banner's `matchmaking` context
-- snapshots these sections mid-exit-fade — and without a claim, closing that banner put the win screen
-- back over the lobby.
local screenUp = false

-- Walk a name path, nil if any link is missing (authored trees vary; never assume).
local function pathTo(node: Instance?, ...): any
	local at: any = node
	for _, name in { ... } do
		if not at then
			return nil
		end
		at = at:FindFirstChild(name)
	end
	return at
end

local function setText(label: TextLabel?, text: string)
	if label then
		label.Text = text
	end
end

-- Authored widgets draw every string twice — a label and a shadow twin behind it — and the pair is
-- named differently in each widget (Title/Shadow, Level/Shadow). Both halves must carry the same
-- characters or the shadow shows through as whatever the designer typed.
local function setPair(holder: Instance?, text: string)
	if not holder then
		return
	end
	for _, c in holder:GetChildren() do
		if c:IsA("TextLabel") then
			c.Text = text
		end
	end
end

local function formatTime(sec: number): string
	local m = math.floor(sec / 60)
	return string.format("%d:%04.1f", m, sec - m * 60)
end

-- Every Volt the round paid, not just the placement payout: bolts and laps banked mid-race, plus the
-- level-up and kart-level bonuses the finish granted.
local function voltsEarned(entry: any): number
	return (tonumber(entry.coins) or 0)
		+ (tonumber(entry.raceVolts) or 0)
		+ (tonumber(entry.levelVolts) or 0)
		+ (tonumber(entry.kartVolts) or 0)
end

-- The ladder move a ranked settle rode in on (RankService.Result), or nil after any other race.
local function rankMove(entry: any): number?
	return if type(entry.rank) == "table" then tonumber(entry.rank.delta) else nil
end

local function statValue(key: string, entry: any): string?
	if key == "PLACE" then
		-- Ranked answers this row with TROPHIES instead. Where you came is the casual story; after a
		-- ladder race the only number anyone reads is what it cost or paid.
		local move = rankMove(entry)
		if move then
			return `{if move < 0 then "-" else "+"}{Money.comma(math.abs(move))}`
		end
		return `#{tonumber(entry.position) or 0}`
	elseif key == "TIME" then
		return if type(entry.raceTime) == "number" then formatTime(entry.raceTime) else "DNF"
	elseif key == "LAPS" then
		return Money.comma(tonumber(entry.lap) or 0)
	elseif key == "VOLTS" then
		return `+{Money.comma(voltsEarned(entry))}`
	end
	return nil -- a row we have no number for keeps whatever Studio put in it
end

-- ── authored lookup ─────────────────────────────────────────────────────────
-- Both halves of a stat row are authored as `Title`, so which one is the READOUT is worked out from
-- the header's text — the one word on the row we never write. Resolved ONCE, at Init, before any
-- value has been stamped over a label: re-deriving it after a fill could pick the value as the header.
local STAT_KEYS: { [string]: true } = { PLACE = true, TIME = true, LAPS = true, VOLTS = true }

local function resolveRows(container: Instance?): { StatRow }
	local out: { StatRow } = {}
	if not container then
		return out
	end
	for _, row in container:GetChildren() do
		if not row:IsA("Frame") then
			continue
		end
		local labels: { TextLabel } = {}
		for _, c in row:GetChildren() do
			if c:IsA("TextLabel") then
				table.insert(labels, c)
			end
		end
		local attr = row:GetAttribute("Stat")
		local key = if type(attr) == "string" then string.upper(attr) else nil
		if key == nil and STAT_KEYS[string.upper(row.Name)] then
			key = string.upper(row.Name)
		end
		-- The readout, by name where the design gives it one. Otherwise the halves are told apart by
		-- text: the header is the one that NAMES a stat, which is also the half we never write.
		local named = row:FindFirstChild("Results") or row:FindFirstChild("Value")
		local value: TextLabel? = if named and named:IsA("TextLabel") then named else nil
		-- The header comes back too: it is the one label on the card whose WORD can change, since a
		-- ranked race renames PLACE to TROPHIES. Captured at resolve time, before anything is stamped.
		local title: TextLabel? = nil
		for _, label in labels do
			local text = string.upper((string.gsub(label.Text, "%s", "")))
			if STAT_KEYS[text] and (key == nil or key == text) then
				key, title = text, label
			elseif not value then
				value = label
			end
		end
		if key and value then
			table.insert(out, { row = row, key = key, value = value, title = title })
		end
	end
	return out
end

-- The result word: one label wearing both ramps. A GuiObject honours only ONE UIGradient, so the
-- unused one has to be disabled rather than merely covered — leaving both on renders whichever the
-- engine picks, which is how a defeat ends up gold.
local function resolveResult(container: Instance?)
	local label = container and container:FindFirstChild("Result")
	if not (label and label:IsA("TextLabel")) then
		return
	end
	result = label
	for _, ramp in label:GetChildren() do
		if not ramp:IsA("UIGradient") then
			continue
		end
		if ramp.Name == "Win" then
			winRamp = ramp
		elseif ramp.Name == "Lose" then
			loseRamp = ramp
		end
	end
end

local function paintResult(won: boolean)
	local label = result
	if not label then
		return
	end
	local attr = label:GetAttribute(if won then "WinText" else "LoseText")
	label.Text = if type(attr) == "string" and attr ~= "" then attr else (if won then WIN_TEXT else LOSE_TEXT)
	if winRamp then
		winRamp.Enabled = won
	end
	if loseRamp then
		loseRamp.Enabled = not won
	end
end

local function attrColor(node: Instance?, name: string): Color3?
	local v = node and node:GetAttribute(name)
	return if typeof(v) == "Color3" then v else nil
end

-- ── fill ────────────────────────────────────────────────────────────────────
-- The card is normally yours; a spectator has no result of their own and gets the winner's instead.
-- Level ships only for the local player — nothing replicates anyone else's — so an unknown one hides the
-- badge rather than leaving the last card's number sitting under a different name.
local function fillCard(entry: any)
	local c = card
	if not c then
		return
	end
	local userId = tonumber(entry.userId) or 0
	local mine = userId == player.UserId
	local who = if mine then player else Players:GetPlayerByUserId(userId)
	local name = if who then who.Name else tostring(entry.name or "")
	DisplayName.fit(c:FindFirstChild("DisplayName"))
	DisplayName.fit(c:FindFirstChild("Username"))
	setText(c:FindFirstChild("DisplayName"), if who then who.DisplayName else name)
	setText(c:FindFirstChild("Username"), DisplayName.user(name))
	local levelBadge = c:FindFirstChild("Level")
	if levelBadge and levelBadge:IsA("GuiObject") then
		levelBadge.Visible = mine
	end
	if mine then
		setPair(pathTo(c, "Level", "Level"), tostring(PlayerData.level()))
	end

	local head = c:FindFirstChild("PlayerImage", true) :: ImageLabel?
	if head then
		head.Image = ("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150"):format(userId)
	end

	local ranked = rankMove(entry) ~= nil
	for _, stat in statRows do
		-- Rewritten on every fill, both ways: this screen outlives the race that raised it, so a header
		-- left saying TROPHIES would head the finishing place of the next casual one.
		if stat.key == "PLACE" and stat.title then
			stat.title.Text = if ranked then "TROPHIES" else "PLACE"
		end
		local value = statValue(stat.key, entry)
		if value then
			-- The ladder number says nothing about WHAT moved, so it wears the trophy the ranked panel
			-- and the profile badge already use. Casual passes no image, which clears the mark.
			if stat.key == "PLACE" then
				IconBadge.suffix(stat.value, if ranked then RankConfig.Art.Trophy else nil, nil, value)
			else
				stat.value.Text = value
			end
		end
	end
end

local function voltsRow(): StatRow?
	for _, stat in statRows do
		if stat.key == "VOLTS" then
			return stat
		end
	end
	return nil
end

-- ── reveal ──────────────────────────────────────────────────────────────────
-- The payoff for a whole race, so it is dealt out rather than switched on: the wash floods in under
-- the colour of the result, the word lands on it, then the card flies up and its rows light in turn
-- while the reward counts.
--
-- NOTHING here scales a stat row. Every label on the card is TextScaled under an authored
-- UITextSizeConstraint, so a UIScale anywhere above it resizes the TEXT — and a spring left parked by
-- an interrupted reveal leaves it permanently oversized. Row motion is transparency and stroke only.
local WASH_FADE = 0.24
local TITLE_AT = 0.08
-- The word SLAMS, the way "3 / 2 / 1 / GO" does (CountdownController): it arrives oversized and springs
-- down onto the screen instead of sliding in. Same shape of motion, so the two big moments of a race
-- read as the same voice — one at the line, one at the end of it.
local RESULT_SLAM = 1.9 -- scale it arrives at, springing to rest (the countdown's 2 -> 1 Back/Out)
local RESULT_FADE = 0.26
local RESULT_HOLD = 0.34 -- the word alone on the wash before the card comes up; the countdown's GO_HOLD
local CARD_AT = TITLE_AT + RESULT_HOLD
local CARD_FADE = 0.2
local ROW_LEAD = 0.12 -- after the card lands, before its rows start lighting
local ROW_GAP = 0.07
local VOLTS_LEAD = 0.24
local VOLTS_COUNT_TIME = CountUp.REWARD_TIME -- named here because the beats below are measured off it
local BUTTONS_BEAT = 0.3 -- after the reward lands, before anything asks for a click
local EXIT_FADE = 0.18
local RISE_DEFAULT = 46
local revealToken = 0
local rise = RISE_DEFAULT -- px the card flies up from; authored as Holder.RiseOffset
-- The XP bar moves once the result card has landed under it (WinLevelReveal owns the rest).
local LEVEL_AT = CARD_AT + CARD_FADE + 0.18

-- Count the reward up. It is the one number on this screen the player actually earned, and printing
-- it instantly wastes it. The climb itself lives in CountUp, shared with the wallet pill so a payout
-- sounds the same wherever the player is standing when it lands; only the reward's own dressing --
-- the "+" and the stroke pop on the row -- is this screen's.
local function countVolts(stat: StatRow, total: number, delay: number, token: number)
	task.delay(delay, function()
		if token ~= revealToken or not stat.row.Parent then
			return
		end
		CountUp.run(stat.value, 0, total, {
			duration = VOLTS_COUNT_TIME,
			format = function(n)
				return `+{Money.comma(n)}`
			end,
			alive = function()
				return token == revealToken
			end,
			onDone = function()
				UIAnim.flash(stat.row)
			end,
		})
	end)
end

-- The word is the result, and it lands like the starting horn: oversized, springing down onto the
-- wash, with the pad shoving on a win the way GO shoves. On a win a light keeps crossing it afterwards
-- — that gleam MUST be stopped on the way out, since it parents a sweeping copy under the label and
-- the label outlives the screen, so an unstopped one stacks a new copy every race.
--
-- This is the ONE place on this screen allowed a UIScale, and only because every exit path parks it
-- back on base (see hide): the label is TextScaled, so a scale left above 1 is permanent. `punch`
-- composes with HudScale's own fit rather than overwriting it — never write UIScale.Scale here.
local stopGleam: (() -> ())? = nil

local function revealResult(won: boolean)
	local label = result
	if not label then
		return
	end
	paintResult(won)
	UIAnim.fadeTree(label, 1, 0)
	label.Visible = true
	UIAnim.punch(label, RESULT_SLAM)
	UIAnim.fadeTree(label, 0, RESULT_FADE)
	Haptics.impulse(if won then 0.7 else 0.35) -- a win gets GO's shove; a loss only a thud
	if won then
		stopGleam = (UIAnim.gleam(label, { delay = 0.3, gap = 1.8 }))
	else
		UiSound.play(UiSound.DENIED, 0.35, 0.7)
	end
end

local function revealCard(entry: any, token: number, spectated: boolean)
	local c = card
	if not c then
		return
	end
	UIAnim.fadeTree(c, 1, 0)
	c.Visible = true
	task.delay(CARD_AT, function()
		if token ~= revealToken or not c.Parent then
			return
		end
		-- TRAVEL FIRST, THEN FADE. Both stamp the same `_uiAnimGen` on the node and an in-flight fade
		-- stops the moment that stamp changes, so fading before the slide leaves the card parked at the
		-- alpha set above — the card art invisible, only its text lit by whatever ran after.
		UIAnim.slideIn(c, Vector2.new(0, rise), { skipFade = true })
		UIAnim.fadeTree(c, 0, CARD_FADE)
		UiSound.play(UiSound.TICK, 0.4, 1.1)

		local circle = c:FindFirstChild("PlayerPicture") or c:FindFirstChild("MainCircle")
		if circle and circle:IsA("GuiObject") then
			UIAnim.punch(circle, 1.12) -- the avatar is image + aspect constraint, so a scale is safe here
		end
		-- The rows light in turn rather than fading again: a second fade rooted on a row would drive the
		-- same labels as the card's, and whichever lost would leave one parked invisible.
		for i, stat in statRows do
			task.delay(ROW_LEAD + ROW_GAP * (i - 1), function()
				if token == revealToken and stat.row.Parent then
					UIAnim.flash(stat.row)
					UiSound.play(UiSound.TICK, 0.22, 1.1 + i * 0.12)
				end
			end)
		end
	end)

	-- Only your own reward counts up; someone else's payout is a number to read, not a beat to land.
	local coins = if spectated then 0 else voltsEarned(entry)
	local volts = if coins > 0 then voltsRow() else nil
	if volts then
		volts.value.Text = "+0" -- fillCard wrote the total; the count-up starts from zero
		countVolts(volts, coins, CARD_AT + CARD_FADE + VOLTS_LEAD, token)
	end
end

local function revealWash(won: boolean)
	local w = wash
	if not w then
		return
	end
	w.ImageColor3 = (if won then attrColor(w, "WinColor") else attrColor(w, "LoseColor"))
		or (if won then WIN_COLOR else LOSE_COLOR)
	w.Visible = true
	UIAnim.fadeTree(w, 1, 0)
	UIAnim.fadeTree(w, 0, WASH_FADE)
end

-- ── results plumbing ────────────────────────────────────────────────────────
local function findMine(results: { any }): any?
	for _, e in results do
		if e.userId == player.UserId then
			return e
		end
	end
	return nil
end

-- Whose result the screen shows, and whether it is a watcher's view: yours when you raced, the winner's
-- when you only watched. A spectator is the ONLY case with no entry of their own, so no attribute check
-- is needed to tell the two apart.
local function viewEntry(results: { any }): (any?, boolean)
	local mine = findMine(results)
	if mine then
		return mine, false
	end
	for _, e in results do
		if e.won == true or tonumber(e.position) == 1 then
			return e, true
		end
	end
	return results[1], true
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

-- Every node the reveal lit, in one list — any of them may be missing from the authored screen.
local function litNodes(): { GuiObject }
	local out: { GuiObject } = {}
	for _, node in { result, card, wash } do
		if node then
			table.insert(out, node)
		end
	end
	for _, node in WinLevelReveal.nodes() do
		table.insert(out, node)
	end
	return out
end

local function hide()
	WinLevelReveal.hide()
	screenUp = false -- said BEFORE the fade: the exit is what a context raised mid-fade must not undo
	revealToken += 1 -- retire any in-flight reveal so it can't animate a screen that is gone
	local token = revealToken
	if stopGleam then
		stopGleam()
		stopGleam = nil
	end
	local leaving: { GuiObject } = {}
	for _, node in litNodes() do
		if node.Visible then
			table.insert(leaving, node)
			UIAnim.fadeTree(node, 1, EXIT_FADE)
		end
	end
	task.delay(EXIT_FADE, function()
		if token ~= revealToken then
			return
		end
		for _, node in leaving do
			node.Visible = false
			UIAnim.clearFade(node)
		end
		-- Park the word's UIScale back on base: slideIn's spring may have been cut mid-flight, and the
		-- label is TextScaled, so a scale left above 1 comes back oversized next race.
		if result then
			UIAnim.punch(result, 1)
		end
		if panels then
			panels.Visible = false
		end
	end)
end

local function onScoreboard(results: any)
	if type(results) ~= "table" or not panels then
		warn(string.format("[WinStats] Scoreboard ignored: rows=%s WinPanel bound=%s",
			typeof(results), tostring(panels ~= nil)))
		return
	end
	suppressOldPanel()

	-- Any reveal still running from a previous scoreboard is retired here; without this a re-sent
	-- Scoreboard would leave two count-ups fighting over the same VOLTS label.
	revealToken += 1
	local token = revealToken
	local entry, spectated = viewEntry(results)
	if not entry then
		warn(`[WinStats] Scoreboard has no row for this player ({#results} rows); the screen stays down`)
		return
	end
	Log.printf("[WinStats] opening: spectated=%s won=%s xp=%s", tostring(spectated),
		tostring(entry.won), tostring(entry.xp))
	local won = entry.won == true

	if stopGleam then
		stopGleam()
		stopGleam = nil
	end
	fillCard(entry)
	screenUp = true
	panels.Visible = true
	-- No wash and no word for a watcher: the green/red flood and "YOU WON!" are a verdict on YOUR race,
	-- and they didn't have one. The card carries the standing, and the Banner already names who took it.
	if spectated then
		if wash then
			wash.Visible = false
		end
		if result then
			result.Visible = false
		end
	else
		revealWash(won)
		if result then
			result.Visible = false
			task.delay(TITLE_AT, function()
				if token == revealToken then
					revealResult(won)
				end
			end)
		end
	end
	revealCard(entry, token, spectated)
	-- A watcher has no race of their own, so there is no XP to move: the bar would sit there showing
	-- the level of a player who did not just play.
	if not spectated then
		WinLevelReveal.play(entry, LEVEL_AT, function()
			return token == revealToken
		end, shopTeaser(entry))
	else
		print("[WinStats] spectated result — the XP bar and level beats are skipped")
	end

	UiSound.play(UiSound.OPEN, 0.45)
	-- NO FANFARE HERE. It used to fire whenever WinPanel had no child named `Banner`, on the reasoning
	-- that without an authored banner the win would otherwise go unannounced -- but the victory banner
	-- is not a WinPanel frame at all. It is RaceBannerController's own ScreenGui, driven by the
	-- per-racer ShowBanner remote, and it plays up to three cues of its own; WinnerShowcaseController
	-- then plays the "Finish" sting for every viewer. So the test could never be true in this place, the
	-- fanfare fired on every single win, and the moment carried four overlapping sounds.
	--
	-- The win is announced twice before this panel opens. This screen's job is the stats, and OPEN above
	-- is the whole cue it needs.
end

-- How long the reveal runs for `results`, measured from the Scoreboard packet: the card landing plus
-- its reward finishing counting, plus a beat. RematchBarController waits this out before flying its
-- buttons in, so nothing asks for a click while the result is still being dealt. Derived from the
-- same constants the reveal uses, so the two cannot drift.
function WinStatsController.revealTime(results: { any }?): number
	if type(results) ~= "table" then
		return 0
	end
	local entry, spectated = viewEntry(results)
	if not entry then
		return 0 -- nothing to show: don't hold the buttons back
	end
	local counting = not spectated and voltsEarned(entry) > 0 and voltsRow() ~= nil
	local reveal = CARD_AT + CARD_FADE + (if counting then VOLTS_LEAD + VOLTS_COUNT_TIME else 0)
	-- The XP roll, and the card it ends on, are the longest things this screen plays. Nothing may ask
	-- for a click under either.
	if not spectated then
		reveal = math.max(reveal, WinLevelReveal.time(entry, LEVEL_AT, shopTeaser(entry)))
	end
	return reveal + BUTTONS_BEAT
end

-- Dismissal from outside the phase loop: the Rematch / Leave click fires before the phase packet, and
-- RematchBarController closes the whole screen off that click. Exported so the screen still FADES on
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
	root = UI.wait("WinPanel", 10)
	local found = (root and (root:FindFirstChild("Holder") or root:FindFirstChild("Panels"))) :: Frame?
	if not found then
		warn("[WinStats] WinPanel.Holder missing; win screen disabled")
		return
	end
	panels = found
	found.Visible = false -- layering is the section's ZIndex inside WinPanel, not a DisplayOrder

	local authoredRise = found:GetAttribute("RiseOffset")
	rise = if type(authoredRise) == "number" then authoredRise else RISE_DEFAULT

	-- The card is whichever child the design tagged, else the one shipped under that name. Anything
	-- else in the holder is an older slot left in the file and is taken down rather than drawn.
	for _, child in found:GetChildren() do
		if child:IsA("Frame") and child:GetAttribute("Card") == true then
			card = child
		end
	end
	card = card or (found:FindFirstChild("Panel") or found:FindFirstChild("Card")) :: Frame?
	if not card then
		warn("[WinStats] no card under WinPanel.Holder; win screen disabled")
		panels = nil
		return
	end
	-- Before the blanking sweep below, which takes down every holder child that is not the card: the
	-- level bar is one of those, and it has to be known here to survive it.
	WinLevelReveal.bind(found, root)
	for _, child in found:GetChildren() do
		if child:IsA("GuiObject") and child ~= card then
			child.Visible = false
		end
	end

	-- The stat list is the card child that LAYS OUT rows, not one found by name: the design has shipped
	-- it as both `Stats` and a bare `Frame`, and that name is the first thing a re-import changes.
	for _, child in card:GetChildren() do
		if child:IsA("GuiObject") and child:FindFirstChildOfClass("UIListLayout") then
			statRows = resolveRows(child)
			if #statRows > 0 then
				break
			end
		end
	end
	if #statRows == 0 then
		warn("[WinStats] card has no readable stat rows")
	end

	wash = root:FindFirstChild("WashState") :: ImageLabel?
	if wash then
		wash.Visible = false
	end
	resolveResult(root)
	if result then
		result.Visible = false
	else
		warn("[WinStats] WinPanel.Result missing; the win/lose word is disabled")
	end

	-- Each of these is a WinPanel top-level frame, which is a unit an exclusive context blanks and hands
	-- back. Claimed so the restore asks whether the screen is still ours instead of switching it on.
	local function wanted()
		return screenUp
	end
	UI.own(panels, wanted)
	UI.own(wash, wanted)
	UI.own(result, wanted)
	for _, node in WinLevelReveal.nodes() do
		UI.own(node, wanted)
	end
end

function WinStatsController:Start()
	if not panels then
		return
	end
	suppressOldPanel()
	Network.onClient("Scoreboard", onScoreboard)
	Network.onClient("RoundPhase", onRoundPhase)
end

return WinStatsController
