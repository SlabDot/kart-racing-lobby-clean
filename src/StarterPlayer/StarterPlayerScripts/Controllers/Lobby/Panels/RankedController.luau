--!strict
--@title: RankedController
--[[@description:
	Drives the authored StarterGui.Lobby.Ranked screen — two pages behind one panel.

	`Main` is the LADDER: a horizontal scroller alternating a tier card (`SlotHolder`) with that
	tier's prizes (`Rewards`), built one pair per Config/RankConfig tier, plus the progress bar from
	the player's trophies to the next tier. `Leaderboard` is the season's top N, asked of
	RankBoardService once per open: a virtual list of cards, podium-coloured for 1-3, each opening
	that player's profile card.

	Everything on the ladder page is read off the replicated profile, so a trophy change repaints it
	with no remote. Registered with MenuManager as "Ranked" in the "panel" group.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local RankConfig = require(ReplicatedStorage.Config.RankConfig)
local Format = require(ReplicatedStorage.Scripts.Format)
local Network = require(ReplicatedStorage.Scripts.Network)
local DisplayName = require(ReplicatedStorage.Scripts.DisplayName)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))
local View = require(SharedUI:WaitForChild("View"))
local Loop = require(SharedUI:WaitForChild("Loop"))
local DataController = require(Controllers:WaitForChild("DataController"))
local AbilityCard = require(SharedUI:WaitForChild("AbilityCard"))
local Import = require(SharedUI:WaitForChild("Import"))
local PlayerProfileController = require(script.Parent:WaitForChild("PlayerProfileController"))
local PrizeModel = Import("PrizeModel") :: any
local CatalogKinds = Import("Config/CatalogKinds") :: any

local RankedController = {}

local MENU_ID = "Ranked"
local PROFILE_MENU = "PlayerProfile"
local BOARD_REMOTE = "RankedBoard"

-- The authored scroller is a fixed spine: the two padding frames must keep their extreme orders, and
-- every built pair sorts between them. Two per tier, so a card and its prizes stay adjacent.
local TIER_ORDER = 0
-- The board is asked for once per open at most this often; it only moves on the server's own refresh.
local BOARD_TTL = 30
-- A server answers its first minute with "not warm yet" rather than with a board, so an early open has
-- to ask again. Capped: a server that never warms is a dead board, not something to keep poking.
local BOARD_RETRY = 3
local BOARD_MAX_TRIES = 8
-- The floor under every ask, forced ones included: flipping the page back and forth must not outpace
-- the server's own limiter, which answers a spammer with nothing at all.
local BOARD_MIN_GAP = 2

local screen: ScreenGui?
local mainPage: Frame?
local boardPage: Frame?
-- Sunk and raised with the pages: it is the ScreenGui's own child, so neither page's motion carries it.
local closeButton: GuiObject?
-- Its label. The button does two jobs (setCloseGuard backs the board out rather than closing the
-- screen), and until it SAID so the only way to find out was to press it.
local closeTitle: Instance?
-- WHICH MENU OPENED THIS SCREEN, if any. Back belongs to the player's own trail: being handed the
-- rewards ladder because that is this screen's first page is not going back, it is being put somewhere
-- they have never been. nil = nobody sent them, so the button closes.
local origin: (() -> ())? = nil
-- ...and whether they walked from the ladder to the board INSIDE this screen, which is the one Back
-- that stays here. Spent the moment they walk it in reverse.
local innerTrail = false
local tierTemplate: Frame?
local rewardTemplate: Frame?
local slotTemplate: ImageButton?
local boardList: ScrollingFrame?

local tierCards: { Frame } = {}
local rewardCards: { Frame } = {}
local ladderList: ScrollingFrame? -- kept so the ladder can be scrolled to the player's own tier
local open = false
local boardFetchedAt = -math.huge
local boardGen = 0
local boardTries = 0
local boardAskedAt = -math.huge
local boardAsking = false
local boardStatus: TextLabel?
local barSeated = false
local openToBoard = false
local profileFromBoard = false

-- A path from `root`, never a search: "Title" names 32 nodes in this screen alone. View.at warns on
-- both ways of missing, so a lookup that stops resolving is a line in Output rather than a dead panel.
local function label(root: Instance, path: string): TextLabel?
	return View.at(root, path, "TextLabel") :: TextLabel?
end

local function image(root: Instance, path: string): ImageLabel?
	return View.at(root, path, "ImageLabel") :: ImageLabel?
end

local function trophies(): number
	return tonumber(DataController:Get({ "Ranked", "Trophies" })) or 0
end

-- BUILD ──────────────────────────────────────────────────────────────────────

-- The design ships several filled samples of each and RankConfig decides the count. Everything else in
-- the scroller (the two padding frames) is spine.
--
-- The tier card is TWO-STATE authored art: only one sample carries `YourRank`, the "Your Rank!" flag
-- the current tier wears. Taking the FIRST child would be a coin flip on GetChildren order -- and the
-- flat sample winning it means every built card lacks the label, so the ladder silently loses its
-- only marker for where the player actually is. So the richest sample wins, deliberately.
local function claimTemplates(list: ScrollingFrame)
	local function richer(candidate: Frame, held: Frame?): boolean
		if not held then
			return true
		end
		return candidate:FindFirstChild("YourRank") ~= nil
			and held:FindFirstChild("YourRank") == nil
	end
	local spent: { Frame } = {}
	for _, child in list:GetChildren() do
		if not child:IsA("Frame") then
			continue
		end
		if child.Name == "SlotHolder" then
			if richer(child, tierTemplate) then
				if tierTemplate then
					table.insert(spent, tierTemplate)
				end
				tierTemplate = child
				child.Visible = false
			else
				table.insert(spent, child)
			end
		elseif child.Name == "Rewards" then
			if not rewardTemplate then
				rewardTemplate = child
				child.Visible = false
			else
				table.insert(spent, child)
			end
		end
	end
	for _, sample in spent do
		sample:Destroy()
	end
end

-- A prize's art. A catalogue prize (the World Class kart skin) carries none: its icon lives in the kart
-- and ability trees, which RankConfig may not pull onto the boot path, so PrizeModel answers for it.
local function tileImage(tile: RankConfig.RewardTile): string?
	if tile.image ~= "" then
		return tile.image
	end
	return if tile.kind then PrizeModel.icon(tile) else nil
end

-- A prize's TIER, which the slot is then drawn in. An item carries its own; a catalogue prize is
-- described by the same table the shop cards read, so the World Class kart skin lands on its Mythic.
local function tileRarity(tile: RankConfig.RewardTile): string?
	if tile.rarity then
		return tile.rarity
	end
	return if tile.kind and tile.id then CatalogKinds.look({ kind = tile.kind, id = tile.id }).rarity else nil
end

-- The ladder's FLAT art -- the tier word, the "Your Rank!" flag, a prize's quantity chip. None of it
-- carries a tier, so it wears the offset slide rather than the rarity scroll, staggered per card so
-- light crosses the row instead of the whole ladder breathing at once. The ladder is built once and
-- lives as long as the screen, so nothing here needs stopping.
local function shineArt(nodes: { Instance? }, index: number)
	local gradients: { UIGradient } = {}
	for _, node in nodes do
		local grad = if node then node:FindFirstChildOfClass("UIGradient") else nil
		if grad then
			table.insert(gradients, grad)
		end
	end
	UIAnim.shine(gradients, { amount = 0.22, period = 2.8, phase = AbilityCard.phaseFor(index) })
end

-- The slot ships the ability card's tree (Main, its rim stroke, the Glow halo), so its three layers go
-- on through AbilityCard -- a prize reads the same tier here as it does in the shop and the garage.
-- A tier-less prize (a roll) keeps the authored blue.
--
-- Then the ramp travels: painted means the slot carries a tier, so it gets the same rarity scroll every
-- other tier card in the game wears. The exclusive holder is written BEFORE the scroll samples it, or
-- the tier ramp underneath is what ends up on the rail.
-- Returns stop(): a slot that is REPAINTED -- the roll slot, walking its pool -- must hand the old
-- tier's ramp back before the new one is sampled. A slot painted once never needs it: the ladder is
-- built once and lives as long as the screen.
local function paintSlot(slot: Frame, tile: RankConfig.RewardTile): () -> ()
	local rarity = tileRarity(tile)
	if not (rarity or tile.exclusive) then
		return function() end
	end
	local painted = AbilityCard.paint(slot, rarity)
	if tile.exclusive then
		for _, gradient in painted do
			gradient.Color = RankConfig.ExclusiveHolder
		end
	end
	return UIAnim.scroll(painted)
end

-- A ROLL prize is a different thing per player -- Platinum pays a kart skin the player does not own
-- yet, drawn at pay time -- so one generic kart icon advertises none of it. The slot walks the POOL
-- instead: every skin the ladder can draw, one at a time, each in its own tier.
local ROLL_SWAP = 1.6

local function rollTiles(kind: string): { RankConfig.RewardTile }
	local out: { RankConfig.RewardTile } = {}
	-- The pool as the ladder can EVER draw it, not as this player would draw it: the card is an
	-- advertisement, and filtering it by ownership would empty it for the collector it is aimed at.
	for _, id in CatalogKinds.rollableIds(kind) do
		if not RankConfig.RollExcluded[id] then
			table.insert(out, { image = "", amount = 1, label = id, kind = kind, id = id })
		end
	end
	return out
end

-- Parked with the panel: the ladder is built once and outlives every close, so the swap only runs
-- while someone is looking at it.
local function cycleRoll(slot: Frame, tiles: { RankConfig.RewardTile })
	local icon = image(slot, "Main/AbilityIcon")
	local at = 0
	local unpaint: () -> () = function() end
	local function step()
		at = at % #tiles + 1
		local tile = tiles[at]
		if icon then
			icon.Image = tileImage(tile) or icon.Image
		end
		unpaint()
		unpaint = paintSlot(slot, tile)
	end
	step()
	Loop.every(ROLL_SWAP, step, { active = function()
		return open
	end })
end

local function dressReward(card: Frame, tier: RankConfig.Tier, index: number)
	-- The TITLE, not the Folder holding it: ShadowText.set writes every label under whatever it is
	-- handed, so aiming it at the folder renames anything else that ever gets parented there.
	ShadowText.set(View.at(card, "Folder/Title"), `{tier.label} Rewards`)
	local tiles = RankConfig.rewardTiles(tier)
	local slots: { Frame } = {}
	local at: { [Instance]: number } = {}
	for _, child in card:GetChildren() do
		if child:IsA("Frame") and string.match(child.Name, "^Slot") then
			table.insert(slots, child)
			at[child] = #slots
		end
	end
	-- Child order is the tiebreak, and it does the work: the authored row ships every slot as a clone
	-- of one another, so they share a name AND a LayoutOrder. Sorting on LayoutOrder alone left the
	-- prizes in whatever order GetChildren happened to hand back, which is not stable across a re-save.
	table.sort(slots, function(a, b)
		if a.LayoutOrder ~= b.LayoutOrder then
			return a.LayoutOrder < b.LayoutOrder
		end
		return at[a] < at[b]
	end)
	for i, slot in slots do
		local tile = tiles[i]
		slot.Visible = tile ~= nil
		if not tile then
			continue
		end
		local pool = if tile.roll then rollTiles(tile.roll) else {}
		if #pool > 0 then
			cycleRoll(slot, pool)
		else
			local icon = image(slot, "Main/AbilityIcon")
			if icon then
				icon.Image = tileImage(tile) or icon.Image
			end
			paintSlot(slot, tile)
		end
		-- Always the quantity chip, never the name: it is a corner badge sized for "x50", and a reward
		-- called "Basic Skin Wheel" dropped into it renders as three unreadable characters.
		local amount = label(slot, "Amount")
		if amount then
			amount.Text = `x{Format.comma(tile.amount)}`
			shineArt({ amount }, index + i)
		end
	end
	shineArt({ View.at(card, "Folder/Title") }, index)
	if #tiles > #slots then
		warn(`[Ranked] {tier.label} has {#tiles} rewards but only {#slots} authored slots`)
	end
end

local function dressTier(card: Frame, tier: RankConfig.Tier, index: number)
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
	shineArt({ card:FindFirstChild("Title"), card:FindFirstChild("YourRank") }, index)
end

-- A ScrollingFrame resolves a child's SCALE against its canvas, so a scale-sized child grows the
-- canvas, which regrows the child, and AutomaticCanvasSize runs away: measured on the ladder at 67M px
-- of canvas, with the far end of the list unreachable long before that. Same cut as GarageHud's rail --
-- resolve every scroll-axis metric against the WINDOW as an offset, then write the canvas by hand.
local function pinCanvas(list: ScrollingFrame)
	local layout = list:FindFirstChildOfClass("UIListLayout")
	if not layout then
		return
	end
	local horizontal = layout.FillDirection == Enum.FillDirection.Horizontal
	local listPad = layout.Padding
	-- Captured before the rewrite overwrites the scale a later resize has to re-resolve. Weak keys so a
	-- rebuilt list does not hold its old rows alive.
	local authored: { [GuiObject]: UDim } = setmetatable({}, { __mode = "k" }) :: any
	local pinned = false

	local function pin(child: GuiObject, window: number)
		if child:FindFirstChildOfClass("UIAspectRatioConstraint") then
			return -- sized off the cross axis; its scroll-axis scale never resolves
		end
		local was = authored[child]
		if not was then
			was = if horizontal then child.Size.X else child.Size.Y
			authored[child] = was
		end
		local px = was.Scale * window + was.Offset
		local size = child.Size
		child.Size = if horizontal
			then UDim2.new(0, px, size.Y.Scale, size.Y.Offset)
			else UDim2.new(size.X.Scale, size.X.Offset, 0, px)
	end

	-- Split for a reason: the pin needs a real window, but the canvas must still be re-synced when the
	-- layout settles a frame later, or it stays short of the content by whatever the pin just changed.
	local function resolve()
		local window = if horizontal then list.AbsoluteWindowSize.X else list.AbsoluteWindowSize.Y
		if window <= 0 then
			return -- pinning against a closed screen's zero window would flatten every row
		end
		layout.Padding = UDim.new(0, listPad.Scale * window + listPad.Offset)
		for _, child in list:GetChildren() do
			if child:IsA("GuiObject") then
				pin(child, window)
			end
		end
		pinned = true
		list.AutomaticCanvasSize = Enum.AutomaticSize.None
	end

	local function sync()
		if not pinned then
			return
		end
		local content = layout.AbsoluteContentSize
		list.CanvasSize = if horizontal
			then UDim2.fromOffset(math.ceil(content.X), 0)
			else UDim2.fromOffset(0, math.ceil(content.Y))
	end

	resolve()
	sync()
	layout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
		if not pinned then
			resolve()
		end
		sync()
	end)
	list:GetPropertyChangedSignal("AbsoluteWindowSize"):Connect(function()
		resolve()
		sync()
	end)
	list.ChildAdded:Connect(function(child)
		if not child:IsA("GuiObject") then
			return
		end
		if pinned then
			pin(child, if horizontal then list.AbsoluteWindowSize.X else list.AbsoluteWindowSize.Y)
			sync()
		end
	end)
end

local function build(list: ScrollingFrame)
	for i, tier in RankConfig.Tiers do
		local card = (tierTemplate :: Frame):Clone()
		card.LayoutOrder = TIER_ORDER + i * 2
		card.Visible = true
		dressTier(card, tier, i)
		card.Parent = list
		tierCards[i] = card

		local rewards = (rewardTemplate :: Frame):Clone()
		rewards.LayoutOrder = TIER_ORDER + i * 2 + 1
		rewards.Visible = true
		dressReward(rewards, tier, i)
		rewards.Parent = list
		rewardCards[i] = rewards
	end
	ladderList = list
	pinCanvas(list)
end

-- PAINT ──────────────────────────────────────────────────────────────────────

-- WHERE THE PLAYER IS: the tier they hold wears the authored "Your Rank!" flag and keeps its Shine,
-- and nothing else on the ladder is marked at all. The Shine is the swing -- it is authored ON for
-- every sample, so leaving it that way made twelve identical badges out of which exactly one mattered.
-- A passed tier is deliberately left at FULL strength: the filled track behind it already says how far
-- the player has come, and dimming or stamping the card on top of that only made the ladder busy.
local function paintTierState(i: number, index: number)
	local card = tierCards[i]
	if not card then
		return
	end
	local yours = card:FindFirstChild("YourRank")
	if yours and yours:IsA("GuiObject") then
		yours.Visible = i == index
	end
	local shine = card:FindFirstChild("Shine")
	if shine and shine:IsA("GuiObject") then
		shine.Visible = i == index
	end
end

-- THE TRACK. The `Bar` inside each rewards card is not that card's own meter -- it is the rail drawn
-- between two badges, so it fills from this tier's threshold to the next one's. A run of full rails
-- behind the player and empty ones ahead is the ladder saying how far along it they are, without a
-- number. It shipped dead at an authored 40%; only how far it fills is written, never its colour.
local function paintRail(i: number, have: number, instant: boolean)
	local rewards = rewardCards[i]
	local rail = if rewards then View.at(rewards, "Folder/Bar") else nil
	local fill = if rail then rail:FindFirstChild("Filler") else nil
	if not (fill and fill:IsA("GuiObject")) then
		return
	end
	local tier = RankConfig.Tiers[i]
	local ahead = RankConfig.Tiers[i + 1]
	local alpha
	if ahead and ahead.min > tier.min then
		alpha = math.clamp((have - tier.min) / (ahead.min - tier.min), 0, 1)
	else
		alpha = if have >= tier.min then 1 else 0
	end
	UIAnim.fillBar(fill, alpha, instant)
end

-- Put the player's own tier under the middle of the window. Instant, not sprung: this runs as the page
-- comes up, and a ladder seen sliding to a stop reads as the screen still loading.
local function centreOnCurrent(): boolean
	local list = ladderList
	if not list then
		return true -- nothing to centre; never worth retrying
	end
	local _, index = RankConfig.tierAt(trophies())
	local card = tierCards[index]
	local window = list.AbsoluteWindowSize.X
	if not card or window <= 0 or card.AbsoluteSize.X <= 0 then
		return false -- the page is still closed, so nothing has a measurable position yet
	end
	-- Through the CANVAS, not the window: AbsolutePosition is where the card is on screen right now,
	-- which already has the current scroll subtracted out of it.
	local at = card.AbsolutePosition.X - list.AbsolutePosition.X + list.CanvasPosition.X
	local room = math.max(0, list.CanvasSize.X.Offset - window)
	list.CanvasPosition = Vector2.new(
		math.clamp(at + card.AbsoluteSize.X * 0.5 - window * 0.5, 0, room),
		list.CanvasPosition.Y
	)
	return true
end

-- pinCanvas resolves the row widths off a REAL window, so on the first open none of this has a size
-- yet -- the panel was hidden a frame ago. Try now, else take the next window measurement and go.
local function centreWhenReady()
	if centreOnCurrent() then
		return
	end
	local list = ladderList
	if not list then
		return
	end
	local conn: RBXScriptConnection
	conn = list:GetPropertyChangedSignal("AbsoluteWindowSize"):Connect(function()
		if centreOnCurrent() then
			conn:Disconnect()
		end
	end)
end

local function paintLadder()
	local have = trophies()
	local _, index = RankConfig.tierAt(have)

	local instant = not barSeated
	for i in tierCards do
		paintTierState(i, index)
		paintRail(i, have, instant)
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
	-- Only how FAR it fills. The bar keeps its authored colour: recolouring it per tier was tried and
	-- rejected.
	local filler = bar:FindFirstChild("Filler")
	if filler and filler:IsA("GuiObject") then
		UIAnim.fillBar(filler, alpha, instant)
		barSeated = true
	end
	ShadowText.set(
		bar:FindFirstChild("Amount"),
		if ahead then `{Format.comma(have)} / {Format.comma(ahead.min)}` else "MAX RANK"
	)
end

-- LEADERBOARD ────────────────────────────────────────────────────────────────

-- The podium palette, taken from the world stat board's authored art (the 1st/2nd/3rd gradients on
-- StarterGui.Lobby.LeaderboardDisplay) so the two boards read as one game. The ranked Slot ships no
-- tier art of its own, so the ramps are named here, one per element role. Third place has no rim ramp
-- on the stat board either — its fill and its number carry the bronze.
local PODIUM = 3
local TIER_GRADIENT = "Tier"

local function ramp(...: { number }): ColorSequence
	local keys: { ColorSequenceKeypoint } = {}
	for _, k in { ... } do
		table.insert(keys, ColorSequenceKeypoint.new(k[1], Color3.fromRGB(k[2], k[3], k[4])))
	end
	return ColorSequence.new(keys)
end

type PodiumLook = { fill: ColorSequence, place: ColorSequence, rim: ColorSequence? }

local PODIUM_LOOKS: { PodiumLook } = {
	{
		fill = ramp({ 0, 1, 0, 11 }, { 0.35, 67, 42, 0 }, { 1, 164, 112, 0 }),
		place = ramp({ 0, 255, 255, 153 }, { 1, 255, 140, 0 }),
		rim = ramp({ 0, 255, 230, 70 }, { 1, 255, 34, 0 }),
	},
	{
		fill = ramp({ 0, 1, 0, 11 }, { 1, 24, 41, 65 }),
		place = ramp({ 0, 242, 245, 247 }, { 1, 146, 176, 189 }),
		rim = ramp({ 0, 242, 242, 242 }, { 1, 158, 170, 199 }),
	},
	{
		fill = ramp({ 0, 1, 0, 11 }, { 1, 76, 39, 0 }),
		place = ramp({ 0, 216, 185, 166 }, { 1, 195, 108, 41 }),
	},
}

-- A full-width row swelling reads as the list lurching, so it lights instead of moving.
local ROW_HOVER_LIFT = 0.22
local ROW_PRESS_LIFT = 0.4
local ROW_HOVER_STROKE = 0

-- The window shows a handful of the season's top hundred, so the list is VIRTUAL: a pool of cards is
-- moved to wherever the scroll is instead of a hundred being cloned and laid out. Cards are kept live
-- either side of the window, plus a floor so a flick lands on something already painted.
local BUFFER = 5
local MIN_LIVE = 14

type Badge = { title: Instance?, icon: ImageLabel?, rank: boolean }

-- Everything a repaint writes, resolved ONCE per cloned card, plus what the card is already showing:
-- most repaints hand a slot the same strings back, and those writes are the repaint.
type RowCache = {
	place: Instance?,
	avatar: ImageLabel?,
	levelHolder: GuiObject?,
	level: Instance?,
	display: Instance?,
	username: Instance?,
	badges: { Badge },
	-- The podium ramps this card was born wearing; `rest` is kept so hover can lift them and put them
	-- back. Empty on a pooled card, which lights through its fill instead.
	tint: { { grad: UIGradient, rest: ColorSequence } },
	fill: Frame?,
	fillRest: Color3,
	stroke: UIStroke?,
	strokeRest: number,
	values: { [string]: string },
	avatarId: number?,
	tierId: string?,
}

type BoardSlot = { row: ImageButton, cache: RowCache, index: number?, gen: number? }

local boardPodium: { [number]: BoardSlot } = {}
local boardPool: { BoardSlot } = {}
local boardByIndex: { [number]: BoardSlot } = {}
local boardEntries: { any } = {}
local boardDataGen = 0
local boardGap = UDim.new()
local boardTail = UDim.new()
local boardRowPx, boardStepPx = 0, 0

-- Hover is kept as state rather than as an edge: a card recycled under a still cursor is hovered with
-- no MouseEnter to say so, and hidden under one with no MouseLeave.
local hoverPose: { [ImageButton]: (boolean) -> () } = {}
local hovering: { [ImageButton]: boolean? } = {}

local function setHover(hit: ImageButton, on: boolean)
	local pose = hoverPose[hit]
	if not pose or (hovering[hit] ~= nil) == on then
		return
	end
	hovering[hit] = if on then true else nil
	pose(on)
end

local function releaseHover()
	for hit in hovering do
		setHover(hit, false)
	end
end

local function reacquireHover()
	for hit in hoverPose do
		local state = hit.GuiState
		setHover(hit, state == Enum.GuiState.Hover or state == Enum.GuiState.Press)
	end
end

local function liftSequence(seq: ColorSequence, alpha: number): ColorSequence
	local keys: { ColorSequenceKeypoint } = {}
	for _, kp in seq.Keypoints do
		table.insert(keys, ColorSequenceKeypoint.new(kp.Time, kp.Value:Lerp(Color3.new(1, 1, 1), alpha)))
	end
	return ColorSequence.new(keys)
end

local function setRowPose(cache: RowCache, pose: string)
	local lift = if pose == "press" then ROW_PRESS_LIFT elseif pose == "hover" then ROW_HOVER_LIFT else 0
	for _, set in cache.tint do
		set.grad.Color = if lift > 0 then liftSequence(set.rest, lift) else set.rest
	end
	if cache.fill then
		cache.fill.BackgroundColor3 = cache.fillRest:Lerp(Color3.new(1, 1, 1), lift)
	end
	if cache.stroke then
		cache.stroke.Transparency = if lift > 0 then ROW_HOVER_STROKE else cache.strokeRest
	end
end

local function tierGradient(parent: Instance, color: ColorSequence)
	local grad = Instance.new("UIGradient")
	grad.Name = TIER_GRADIENT
	grad.Rotation = 90
	grad.Color = color
	grad.Parent = parent
end

-- Baked in at clone time, never at paint time: a card's tier is decided by which pool it belongs to,
-- and a rank never crosses that boundary — 2nd place is 2nd place wherever the list is scrolled.
local function applyPodium(row: ImageButton, rank: number)
	local look = PODIUM_LOOKS[rank]
	local found = row:FindFirstChild("Background")
	if not (look and found and found:IsA("Frame")) then
		return
	end
	local card = look :: PodiumLook
	local bg = found :: Frame
	-- The ramp is the colour: the authored grey underneath would tint every stop of it.
	bg.BackgroundColor3 = Color3.new(1, 1, 1)
	tierGradient(bg, card.fill)

	local outlines = bg:FindFirstChild("Outlines")
	local outer = outlines and outlines:FindFirstChild("Outer")
	local rim = card.rim
	if rim and outer and outer:IsA("UIStroke") then
		local stroke = outer :: UIStroke
		stroke.Transparency = 0
		tierGradient(stroke, rim)
	end

	local holder = row:FindFirstChild("PlayerHolder")
	local place = holder and holder:FindFirstChild("Place")
	if place then
		tierGradient(place, card.place)
	end
end

-- The rank badge wears art this file PAINTS (the tier sheet, or the fallback badge); the trophy badge
-- wears whatever trophy the art shipped with. Asking about the RANK's art is therefore the way round
-- that survives a re-arted trophy.
local function isRankBadge(icon: ImageLabel?): boolean
	return icon ~= nil and (icon.Image == RankConfig.Art.TierIcon or icon.Image == RankConfig.Art.Sheet)
end

local function cacheOf(row: ImageButton): RowCache
	local holder = row:FindFirstChild("PlayerHolder")
	local names = row:FindFirstChild("NamesHolder")
	local bg = row:FindFirstChild("Background")
	local outlines = bg and bg:FindFirstChild("Outlines")
	local outer = outlines and outlines:FindFirstChild("Outer")
	local levelHolder = holder and holder:FindFirstChild("Level")

	-- Two badges share the name: the trophy count and the rank. The authored `Badge` attribute
	-- ("Trophies" / "Rank") says which is which. The icon test below is only the fallback for a row
	-- authored before that attribute: re-arting the trophy in Studio makes both badges read as the
	-- rank, and the trophy count silently stops being drawn at all.
	local badges: { Badge } = {}
	for _, child in row:GetChildren() do
		if child.Name == "Next" then
			local icon = image(child, "Icon")
			local tag = child:GetAttribute("Badge")
			table.insert(badges, {
				title = child:FindFirstChild("Title"),
				icon = icon,
				rank = if type(tag) == "string" then tag == "Rank" else isRankBadge(icon),
			})
		end
	end

	local tint: { { grad: UIGradient, rest: ColorSequence } } = {}
	for _, d in row:GetDescendants() do
		if d:IsA("UIGradient") and d.Name == TIER_GRADIENT then
			table.insert(tint, { grad = d :: UIGradient, rest = (d :: UIGradient).Color })
		end
	end

	local cache: RowCache = {
		place = holder and holder:FindFirstChild("Place"),
		avatar = if holder then image(holder, "Avatar") else nil,
		levelHolder = if levelHolder and levelHolder:IsA("GuiObject") then levelHolder :: GuiObject else nil,
		level = if levelHolder then label(levelHolder, "Level") else nil,
		display = names and names:FindFirstChild("DisplayName"),
		username = names and names:FindFirstChild("Username"),
		badges = badges,
		tint = tint,
		fill = if bg and bg:IsA("Frame") then bg :: Frame else nil,
		fillRest = if bg and bg:IsA("Frame") then (bg :: Frame).BackgroundColor3 else Color3.new(1, 1, 1),
		stroke = if outer and outer:IsA("UIStroke") then outer :: UIStroke else nil,
		strokeRest = if outer and outer:IsA("UIStroke") then (outer :: UIStroke).Transparency else 1,
		values = {},
	}
	ShadowText.pin(row)
	DisplayName.fit(cache.display)
	DisplayName.fit(cache.username)
	return cache
end

-- Identity is read off the row's attributes at press time, not captured here: a card is reused as the
-- list scrolls, so a closure over the entry it was first painted with would open the wrong profile.
local function bindRow(slot: BoardSlot)
	local row, cache = slot.row, slot.cache
	row.AutoButtonColor = false -- the built-in darken fights the hover tint
	local hovered = false
	hoverPose[row] = function(on)
		hovered = on
		setRowPose(cache, if on then "hover" else "rest")
	end
	row.MouseEnter:Connect(function()
		setHover(row, true)
	end)
	row:GetPropertyChangedSignal("GuiState"):Connect(function()
		local state = row.GuiState
		setHover(row, state == Enum.GuiState.Hover or state == Enum.GuiState.Press)
	end)

	local lastFire = 0
	local function openProfile()
		-- Activated and InputEnded can both land for one press; whichever arrives first wins.
		if os.clock() - lastFire < 0.3 then
			return
		end
		lastFire = os.clock()
		local shown = row:GetAttribute("UserId")
		if typeof(shown) ~= "number" then
			return
		end
		-- The profile card is an exclusive screen, so this panel is about to close under the cursor
		-- with no MouseLeave to follow.
		releaseHover()
		profileFromBoard = true
		PlayerProfileController.openUserId(
			shown :: number,
			row:GetAttribute("DisplayName") :: string?,
			row:GetAttribute("Username") :: string?
		)
	end

	-- Activated is NOT trusted on its own. The row sits inside a ScrollingFrame, which claims the press
	-- for drag-to-scroll, and a claimed press means Activated may never fire — indistinguishable from a
	-- dead button. InputBegan/Ended still arrive, so the press is taken from whichever path delivers.
	local armed = false
	local function isPress(input: InputObject): boolean
		return input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch
	end
	row.InputBegan:Connect(function(input)
		if isPress(input) then
			armed = true
			setRowPose(cache, "press")
		end
	end)
	row.InputEnded:Connect(function(input)
		if isPress(input) then
			setRowPose(cache, if hovered then "hover" else "rest")
			if armed then
				armed = false
				openProfile()
			end
		end
	end)
	row.MouseLeave:Connect(function()
		armed = false -- dragged off the row: that was a scroll, not a press
		setHover(row, false)
	end)
	row.Activated:Connect(openProfile)
end

local function placeSlot(slot: BoardSlot)
	local rank, template = slot.index, slotTemplate
	if not (rank and template) then
		return
	end
	local x = (template :: ImageButton).Position.X
	local width = (template :: ImageButton).Size.X
	slot.row.Size = UDim2.new(width.Scale, width.Offset, 0, boardRowPx)
	slot.row.Position = UDim2.new(x.Scale, x.Offset, 0, ((rank :: number) - 1) * boardStepPx)
end

local function newSlot(name: string, podiumRank: number?): BoardSlot
	local row = (slotTemplate :: ImageButton):Clone()
	row.Name = name
	row.Visible = false
	if podiumRank then
		applyPodium(row, podiumRank)
	end
	row.Parent = boardList
	local slot: BoardSlot = { row = row, cache = cacheOf(row), index = nil, gen = nil }
	bindRow(slot)
	return slot
end

-- Places 1-3 keep a card each for life. Nothing about a podium card changes when the board refreshes
-- except its text, so it never re-wears a look and never competes for a pooled one.
local function slotFor(rank: number): BoardSlot
	if rank <= PODIUM then
		local held = boardPodium[rank]
		if not held then
			held = newSlot(`Podium{rank}`, rank)
			boardPodium[rank] = held
		end
		return held
	end
	for _, slot in boardPool do
		if not slot.index then
			return slot
		end
	end
	local fresh = newSlot(`Slot{#boardPool + 1}`)
	table.insert(boardPool, fresh)
	return fresh
end

local function eachSlot(fn: (BoardSlot) -> ())
	for _, slot in boardPool do
		fn(slot)
	end
	for _, slot in boardPodium do
		fn(slot)
	end
end

local function releaseSlot(slot: BoardSlot)
	if slot.index then
		boardByIndex[slot.index] = nil
	end
	slot.index = nil
	slot.row.Visible = false
end

local function setValue(cache: RowCache, key: string, node: Instance?, text: string)
	if cache.values[key] == text then
		return
	end
	cache.values[key] = text
	ShadowText.set(node, text)
end

local function paintSlot(slot: BoardSlot, rank: number, entry: any)
	local cache, row = slot.cache, slot.row
	slot.index, slot.gen = rank, boardDataGen
	boardByIndex[rank] = slot
	placeSlot(slot)

	row:SetAttribute("UserId", entry.userId)
	row:SetAttribute("DisplayName", entry.display)
	row:SetAttribute("Username", entry.user)

	setValue(cache, "Place", cache.place, `#{rank}`)
	local userId = tonumber(entry.userId) or 0
	if cache.avatar and cache.avatarId ~= userId then
		cache.avatarId = userId
		cache.avatar.Image = `rbxthumb://type=AvatarHeadShot&id={userId}&w=150&h=150`
	end
	local level = tonumber(entry.level) or 0
	if cache.levelHolder then
		-- The level rides packed inside the board's sorted value, so an old row written before that
		-- existed reads 0. Hidden rather than drawn as "Lv 0", which states something untrue.
		cache.levelHolder.Visible = level > 0
	end
	setValue(cache, "Level", cache.level, Format.comma(level))
	-- Never truncated: a display name is the one string on this row that is the player's own.
	setValue(cache, "Display", cache.display, DisplayName.text(entry.display))
	setValue(cache, "Username", cache.username, if entry.user ~= "" then DisplayName.user(entry.user) else "")
	local trophies = Format.comma(entry.trophies)
	local tier = RankConfig.tierAt(tonumber(entry.trophies) or 0)
	local moved = cache.tierId ~= tier.id
	for i, badge in cache.badges do
		if badge.rank then
			setValue(cache, `Rank{i}`, badge.title, tier.label)
			if badge.icon and moved then
				RankConfig.dressBadge(badge.icon, tier)
			end
		else
			setValue(cache, `Trophies{i}`, badge.title, trophies)
			if badge.icon and badge.icon.Image ~= RankConfig.Art.Trophy then
				badge.icon.Image = RankConfig.Art.Trophy
			end
		end
	end
	cache.tierId = tier.id
	row.Visible = true
end

-- The authored card height and gap, in pixels of the list as it is currently sized. Returns whether
-- anything moved, so a resize can re-place the cards already out.
local function measureBoard(): boolean
	local list, template = boardList, slotTemplate
	if not (list and template) then
		return false
	end
	local window = (list :: ScrollingFrame).AbsoluteWindowSize.Y
	if window <= 0 then
		return false -- never rendered (a disabled screen has no size); the next resize brings it
	end
	local height = (template :: ImageButton).Size.Y
	local rowPx = height.Scale * window + height.Offset
	local stepPx = rowPx + boardGap.Scale * window + boardGap.Offset
	if math.abs(rowPx - boardRowPx) < 0.5 and math.abs(stepPx - boardStepPx) < 0.5 then
		return false
	end
	boardRowPx, boardStepPx = rowPx, stepPx
	return true
end

-- Called by both a new snapshot and a scroll. Idempotent: a card already holding this rank for this
-- snapshot is left alone, so dragging the list one row repaints the one card that rolled over.
local function layoutBoard()
	local list = boardList
	if not list then
		return
	end
	local resized = measureBoard()
	if boardStepPx <= 0 then
		return
	end
	local n = #boardEntries
	local window = list.AbsoluteWindowSize.Y
	local tail = boardTail.Scale * window + boardTail.Offset
	-- Auto canvas measures the CHILDREN, and the children are now a dozen recycled cards rather than
	-- the whole table: the height has to be arithmetic or the bar would only know the visible window.
	list.CanvasSize = UDim2.fromOffset(0, math.max(0, n * boardStepPx - (boardStepPx - boardRowPx) + tail))
	if n == 0 then
		eachSlot(releaseSlot)
		return
	end
	if resized then
		eachSlot(placeSlot)
	end

	local perWindow = math.ceil(window / boardStepPx)
	local top = math.floor(list.CanvasPosition.Y / boardStepPx) + 1
	local first = math.clamp(top - BUFFER, 1, n)
	local live = math.max(perWindow + BUFFER * 2, MIN_LIVE)
	local last = math.min(n, first + live - 1)

	eachSlot(function(slot)
		local i = slot.index
		if i and (i < first or i > last or slot.gen ~= boardDataGen) then
			releaseSlot(slot)
		end
	end)
	for rank = first, last do
		if not boardByIndex[rank] then
			paintSlot(slotFor(rank), rank, boardEntries[rank])
		end
	end
end

local function paintBoard(rows: { any })
	boardEntries = rows
	boardDataGen += 1
	releaseHover()
	layoutBoard()
	reacquireHover() -- the card under the cursor is back; nothing moved, so no edge event will say so
end

local function setStatus(text: string?)
	local status = boardStatus
	if not status then
		return
	end
	status.Visible = text ~= nil
	if text then
		ShadowText.set(status, text)
	end
end

-- The page ships no loading state, so one is cloned off its own heading: the font, colour and stroke
-- come from the art rather than from numbers picked here.
local function buildStatus(board: Frame, list: ScrollingFrame)
	local heading: TextLabel? = nil
	for _, child in board:GetChildren() do
		if child:IsA("TextLabel") and (not heading or #child.Text < #(heading :: TextLabel).Text) then
			heading = child
		end
	end
	local holder = list.Parent
	if not (heading and holder and holder:IsA("GuiObject")) then
		return
	end
	local status = (heading :: TextLabel):Clone()
	status.Name = "Status"
	status.Visible = false
	status.AnchorPoint = Vector2.new(0.5, 0.5)
	status.Position = UDim2.fromScale(0.5, 0.5)
	status.TextXAlignment = Enum.TextXAlignment.Center
	status.TextYAlignment = Enum.TextYAlignment.Center
	status.ZIndex = list.ZIndex + 10
	status.Parent = holder
	boardStatus = status
end

local function refreshBoard(force: boolean?)
	if boardAsking or os.clock() - boardAskedAt < BOARD_MIN_GAP then
		return
	end
	if not force and os.clock() - boardFetchedAt < BOARD_TTL then
		return
	end
	boardAskedAt = os.clock()
	boardGen += 1
	boardTries += 1
	boardAsking = true
	local gen = boardGen
	if #boardEntries == 0 then
		setStatus("Loading...")
	end
	task.spawn(function()
		local ok, snapshot = Network.invoke(BOARD_REMOTE)
		boardAsking = false
		-- A second open inside the first fetch would otherwise paint the older answer over the newer.
		if gen ~= boardGen then
			return
		end
		local warm = ok and type(snapshot) == "table" and snapshot.ready == true
		if not warm then
			if boardTries >= BOARD_MAX_TRIES then
				setStatus(if #boardEntries == 0 then "Leaderboard unavailable" else nil)
				return
			end
			task.delay(BOARD_RETRY, function()
				if open and boardPage and boardPage.Visible then
					refreshBoard(true)
				end
			end)
			return
		end
		boardFetchedAt = os.clock()
		local rows = snapshot.rows or {}
		paintBoard(rows)
		setStatus(if #rows == 0 then "No ranked racers yet" else nil)
	end)
end

-- The UIListLayout goes with the sample cards: a recycled card is out of tree order the moment it is
-- reused, and the layout would re-stack the pool by that order. Gap and canvas height are arithmetic.
local function setupBoard(list: ScrollingFrame)
	local layout = list:FindFirstChildOfClass("UIListLayout")
	if layout then
		boardGap = layout.Padding
		layout:Destroy()
	end
	for _, child in list:GetChildren() do
		if child:IsA("ImageButton") and child.Name == "Slot" then
			if not slotTemplate then
				slotTemplate = child
				-- Lifted OUT of the page, not just hidden. The open fade captures the tree once and
				-- walks every descendant's transparency back up from 1 -- so a card cloned from a
				-- template still inside it is born part-faded, and is not in that captured list to
				-- ever be put back. That is the row of see-through players.
				child.Parent = nil
			else
				child:Destroy()
			end
		elseif child:IsA("Frame") and child.Name == "Padding" then
			-- The spine's tail gap, kept as canvas height so the last card can still be scrolled clear.
			boardTail = child.Size.Y
			child:Destroy()
		end
	end
	list.AutomaticCanvasSize = Enum.AutomaticSize.None
	list.CanvasSize = UDim2.new()
	list:GetPropertyChangedSignal("CanvasPosition"):Connect(layoutBoard)
	list:GetPropertyChangedSignal("AbsoluteWindowSize"):Connect(layoutBoard)
end

-- PAGES ──────────────────────────────────────────────────────────────────────

-- The one button, saying which of its two jobs it is about to do. Anywhere the player can be sent
-- somewhere they have already been it reads Back; only a dead end reads Close.
local function paintCloseLabel()
	local goesBack = origin ~= nil or (innerTrail and boardPage ~= nil and boardPage.Visible)
	ShadowText.set(closeTitle, if goesBack then "Back" else "Close")
end

local function showPage(board: boolean)
	if mainPage then
		mainPage.Visible = not board
	end
	if boardPage then
		boardPage.Visible = board
	end
	if not board then
		innerTrail = false -- walked back to the ladder themselves; that half of the trail is spent
	end
	paintCloseLabel()
	if board then
		releaseHover()
		boardTries = 0
		if boardList then
			-- A page opened fresh starts at #1; the scroll it was left on belongs to the last visit.
			boardList.CanvasPosition = Vector2.zero
		end
		refreshBoard()
		layoutBoard()
		if boardPage then
			UIAnim.riseIn(boardPage, 24)
		end
	elseif mainPage then
		paintLadder()
		-- Deferred: riseIn is about to move the page, and a canvas centred against a position it is
		-- still animating out of lands short by the whole rise.
		task.defer(centreWhenReady)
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
		-- Walking to the board from the ladder is a step Back can undo without leaving the screen.
		innerTrail = toBoard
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
	showPage(openToBoard)
	openToBoard = false
	if closeButton then
		UIAnim.riseIn(closeButton, 24)
	end
end

local function hide()
	if not open then
		return
	end
	open = false
	releaseHover()
	-- Whichever page is up, or a close from the board sinks a frame nobody can see and leaves the board
	-- itself sitting on screen for the quarter second before the ScreenGui goes.
	local page = if boardPage and boardPage.Visible then boardPage else mainPage
	if page then
		UIAnim.sinkOut(page)
	end
	if closeButton then
		UIAnim.sinkOut(closeButton)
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

-- `back` is what this screen's Back button does, for a caller that closed its OWN panel to get here:
-- the player returns to the menu they pressed instead of being dropped in the lobby. Omit it and the
-- button is a plain Close, which is what opening the ladder from the lobby means.
function RankedController.Open(back: (() -> ())?)
	origin = back
	innerTrail = false
	MenuManager.open(MENU_ID)
end

-- Straight to the board, for a caller that asked for the leaderboard rather than the ladder. A flag
-- rather than an argument: MenuManager drives setOpen itself and has nothing to pass through.
--
-- Same trail as Open: `back` is the menu that sent them, and without one Back means this screen's
-- ladder, which is the page the board's own toggle came from.
function RankedController.OpenBoard(back: (() -> ())?)
	openToBoard = true
	origin = back
	innerTrail = back == nil -- no outside trail: the ladder behind the board is the only Back there is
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
	local close = gui:FindFirstChild("CloseButton")
	closeButton = if close and close:IsA("GuiObject") then close :: GuiObject else nil
	closeTitle = if close then close:FindFirstChild("Title") else nil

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

	local boardScroll = View.at(board, "Main/ScrollingFrame", "ScrollingFrame")
	if boardScroll and boardScroll:IsA("ScrollingFrame") then
		boardList = boardScroll
		setupBoard(boardScroll)
		buildStatus(board, boardScroll)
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

	-- X / the close key / pad B all walk the player's own trail backwards. Never on a silent close --
	-- that is a peer swapping this panel out, and refusing it would leave two panels up.
	MenuManager.setCloseGuard(MENU_ID, function(silent: boolean): boolean
		if silent then
			return true
		end
		-- Inside the screen first: the board is a PAGE, so it backs out to the ladder without closing
		-- anything -- but only for a player who reached it from there.
		if boardPage and boardPage.Visible and innerTrail then
			showPage(false)
			return false
		end
		local back = origin
		if not back then
			return true -- nobody sent them here; this really is a close
		end
		origin = nil
		-- ALLOWED to close: the menu they are going back to is a different panel, so this one has to be
		-- down before it comes up. Deferred, or a menu opens inside another's close.
		task.defer(back)
		return true
	end)

	-- Backing out of a profile opened from the board hands the board back rather than the bare lobby.
	-- Gated on `silent`, which is every close the player did NOT ask for -- a peer swapping the card
	-- out, a zone change tearing it down -- and reopening on those puts two panels up at once.
	MenuManager.observe(function(id, isOpen, silent)
		if id ~= PROFILE_MENU or isOpen or not profileFromBoard then
			return
		end
		profileFromBoard = false
		if not silent then
			-- Both halves carried through, or a detour into a profile costs the board its Back: the
			-- trail that led here survives the card, because the card is not where they came from.
			local trail = innerTrail
			RankedController.OpenBoard(origin)
			innerTrail = trail
			paintCloseLabel()
		end
	end)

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
