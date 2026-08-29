--!strict
--@title: RankedController
--[[@description:
	Drives the authored StarterGui.Lobby.Ranked screen — two pages behind one panel.

	`Main` is the LADDER: a horizontal scroller alternating a tier card (`SlotHolder`) with that
	tier's prizes (`Rewards`), built one pair per Config/RankConfig tier, plus the progress bar from
	the player's trophies to the next tier. `Leaderboard` is the season's top N, asked of
	RankBoardService once per open.

	Everything on the ladder page is read off the replicated profile, so a trophy change repaints it
	with no remote. Registered with MenuManager as "Ranked" in the "panel" group.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local RankConfig = require(ReplicatedStorage.Config.RankConfig)
local Format = require(ReplicatedStorage.Scripts.Format)
local Network = require(ReplicatedStorage.Scripts.Network)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))
local DataController = require(Controllers:WaitForChild("DataController"))

local RankedController = {}

local MENU_ID = "Ranked"
local BOARD_REMOTE = "RankedBoard"

-- The authored scroller is a fixed spine: the two padding frames must keep their extreme orders, and
-- every built pair sorts between them. Two per tier, so a card and its prizes stay adjacent.
local TIER_ORDER = 0
-- The board is asked for once per open at most this often; it only moves on the server's own refresh.
local BOARD_TTL = 30

local screen: ScreenGui?
local mainPage: Frame?
local boardPage: Frame?
local tierTemplate: Frame?
local rewardTemplate: Frame?
local slotTemplate: ImageButton?
local boardList: ScrollingFrame?

local tierCards: { Frame } = {}
local rewardCards: { Frame } = {}
local boardRows: { ImageButton } = {}
local open = false
local boardFetchedAt = -math.huge
local boardGen = 0

local function label(root: Instance, name: string): TextLabel?
	local found = root:FindFirstChild(name, true)
	-- A state gradient authored under the same name as its widget resolves FIRST on a recursive find,
	-- and a nil-checked-but-untyped result is a silent no-op forever after.
	return if found and found:IsA("TextLabel") then found else nil
end

local function image(root: Instance, name: string): ImageLabel?
	local found = root:FindFirstChild(name, true)
	return if found and found:IsA("ImageLabel") then found else nil
end

local function trophies(): number
	return tonumber(DataController:Get({ "Ranked", "Trophies" })) or 0
end

-- BUILD ──────────────────────────────────────────────────────────────────────

-- The design ships several filled samples of each; the first becomes the template and RankConfig
-- decides the count. Everything else in the scroller (the two padding frames) is spine.
local function claimTemplates(list: ScrollingFrame)
	for _, child in list:GetChildren() do
		if not child:IsA("Frame") then
			continue
		end
		if child.Name == "SlotHolder" then
			if not tierTemplate then
				tierTemplate = child
				child.Visible = false
			else
				child:Destroy()
			end
		elseif child.Name == "Rewards" then
			if not rewardTemplate then
				rewardTemplate = child
				child.Visible = false
			else
				child:Destroy()
			end
		end
	end
end

local function dressReward(card: Frame, tier: RankConfig.Tier)
	ShadowText.set(card:FindFirstChild("Folder"), `{tier.label} Rewards`)
	local tiles = RankConfig.rewardTiles(tier)
	local slots: { Frame } = {}
	for _, child in card:GetChildren() do
		if child:IsA("Frame") and string.match(child.Name, "^Slot") then
			table.insert(slots, child)
		end
	end
	table.sort(slots, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)
	for i, slot in slots do
		local tile = tiles[i]
		slot.Visible = tile ~= nil
		if not tile then
			continue
		end
		local icon = image(slot, "AbilityIcon")
		if icon and tile.image ~= "" then
			icon.Image = tile.image
		end
		-- Always the quantity chip, never the name: it is a corner badge sized for "x50", and a reward
		-- called "Basic Skin Wheel" dropped into it renders as three unreadable characters.
		local amount = label(slot, "Amount")
		if amount then
			amount.Text = `x{Format.comma(tile.amount)}`
		end
	end
	if #tiles > #slots then
		warn(`[Ranked] {tier.label} has {#tiles} rewards but only {#slots} authored slots`)
	end
end

local function dressTier(card: Frame, tier: RankConfig.Tier)
	ShadowText.set(card:FindFirstChild("Title"), tier.label)
	local icon = image(card, "Icon")
	if icon then
		RankConfig.dressBadge(icon, tier)
	end
	local req = card:FindFirstChild("Requirements")
	if req then
		ShadowText.set(req:FindFirstChild("Requirement"), Format.comma(tier.min))
		local mark = image(req, "Icon")
		if mark then
			mark.Image = RankConfig.Art.Trophy
		end
	end
end

local function build(list: ScrollingFrame)
	for i, tier in RankConfig.Tiers do
		local card = (tierTemplate :: Frame):Clone()
		card.LayoutOrder = TIER_ORDER + i * 2
		card.Visible = true
		dressTier(card, tier)
		card.Parent = list
		tierCards[i] = card

		local rewards = (rewardTemplate :: Frame):Clone()
		rewards.LayoutOrder = TIER_ORDER + i * 2 + 1
		rewards.Visible = true
		dressReward(rewards, tier)
		rewards.Parent = list
		rewardCards[i] = rewards
	end
end

-- PAINT ──────────────────────────────────────────────────────────────────────

local function paintLadder()
	local have = trophies()
	local _, index = RankConfig.tierAt(have)

	for i, card in tierCards do
		local yours = card:FindFirstChild("YourRank")
		if yours and yours:IsA("GuiObject") then
			yours.Visible = i == index
		end
	end

	local page = mainPage
	if not page then
		return
	end
	local wallet = page:FindFirstChild("Requirements")
	if wallet then
		ShadowText.set(wallet:FindFirstChild("Requirement"), Format.comma(have))
		local mark = image(wallet, "Icon")
		if mark then
			mark.Image = RankConfig.Art.Trophy
		end
	end

	local bar = page:FindFirstChild("ProgressBar")
	if not bar then
		return
	end
	local tier = RankConfig.Tiers[index]
	local ahead = RankConfig.Tiers[index + 1]
	ShadowText.set(bar:FindFirstChild("Current"), tier.label)
	ShadowText.set(bar:FindFirstChild("Next"), if ahead then ahead.label else tier.label)
	for _, side in { "Current", "Next" } do
		local holder = bar:FindFirstChild(side)
		local icon = if holder then image(holder, "Icon") else nil
		local of = if side == "Current" then tier else (ahead or tier)
		if icon then
			RankConfig.dressBadge(icon, of)
		end
	end

	-- The top tier has no threshold ahead of it, so its bar is full rather than dividing by nothing.
	local alpha = 1
	if ahead then
		local span = ahead.min - tier.min
		alpha = if span > 0 then math.clamp((have - tier.min) / span, 0, 1) else 1
	end
	local filler = bar:FindFirstChild("Filler")
	if filler and filler:IsA("GuiObject") then
		UIAnim.fillBar(filler, alpha)
	end
end

-- LEADERBOARD ────────────────────────────────────────────────────────────────

local function rowAt(i: number): ImageButton?
	local existing = boardRows[i]
	if existing then
		return existing
	end
	local list, template = boardList, slotTemplate
	if not (list and template) then
		return nil
	end
	local row = template:Clone()
	row.LayoutOrder = i
	row.Parent = list
	boardRows[i] = row
	return row
end

local function dressRow(row: ImageButton, place: number, entry: any)
	local holder = row:FindFirstChild("PlayerHolder")
	if holder then
		ShadowText.set(holder:FindFirstChild("Place"), `#{place}`)
		local avatar = image(holder, "Avatar")
		if avatar then
			avatar.Image = `rbxthumb://type=AvatarHeadShot&id={entry.userId}&w=150&h=150`
		end
		local level = holder:FindFirstChild("Level")
		if level and level:IsA("GuiObject") then
			-- The level rides packed inside the board's sorted value, so an old row written before that
			-- existed reads 0. Hidden rather than drawn as "Lv 0", which states something untrue.
			level.Visible = (tonumber(entry.level) or 0) > 0
			ShadowText.set(label(level, "Level"), Format.comma(entry.level or 0))
		end
	end
	local names = row:FindFirstChild("NamesHolder")
	if names then
		-- Never truncated: a display name is the one string on this row that is the player's own.
		ShadowText.set(names:FindFirstChild("DisplayName"), entry.display)
		ShadowText.set(names:FindFirstChild("Username"), if entry.user ~= "" then `@{entry.user}` else "")
	end
	local badge = row:FindFirstChild("Next")
	if badge then
		ShadowText.set(badge:FindFirstChild("Title"), Format.comma(entry.trophies))
		local icon = image(badge, "Icon")
		if icon then
			icon.Image = RankConfig.Art.Trophy
		end
	end
	row.Visible = true
end

local function paintBoard(rows: { any })
	for i, entry in rows do
		local row = rowAt(i)
		if not row then
			break
		end
		dressRow(row, i, entry)
	end
	for i = #rows + 1, #boardRows do
		boardRows[i].Visible = false
	end
end

local function refreshBoard(force: boolean?)
	if not force and os.clock() - boardFetchedAt < BOARD_TTL then
		return
	end
	boardGen += 1
	local gen = boardGen
	task.spawn(function()
		local ok, snapshot = Network.invoke(BOARD_REMOTE)
		-- A second open inside the first fetch would otherwise paint the older answer over the newer.
		if gen ~= boardGen or not (ok and type(snapshot) == "table") then
			return
		end
		boardFetchedAt = os.clock()
		paintBoard(snapshot.rows or {})
	end)
end

-- PAGES ──────────────────────────────────────────────────────────────────────

local function showPage(board: boolean)
	if mainPage then
		mainPage.Visible = not board
	end
	if boardPage then
		boardPage.Visible = board
	end
	if board then
		refreshBoard()
		if boardPage then
			UIAnim.riseIn(boardPage, 24)
		end
	elseif mainPage then
		paintLadder()
		UIAnim.riseIn(mainPage, 24)
	end
end

local function bind(button: Instance?, fn: () -> ())
	local node = button
	if not (node and node:IsA("GuiObject")) then
		return
	end
	local hit = node:FindFirstChild("Main")
	local target = if hit and hit:IsA("GuiButton") then hit else nil
	if not target then
		target = if node:IsA("GuiButton") then node :: GuiButton else nil
	end
	if not target then
		warn(`[Ranked] {node.Name} has no button to bind; it does nothing`)
		return
	end
	UIAnim.bindButton(target, { target = node :: GuiObject, wobble = 5 })
	target.Activated:Connect(fn)
end

local function bindPageButtons(page: Frame, toBoard: boolean)
	local buttons = page:FindFirstChild("Buttons")
	if not buttons then
		return
	end
	bind(buttons:FindFirstChild("Play"), function()
		MenuManager.close(MENU_ID, true)
		-- Lazy: RankedQueueController's Ranks button opens THIS screen, so a top-level require is a cycle.
		require(script.Parent.RankedQueueController).Open()
	end)
	bind(buttons:FindFirstChild("Leaderboard"), function()
		showPage(toBoard)
	end)
end

-- OPEN / CLOSE ───────────────────────────────────────────────────────────────

local function show()
	local gui = screen
	if not gui then
		return
	end
	open = true
	gui.Enabled = true
	showPage(false)
end

local function hide()
	if not open then
		return
	end
	open = false
	if mainPage then
		UIAnim.sinkOut(mainPage)
	end
	local gui = screen
	if gui then
		-- After the exit, or the screen blinks out from under its own animation.
		task.delay(0.25, function()
			if not open and gui.Parent then
				gui.Enabled = false
			end
		end)
	end
end

function RankedController.Open()
	MenuManager.open(MENU_ID)
end

function RankedController:Init()
	if not RankConfig.Enabled then
		return -- ranked is dark; nothing opens the ladder, so it never registers a menu
	end
	local gui = UI.wait("Ranked", 6)
	if not (gui and gui:IsA("ScreenGui")) then
		warn("[Ranked] StarterGui.Lobby.Ranked missing; the ranked screen is disabled")
		return
	end
	screen = gui
	-- The controller owns this screen's visibility outright (it is deliberately not UI.Huds chrome), so
	-- the authored rest state must not decide whether it is up on the first frame.
	gui.Enabled = false

	local main = gui:FindFirstChild("Main")
	local board = gui:FindFirstChild("Leaderboard")
	if not (main and main:IsA("Frame") and board and board:IsA("Frame")) then
		warn("[Ranked] Ranked.Main / Ranked.Leaderboard missing; the ranked screen is disabled")
		screen = nil
		return
	end
	mainPage, boardPage = main, board

	local list = main:FindFirstChild("ScrollingFrame")
	if not (list and list:IsA("ScrollingFrame")) then
		warn("[Ranked] Ranked.Main.ScrollingFrame missing; the ladder cannot be built")
		screen = nil
		return
	end
	claimTemplates(list)
	if not (tierTemplate and rewardTemplate) then
		warn("[Ranked] no SlotHolder / Rewards to clone from; the ladder cannot be built")
		screen = nil
		return
	end
	build(list)

	local boardScroll = board:FindFirstChild("ScrollingFrame", true)
	if boardScroll and boardScroll:IsA("ScrollingFrame") then
		boardList = boardScroll
		for _, child in boardScroll:GetChildren() do
			if child:IsA("ImageButton") and child.Name == "Slot" then
				if not slotTemplate then
					slotTemplate = child
					child.Visible = false
				else
					child:Destroy()
				end
			end
		end
	end
	if not slotTemplate then
		warn("[Ranked] no leaderboard Slot to clone from; the board page will be empty")
	end

	MenuManager.register(MENU_ID, {
		group = "panel",
		roots = { gui :: Instance },
		modal = true,
		freeze = false, -- a lobby overlay: keep walking while you read it
		label = "Ranked",
		setOpen = function(on)
			if on then
				show()
			else
				hide()
			end
		end,
	})
end

function RankedController:Start()
	if not screen then
		return
	end

	bind((screen :: ScreenGui):FindFirstChild("CloseButton"), function()
		MenuManager.close(MENU_ID)
	end)
	bindPageButtons(mainPage :: Frame, true)
	bindPageButtons(boardPage :: Frame, false)

	DataController:OnReady(function()
		if open then
			paintLadder()
		end
		DataController:OnChange("Ranked", function()
			if open then
				paintLadder()
			end
		end)
	end)
end

return RankedController
