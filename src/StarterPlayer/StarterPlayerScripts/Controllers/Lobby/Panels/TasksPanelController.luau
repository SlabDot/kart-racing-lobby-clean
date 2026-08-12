--!nonstrict
--@title: TasksPanelController
--[[@description:
	Drives the authored StarterGui.LobbyUI.Quests panel — the quest board behind the hotbar's Quests
	button. One scrolling list holding two kinds of row: today's dailies (QuestConfig.Pool, rolled into
	the profile by QuestService), then the lifetime ladders (QuestConfig.Achievements).

	A ladder contributes ONE row — the step the player is on — so 26 steps take 7 rows and finishing
	"Win 3 races" turns that row into "Win 5 races" instead of adding another. A finished ladder drops
	out entirely.

	Everything is read off the replicated profile; nothing here asks the server. Both tiers auto-claim
	server-side, so there is no claim button — a completion arrives as a data change.
	Registered with MenuManager as "Quests" in the "panel" group.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local QuestConfig = require(ReplicatedStorage.Config.QuestConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local UI = require(SharedUI:WaitForChild("UI"))
local DataController = require(Controllers:WaitForChild("DataController"))

local TasksPanelController = {}

local MENU_ID = "Quests"

-- The art ships a spacer pinned to the bottom of the list; rows have to sort ABOVE it.
local SPACER = "PaddingBottom"
local ROW_STAGGER = 0.045

local main: Frame?
local list: ScrollingFrame?
local rowTemplate: Frame?
local rows: { Frame } = {}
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
			title = quest.desc,
			image = quest.image,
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
			title = QuestConfig.ladderTitle(ladder, tier),
			image = ladder.image,
			have = math.min(tier.target, lifetimeOf(ladder.stat)),
			target = tier.target,
			volts = tier.volts,
			spray = tier.spray,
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

local function dressRow(card: Frame, row: Row, animate: boolean?)
	local title = card:FindFirstChild("Title")
	if title and title:IsA("TextLabel") then
		title.Text = row.title
	end
	local count = card:FindFirstChild("Progress")
	if count and count:IsA("TextLabel") then
		count.Text = `{row.have}/{row.target}`
	end
	setFill(card:FindFirstChild("ProgressBar"), if row.target > 0 then row.have / row.target else 0, animate)

	-- Blank keeps whatever the art ships, so a quest with no id yet just wears the authored icon.
	local icon = card:FindFirstChild("Icon")
	if icon and icon:IsA("ImageLabel") and type(row.image) == "string" and #row.image > 0 then
		icon.Image = row.image
	end

	-- The reward chip. Its authored label is a drop CHANCE; these rewards are certain, so it carries
	-- what you get instead — the spray when there is one, since that is the part worth crossing the
	-- room for, and the Volts otherwise.
	local chip = pathTo(card, "Rewards", "Ability")
	local chance = chip and chip:FindFirstChild("Chance")
	if chance and chance:IsA("TextLabel") then
		chance.Text = if row.spray then row.spray else `+{row.volts}`
	end

	if row.claimed and not claimedSeen[row.key] and animate and chip and chip:IsA("GuiObject") then
		UIAnim.punch(chip, 1.45)
		UIAnim.flash(chip, Color3.fromRGB(255, 214, 110))
		-- No sound: the always-on task strip owns the completion cue and this panel sits over it.
	end
	claimedSeen[row.key] = row.claimed
end

local function paint(animate: boolean?)
	if not list then
		return
	end
	local model: { Row } = {}
	for _, row in dailyRows() do
		table.insert(model, row)
	end
	for _, row in ladderRows() do
		table.insert(model, row)
	end

	for i, row in model do
		local card = rowAt(i)
		if not card then
			break
		end
		card.LayoutOrder = i
		dressRow(card, row, animate)
		card.Visible = true
	end
	for i = #model + 1, #rows do
		rows[i].Visible = false
	end
end

-- OPEN / CLOSE ───────────────────────────────────────────────────────────────

local function visibleRows(): { Frame }
	local out: { Frame } = {}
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
	HudScale.attach(main)

	local scroll = main:FindFirstChild("Main")
	if not (scroll and scroll:IsA("ScrollingFrame")) then
		warn("[TasksPanel] LobbyUI.Quests.Main missing; quests panel disabled")
		main = nil
		return
	end
	list = scroll :: ScrollingFrame

	-- The authored row STAYS as the hidden template; the design ships five filled samples and the
	-- roster decides the count. PaddingBottom is the list's bottom spacer, not a row.
	for _, child in scroll:GetChildren() do
		if child:IsA("Frame") and child.Name ~= SPACER then
			if not rowTemplate then
				rowTemplate = child :: Frame
				;(child :: Frame).Visible = false
			else
				child:Destroy()
			end
		end
	end
	if not rowTemplate then
		warn("[TasksPanel] no Quest row to clone from; quests panel disabled")
		main = nil
		return
	end

	MenuManager.register(MENU_ID, {
		group = "panel",
		roots = { main :: GuiObject },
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
