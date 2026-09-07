--!nonstrict
--@title: TasksPanelController
--[[@description:
	Drives the authored StarterGui.LobbyUI.Quests panel — the quest board behind the hotbar's Quests
	button. Two authored sections under one scroller: the "Daily Quests" block (`Main.Tasks`, three
	fixed cards mirroring the always-on task strip) and the "Achievements" list of lifetime ladders
	(`Main.Quest` rows, cloned from the authored template).

	An achievement contributes ONE row — the step the player is on — so 64 steps take 9 rows and
	finishing "Win 3 races" turns that row into "Win 6 races" instead of adding another. A finished
	ladder drops out entirely; the endless ones never finish.

	Everything is read off the replicated profile; nothing here asks the server. Both tiers auto-claim
	server-side, so there is no claim button — a completion arrives as a data change.
	Registered with MenuManager as "Quests" in the "panel" group.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local QuestConfig = require(ReplicatedStorage.Config.QuestConfig)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local ItemConfig = require(ReplicatedStorage.Config.ItemConfig)
local Format = require(ReplicatedStorage.Scripts.Format)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local Loop = require(SharedUI:WaitForChild("Loop"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local UI = require(SharedUI:WaitForChild("UI"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))
local DataController = require(Controllers:WaitForChild("DataController"))
local SprayPreview = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("SprayPreview"))

local TasksPanelController = {}

local MENU_ID = "Quests"

-- The authored list is a fixed spine — padding, the two section headers and the daily block are all
-- siblings of the ladder rows, so only frames named LADDER_ROW may be cloned or destroyed.
local LADDER_ROW = "Quest"
local DAILY_BLOCK = "Tasks"
local HEADER = "BundlesText"
-- Ladder rows sort after the "Achievements" header (LayoutOrder -1) and before PaddingBottom; every row
-- needs a DISTINCT order, since the clones all share one name and ties fall back to it.
local LADDER_ORDER = 0
local ROW_STAGGER = 0.045
local DONE_GLOW = Color3.fromRGB(120, 226, 150)

local main: Frame?
local list: ScrollingFrame?
local rowTemplate: Frame?
local rows: { Frame } = {}
local dailyCards: { Frame } = {}
local dailyBlock: GuiObject?
local dailyHeader: GuiObject?
local ladderHeader: GuiObject?
local timerLabel: TextLabel?
local open = false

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

-- ROWS ───────────────────────────────────────────────────────────────────────

type Row = {
	key: string,
	title: string,
	image: string?,
	have: number,
	target: number,
	volts: number,
	spray: string?,
	crate: string?,
	crateQty: number?,
	-- A rental step promises a TIER and a clock; which ability it pays is rolled at claim time, so the
	-- row can only ever name those two.
	rental: { rarity: string?, minutes: number }?,
	claimed: boolean,
}

-- Mirrors QuestService.NATIVE_LIFETIME. Four of the seven stats were lifetime counters long before
-- quests existed, so a ladder reads the field that already owns its stat rather than a second tally.
local NATIVE_LIFETIME: { [string]: string } = {
	races = "Races",
	wins = "Wins",
	laps = "Laps",
	playtime = "Playtime", -- seconds on the profile, minutes on the ladder
}

local function lifetimeOf(stat: string): number
	local native = NATIVE_LIFETIME[stat]
	if native then
		local value = tonumber(DataController:Get(native)) or 0
		return if stat == "playtime" then math.floor(value / 60) else value
	end
	local totals = DataController:Get("Lifetime")
	return if type(totals) == "table" then tonumber(totals[stat]) or 0 else 0
end

local function dailyRows(): { Row }
	local out: { Row } = {}
	local quests = DataController:Get("Quests")
	if type(quests) ~= "table" or type(quests.Set) ~= "table" then
		return out
	end
	local progress = if type(quests.Progress) == "table" then quests.Progress else {}
	local claimed = if type(quests.Claimed) == "table" then quests.Claimed else {}
	for _, id in quests.Set do
		local quest = QuestConfig.get(id)
		if not quest then
			continue
		end
		local done = claimed[id] == true
		table.insert(out, {
			key = id,
			title = QuestConfig.objective(quest),
			image = QuestConfig.iconFor(quest),
			have = if done then quest.target else math.min(quest.target, tonumber(progress[id]) or 0),
			target = quest.target,
			volts = quest.volts,
			claimed = done,
		})
	end
	return out
end

local function ladderRows(): { Row }
	local out: { Row } = {}
	local claimedRaw = DataController:Get("Achievements")
	local claimed = if type(claimedRaw) == "table" then claimedRaw else {}
	for _, ladder in QuestConfig.Achievements do
		local tier = QuestConfig.nextTier(ladder, claimed)
		if not tier then
			continue -- ladder finished: the row retires rather than sitting there full
		end
		table.insert(out, {
			key = QuestConfig.tierId(ladder, tier),
			title = QuestConfig.objective(ladder),
			image = QuestConfig.iconFor(ladder),
			have = math.min(tier.target, lifetimeOf(ladder.stat)),
			target = tier.target,
			volts = tier.volts,
			spray = tier.spray,
			crate = tier.crate,
			crateQty = tier.crateQty,
			rental = tier.rental,
			-- A claimed step is never the next one, so a ladder row is always live.
			claimed = false,
		})
	end
	return out
end

-- PAINT ──────────────────────────────────────────────────────────────────────

-- Left-anchored bar, so ONLY the width moves. UIAnim.fillBar is for the centre-anchored kind — it also
-- writes Position.X = alpha/2, which on this art slides the fill sideways as it grows.
local function setFill(bar: Instance?, pct: number, animate: boolean?)
	if not bar then
		return
	end
	for _, name in { "Filler", "FillerGlowHolder" } do
		local part = bar:FindFirstChild(name)
		if part and part:IsA("GuiObject") then
			local size = UDim2.new(pct, 0, part.Size.Y.Scale, part.Size.Y.Offset)
			if animate then
				UIAnim.springTo(part, { Size = size })
			else
				part.Size = size
			end
		end
	end
end

local function rowAt(index: number): Frame?
	local existing = rows[index]
	if existing then
		return existing
	end
	if not (list and rowTemplate) then
		return nil
	end
	local clone = rowTemplate:Clone()
	clone.Visible = false
	clone.Parent = list
	rows[index] = clone
	return clone
end

-- Auto-claim means "claimed" lands as a data change, not a button press, so remembering what was
-- already claimed is the only way to tell a real completion from a repaint.
local claimedSeen: { [string]: boolean } = {}

local function setText(node: Instance?, text: string)
	if node and node:IsA("TextLabel") then
		node.Text = text
	end
end

-- What the reward chip shows. The authored label under it is a drop CHANCE; these rewards are certain,
-- so it carries what you GET instead. A `spray` is drawn as the can rather than an image.
type Prize = { text: string, image: string?, spray: string? }

-- ONE chip per row, which is why a step pays one thing (QuestConfig, "one reward per step"). The order
-- below is the tie-break if that ever stops holding: the spray or the wheel is what a step is remembered
-- as. There is no room for a second chip — the art puts the progress counter immediately left of it.
local WHEEL_TEXT: { [string]: string } = {
	crate_basic = "Wheel",
	crate_gold = "Gold Wheel",
}

local function prizeOf(row: Row): Prize?
	if row.spray then
		return { text = row.spray, spray = row.spray }
	end
	local crate = if row.crate then ItemConfig.get(row.crate) else nil
	if crate then
		local qty = math.max(1, row.crateQty or 1)
		local name = WHEEL_TEXT[row.crate :: string] or crate.name
		return { text = if qty > 1 then `×{qty} {name}` else name, image = crate.image }
	end
	if row.rental then
		local rental = row.rental
		return { text = `{rental.rarity or "Random"} {rental.minutes} MIN`, image = IconConfig.ABILITY }
	end
	if row.volts > 0 then
		return { text = `+{Format.comma(row.volts)}`, image = IconConfig.VOLTS }
	end
	return nil
end

-- A spray shows as the CAN, the same SprayPreview viewport the garage tiles and the wheel shop mount:
-- a paint's Pattern is a tiling wrap meant to be seen stretched over a kart, and at chip size it reads
-- as anonymous noise. Which can is mounted is remembered on the chip, because a row is reused across
-- repaints and rebuilding the viewport every data change would rebuild it several times a race.
local SPRAY_ATTR = "SprayShown"

local function dressChip(chip: Instance?, prize: Prize?)
	if not (chip and chip:IsA("GuiObject")) then
		return
	end
	chip.Visible = prize ~= nil
	if not prize then
		return
	end
	setText(chip:FindFirstChild("Chance"), prize.text)

	local holder = chip:FindFirstChild("Main")
	if not (holder and holder:IsA("GuiObject")) then
		return
	end
	local icon = holder:FindFirstChild("AbilityIcon")
	local shown = chip:GetAttribute(SPRAY_ATTR)
	if prize.spray then
		if shown ~= prize.spray then
			chip:SetAttribute(SPRAY_ATTR, prize.spray)
			SprayPreview.mount(holder, prize.spray)
		end
		-- The can IS the icon; the flat art underneath would show through it.
		if icon and icon:IsA("GuiObject") then
			icon.Visible = false
		end
		return
	end
	chip:SetAttribute(SPRAY_ATTR, nil)
	-- Unconditional, not gated on the attribute: the second chip is cloned off the first, which may
	-- have had a can mounted at the time, and that copy comes over with no attribute to remember it by.
	local can = holder:FindFirstChildOfClass("ViewportFrame")
	if can then
		can:Destroy()
	end
	if icon and icon:IsA("ImageLabel") then
		icon.Visible = true
		icon.Image = prize.image or IconConfig.VOLTS
	end
end

-- A completion arrives as a data change (auto-claim), so the only way to tell a real one from a
-- repaint of an already-done quest is remembering what was claimed last pass.
local function celebrate(node: GuiObject?, row: Row, animate: boolean?): boolean
	local flip = row.claimed and not claimedSeen[row.key]
	claimedSeen[row.key] = row.claimed
	if flip and animate and node then
		UIAnim.punch(node, 1.45)
		UIAnim.flash(node, Color3.fromRGB(255, 214, 110))
		-- No sound: the always-on task strip owns the completion cue and this panel sits over it.
	end
	return flip
end

local function countText(row: Row): string
	return `{Format.comma(row.have)}/{Format.comma(row.target)}`
end

-- `spare` is the art's second chip, authored for a two-reward look this deliberately does not use.
local function dressPrize(host: Instance?, name: string, spare: string, row: Row): GuiObject?
	local chip = host and host:FindFirstChild(name)
	dressChip(chip, prizeOf(row))
	local extra = host and host:FindFirstChild(spare)
	if extra and extra:IsA("GuiObject") then
		extra.Visible = false
	end
	return if chip and chip:IsA("GuiObject") then chip else nil
end

local function dressLadder(card: Frame, row: Row, animate: boolean?)
	setText(card:FindFirstChild("Title"), row.title)
	setText(card:FindFirstChild("Progress"), countText(row))
	setFill(card:FindFirstChild("ProgressBar"), if row.target > 0 then row.have / row.target else 0, animate)

	-- Blank keeps whatever the art ships, so a quest with no id yet just wears the authored icon.
	local icon = card:FindFirstChild("Icon")
	if icon and icon:IsA("ImageLabel") and type(row.image) == "string" and #row.image > 0 then
		icon.Image = row.image
	end

	celebrate(dressPrize(card:FindFirstChild("Rewards"), "Ability", "Reward2", row), row, animate)

	-- A ladder row only ever shows the step you are ON, so its full-row cover has nothing to cover.
	local cover = card:FindFirstChild("Completed")
	if cover and cover:IsA("GuiObject") then
		cover.Visible = false
	end
end

-- The daily card is the strip's art, not the ladder's: different label names, two reward chips, and a
-- check-mark cover instead of a claimed chip.
local function dressDaily(card: Frame, row: Row, animate: boolean?)
	setText(card:FindFirstChild("QuestTitle"), row.title)
	setText(card:FindFirstChild("QuestProgress"), countText(row))
	setFill(card:FindFirstChild("ProgressBar"), if row.target > 0 then row.have / row.target else 0, animate)

	dressPrize(card, "Reward", "Reward2", row)

	local cover = card:FindFirstChild("Completed")
	local flip = celebrate(if cover and cover:IsA("GuiObject") then cover else nil, row, animate)
	if cover and cover:IsA("GuiObject") then
		if row.claimed and flip and animate then
			cover.Visible = true
			UIAnim.popIn(cover)
			UIAnim.flash(card, DONE_GLOW)
		else
			cover.Visible = row.claimed
		end
	end
end

-- Counts down to the daily roll, which is the DAILY block's clock: the ladders below it are lifetime
-- and never reset. Nothing is asked of the server -- the boundary is the same UTC midnight QuestService
-- rolls the set on (QuestConfig.resetsAt).
local function paintTimer()
	if timerLabel then
		local now = os.time()
		local label = timerLabel :: TextLabel
		label.Text = Format.clock(QuestConfig.resetsAt(now) - now)
		-- The art ships the digits switched OFF (the word beside them is on), so nothing was ever drawn
		-- however right the text was.
		label.Visible = true
	end
end

local function paint(animate: boolean?)
	if not list then
		return
	end
	paintTimer()

	local dailies = dailyRows()
	for i, card in dailyCards do
		local row = dailies[i]
		if row then
			dressDaily(card, row, animate)
		end
		card.Visible = row ~= nil
	end
	-- Before the first roll lands the section is empty; the block keeps its authored height whether the
	-- cards are up or not, so both it and its header go down together.
	if dailyHeader then
		dailyHeader.Visible = #dailies > 0
	end
	if dailyBlock then
		dailyBlock.Visible = #dailies > 0
	end

	local ladders = ladderRows()
	for i, row in ladders do
		local card = rowAt(i)
		if not card then
			break
		end
		card.LayoutOrder = LADDER_ORDER + i
		dressLadder(card, row, animate)
		card.Visible = true
	end
	for i = #ladders + 1, #rows do
		rows[i].Visible = false
	end
	if ladderHeader then
		ladderHeader.Visible = #ladders > 0
	end
end

-- OPEN / CLOSE ───────────────────────────────────────────────────────────────

local function visibleRows(): { Frame }
	local out: { Frame } = {}
	for _, card in dailyCards do
		if card.Visible then
			table.insert(out, card)
		end
	end
	for _, card in rows do
		if card.Visible then
			table.insert(out, card)
		end
	end
	return out
end

local function show()
	if not main then
		return
	end
	open = true
	paint(false) -- text + final state, no motion

	local live = visibleRows()
	-- Zero the bars BEFORE the animated pass, or paint(true) springs each one to where it already is
	-- and nothing ever moves.
	for _, card in live do
		setFill(card:FindFirstChild("ProgressBar"), 0, false)
	end
	-- Rows FADE in, staggered. Not staggerIn: that scales each row, and these are UIListLayout children
	-- — every row scaling up shoves the ones below it and the list squirms while it opens.
	for i, card in live do
		UIAnim.fadeTree(card, 1, 0)
		task.delay(ROW_STAGGER * (i - 1), function()
			if card.Parent then
				UIAnim.fadeTree(card, 0, 0.15)
			end
		end)
	end
	main.Visible = true
	-- Moves but does not fade: riseIn fades its whole subtree, which is these same rows, and two writers
	-- on one transparency washes the stagger out.
	UIAnim.slideIn(main, Vector2.new(0, 26), { skipFade = true })
	UIAnim.punch(main, 0.95)
	paint(true) -- now the bars have somewhere to travel from
end

local function hide()
	if not open then
		return
	end
	open = false
	if main then
		UIAnim.sinkOut(main)
	end
end

function TasksPanelController:Init()
	-- Resolved THROUGH its ScreenGui: the hotbar ships its own button frame called "Quests", and a bare
	-- recursive lookup makes no promise about which of the two it returns.
	local lobbyUI = UI.wait("LobbyUI", 10)
	local found = lobbyUI and lobbyUI:FindFirstChild("Quests")
	if not (found and found:IsA("Frame")) then
		warn("[TasksPanel] LobbyUI.Quests missing; quests panel disabled")
		return
	end
	main = found :: Frame
	main.Visible = false
	-- No HudScale: the panel sizes itself off its authored constraints, and a UIScale on top of that
	-- double-scales it (see docs/responsive-ui.md).

	local scroll = main:FindFirstChild("Main")
	if not (scroll and scroll:IsA("ScrollingFrame")) then
		warn("[TasksPanel] LobbyUI.Quests.Main missing; quests panel disabled")
		main = nil
		return
	end
	list = scroll :: ScrollingFrame

	-- The design ships several filled ladder samples; one becomes the hidden template and the roster
	-- decides the count. Everything else in the list — padding, headers, the daily block — is spine.
	for _, child in scroll:GetChildren() do
		if child:IsA("Frame") and child.Name == LADDER_ROW then
			if not rowTemplate then
				rowTemplate = child :: Frame
				;(child :: Frame).Visible = false
			else
				child:Destroy()
			end
		elseif child:IsA("Frame") and child.Name == HEADER then
			local label = child:FindFirstChildWhichIsA("TextLabel")
			if label and label.Text:lower():find("daily") then
				dailyHeader = child
			else
				ladderHeader = child
			end
		end
	end
	-- The art says "All Quests"; the ladders under it are Achievements — lifetime, progressive, claimed
	-- once. Written here rather than in the art so the two words can't drift apart, and AFTER the loop
	-- above, which tells the two headers apart by reading them.
	ShadowText.set(ladderHeader, "Achievements")

	if not rowTemplate then
		warn("[TasksPanel] no Quest row to clone from; quests panel disabled")
		main = nil
		return
	end

	-- The daily block is FIXED art: three authored cards, one per QuestConfig.DailyCount. They are
	-- dressed in place, never cloned — the block has no layout room for a fourth.
	local block = scroll:FindFirstChild(DAILY_BLOCK)
	dailyBlock = if block and block:IsA("GuiObject") then block else nil
	for _, child in if block then block:GetChildren() else {} do
		if child:IsA("Frame") then
			table.insert(dailyCards, child :: Frame)
		end
	end
	table.sort(dailyCards, function(a, b)
		return a.Name < b.Name
	end)
	if #dailyCards < QuestConfig.DailyCount then
		warn(`[TasksPanel] {#dailyCards} daily cards authored for {QuestConfig.DailyCount} dailies; the rest cannot show`)
	end

	local timer = pathTo(main, "Header", "Timer")
	local countdown = timer and timer:FindFirstChild("Countdown")
	timerLabel = if countdown and countdown:IsA("TextLabel") then countdown else nil
	-- The widget was copied over from the stock shop, where the word is "Restock in:". Written rather
	-- than left to the art: what resets here is the day's quests.
	local word = timer and timer:FindFirstChild("Title")
	if word and word:IsA("TextLabel") then
		word.Text = "Daily Resets in:"
	end
	if timer and not timerLabel then
		warn("[TasksPanel] Header.Timer has no Countdown label; the daily clock is off")
	end
	paintTimer() -- the authored placeholder must not survive the first frame

	MenuManager.register(MENU_ID, {
		group = "panel",
		roots = { main :: Instance },
		modal = true,
		freeze = false, -- a lobby overlay: keep walking while you read it
		label = "Quests",
		setOpen = function(on)
			if on then
				show()
			else
				hide()
			end
		end,
	})
end

function TasksPanelController:Start()
	if not main then
		return
	end

	local close = pathTo(main, "Header", "Close")
	local hit = close and close:FindFirstChild("TextButton")
	if hit and hit:IsA("GuiButton") then
		UIAnim.bindButton(hit, { target = close, wobble = 6 })
		hit.Activated:Connect(function()
			MenuManager.close(MENU_ID)
		end)
	else
		warn("[TasksPanel] Header.Close.TextButton missing; panel cannot be closed by its own button")
	end

	-- Only while the panel is up, so a closed board costs nothing per second. A day boundary crossed
	-- while it is open lands as a Quests data change (QuestService's own tick rolls the set), which
	-- repaints everything else.
	Loop.every(1, paintTimer, { active = function()
		return open
	end })

	DataController:OnReady(function()
		if open then
			paint(true)
		end
		-- The ladders read four counters owned by other services, so a repaint has to watch all of them
		-- and not just the quest block.
		for _, key in { "Quests", "Achievements", "Lifetime", "Wins", "Races", "Laps", "Playtime" } do
			DataController:OnChange(key, function()
				if open then
					paint(true)
				end
			end)
		end
	end)
end

return TasksPanelController
