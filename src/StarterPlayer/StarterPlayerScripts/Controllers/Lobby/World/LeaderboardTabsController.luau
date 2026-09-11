--!strict
--@title: LeaderboardTabsController
--[[@description:
	Paints and drives the world leaderboard board. The art is StarterGui.LeaderboardDisplay, a
	SurfaceGui adorned to Workspace ... Leaderboards.DisplaySurface — so it is per-player and the
	server cannot touch it. LeaderboardService owns the stats and the tab rotation and sends them over
	`LeaderboardState`; everything drawn on the board is drawn here.

	  * Tab -> asks the server to show that stat (LeaderboardService pins it so it can't rotate away
	    under you).
	  * Row -> opens that player's profile card. Leaderboard rows are the GLOBAL top N, so the target
	    is usually in another server; ProfileService reads their saved profile for the card.

	A SurfaceGui adorned to a part still takes input through a raycast at that part, so its buttons are
	inert until the part is queryable — the art ships DisplaySurface non-queryable, so the one line that
	makes any of this work is the CanQuery WorldPanelInput takes over (same trick as AbilityShopDisplay).

	The board STREAMS and the GUI can be rebuilt on respawn, so both halves are re-acquired rather than
	resolved once. Client-only; no board in this place = a state that never arrives. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UiSound = require(Controllers:WaitForChild("Shared"):WaitForChild("UiSound"))
local WorldPanelInput = require(Controllers:WaitForChild("Shared"):WaitForChild("WorldPanelInput"))
local Transitions = require(Controllers:WaitForChild("Shared"):WaitForChild("Transitions"))
local PlayerProfileController =
	require(Controllers:WaitForChild("Lobby"):WaitForChild("Panels"):WaitForChild("PlayerProfileController"))
local Network = require(ReplicatedStorage.Scripts.Network)
local DisplayName = require(ReplicatedStorage.Scripts.DisplayName)
local Config = require(ReplicatedStorage.Config.LeaderboardConfig)

local LeaderboardTabsController = {}

local player = Players.LocalPlayer

local GUI_NAME = "LeaderboardDisplay"

-- Selection is the GREEN RIM, and the green is the designer's: Tab1's UIStroke ships a solid green
-- UIGradient and the other three ship none, so the art's "selected" look was authored once as a sample
-- and left switched on — Tab1 read as picked whatever stat was actually live. Cloning that gradient
-- onto the other rims and enabling exactly one is the two-state-authored-art rule: ship both looks,
-- enable one. Nothing here invents a colour.
local TAB_SELECT_STROKE_TRANSPARENCY = 0 -- the rim rests at 0.5; the picked tab's is solid
-- Hover needs a cue of its own on the rim. The scale UIAnim gives it is real but unreadable on a flat
-- dark tab against a dark board — you could only ever SEE a hover on the tab whose rim was already
-- bright, which reads as "only one tab responds". Half way to selected: clearly live, clearly not picked.
local TAB_HOVER_STROKE_TRANSPARENCY = 0.15
local TAB_ICON_DIM = 0.25

local TAB_HOVER = 1.14

-- How far a hovered / pressed row is lifted towards white, and where its rim goes. The card is a
-- WHITE frame under a near-black tier gradient, so what you actually see is the gradient — tinting
-- BackgroundColor3 multiplies into that and changes nothing (the same trap the settings pills hit).
-- The gradient and the UIStroke are the two channels with somewhere to travel.
local ROW_HOVER_LIFT = 0.22
local ROW_PRESS_LIFT = 0.40
local ROW_HOVER_STROKE = 0.3 -- the rim rests at ~0.89 transparent; bring it in to frame the card

type Row = { userId: number, display: string, user: string, text: string }
type State = { tab: number, loading: boolean, rev: number?, rows: { Row } }

local state: State? = nil
local shown = false -- lobby-side; see the Transitions owner in Start
local dirty = false -- a state landed while hidden, so re-entering has to repaint once

-- `pose(on)` is what wearing the hover looks like for this hit target. Hover is kept as state rather
-- than left to the two edge events, because on this board both edges go missing: MouseLeave is never
-- fired for a button hidden under the cursor (the row list is hidden for the whole of a repaint, and a
-- menu opening drops the surface's input), and MouseEnter only ever fires on mouse MOVEMENT — so a row
-- shown again under a still cursor is hovered with no way to hear about it. The tab rotates every 6s,
-- so that second half is what made hover on the rows read as dying at random.
local hoverPose: { [TextButton]: (boolean) -> () } = {}
local hovering: { [TextButton]: boolean } = {}

local function setHover(hit: TextButton, on: boolean)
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

-- GuiState is the engine's own hit test, so it answers "is the cursor on this right now" without a
-- mouse move — the one question the edge events cannot be asked.
local function reacquireHover()
	for hit in hoverPose do
		if hit.Parent then
			local state = hit.GuiState
			setHover(hit, state == Enum.GuiState.Hover or state == Enum.GuiState.Press)
		else
			hoverPose[hit] = nil
			hovering[hit] = nil
		end
	end
end

local function trackHover(hit: TextButton, pose: (boolean) -> ())
	hoverPose[hit] = pose
	hit.MouseEnter:Connect(function()
		setHover(hit, true)
	end)
	hit.MouseLeave:Connect(function()
		setHover(hit, false)
	end)
	hit:GetPropertyChangedSignal("GuiState"):Connect(function()
		local state = hit.GuiState
		if state == Enum.GuiState.Idle or state == Enum.GuiState.NonInteractable then
			setHover(hit, false)
		elseif state == Enum.GuiState.Hover then
			setHover(hit, true)
		end
	end)
end

-- The authored art has no press targets, so each one gets a transparent button on top. Above
-- everything (the rows carry their own stroke/gradient children) so nothing can eat the press.
local function hitTarget(parent: GuiObject, name: string): TextButton
	local existing = parent:FindFirstChild(name)
	if existing and existing:IsA("TextButton") then
		return existing
	end
	local hit = Instance.new("TextButton")
	hit.Name = name
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.ZIndex = 50
	hit.Active = true
	hit.Parent = parent
	return hit
end

-- ── painting ────────────────────────────────────────────────────────────────
local RANK_TIERS = { "1st", "2nd", "3rd", "4th" }
-- The podium is the reason a card ever had to change its look: places 1-3 wear their own gradient and
-- everything below 4th wears 4th's. Ranks do not move between those groups -- 2nd place is 2nd place
-- wherever the list is scrolled -- so three cards are RESERVED for the podium and the recycled pool
-- below them is born wearing 4th. Three extra frames buys away every tier write at runtime.
local PODIUM = 3
local TIER_GRADIENT = "Tier"
local ORDINALS = { "st", "nd", "rd" }

local function ordinal(n: number): string
	local tens = n % 100
	local suffix = if tens >= 11 and tens <= 13 then "th" else ORDINALS[n % 10] or "th"
	return n .. suffix
end

-- The slot's value label keeps the art's name ("Wins", inside an ImageLabel called "Streak") on every
-- tab; the server's `text` is what it actually reads.
local SLOT_VALUE = "Wins"
local TEXT_FIELDS = { "Place", "Displayname", "Username", SLOT_VALUE }

-- Everything a repaint writes, resolved ONCE per cloned row. The art never moves, so the four
-- recursive name lookups and the full descendant scan a repaint used to do — ten rows at a time,
-- every six seconds, per client — were work with no answer that could change.
type TierLook = { color: ColorSequence, transparency: NumberSequence }

type RowCache = {
	text: { [string]: { TextLabel } },
	-- One gradient per element, wearing the only tier this card will ever wear (see PODIUM). `rest` is
	-- the colour it sits at, kept so hover can lift it and put it back.
	tierSets: { { grad: UIGradient, rest: ColorSequence } },
	stroke: UIStroke?,
	strokeRest: number,
	badge: Instance?,
	pose: string,
	-- What this row is already wearing. A slot keeps its rank for life and most repaints hand it the
	-- same strings back, so the writes are the part worth skipping: 100 rows x 8 labels of unchanged
	-- text is the repaint, not a detail of it.
	values: { [string]: string },
	iconTab: number?,
}

local rowCache: { [Frame]: RowCache } = {}

-- Element path inside a card -> tier -> the look the designer authored for it. Read ONCE from the
-- template and kept here rather than carried by every card: twelve gradients on the art, four looks
-- in this table, and one gradient per element on each of the twenty cards cloned from it.
local tierLooks: { [string]: { [string]: TierLook } } = {}

local function pathOf(root: Instance, node: Instance): string
	local parts: { string } = {}
	local cur: Instance? = node
	while cur and cur ~= root do
		table.insert(parts, 1, cur.Name)
		cur = cur.Parent
	end
	return table.concat(parts, ".")
end

-- The template ships four gradients per element, one per podium tier, eleven of the twelve switched
-- off. Read them out, delete the spares, and every clone taken afterwards is born light.
local function prepareTemplate(template: Frame)
	table.clear(tierLooks)
	local byParent: { [Instance]: { [string]: UIGradient } } = {}
	for _, d in template:GetDescendants() do
		if d:IsA("UIGradient") and table.find(RANK_TIERS, d.Name) then
			local set = byParent[d.Parent] or {}
			byParent[d.Parent] = set
			set[d.Name] = d :: UIGradient
		end
	end
	for parent, set in byParent do
		local keep: UIGradient? = nil
		local looks: { [string]: TierLook } = {}
		for _, tier in RANK_TIERS do
			local g = set[tier]
			if g then
				looks[tier] = { color = g.Color, transparency = g.Transparency }
				if keep then
					g:Destroy()
				else
					keep = g
				end
			end
		end
		if keep then
			local grad = keep :: UIGradient
			-- Renamed off the tier it was authored as: a gradient still called "1st" while painting a
			-- 40th place is a trap for the next reader.
			grad.Name = TIER_GRADIENT
			grad.Enabled = true
			tierLooks[pathOf(template, parent)] = looks
		end
	end
end

-- Baked in at clone time, never at paint time: a card's tier is decided by which pool it belongs to.
local function applyTier(row: Frame, tier: string)
	for _, d in row:GetDescendants() do
		if d:IsA("UIGradient") and d.Name == TIER_GRADIENT then
			local look = (tierLooks[pathOf(row, d.Parent)] or {})[tier]
			if look then
				d.Color = look.color
				d.Transparency = look.transparency
			end
		end
	end
end

local function cacheOf(row: Frame): RowCache
	local cached = rowCache[row]
	if cached then
		return cached
	end
	-- The authored art draws every string twice: a "<name>[Shadow]" label with a "<name>[Text]" copy
	-- stacked on it. Both need the same string or the shadow shows through as the old sample text.
	local text: { [string]: { TextLabel } } = {}
	for _, name in TEXT_FIELDS do
		local shadow = row:FindFirstChild(name .. "[Shadow]", true)
		if shadow and shadow:IsA("TextLabel") then
			local labels = { shadow }
			for _, d in shadow:GetDescendants() do
				if d:IsA("TextLabel") then
					table.insert(labels, d)
				end
			end
			text[name] = labels
		end
	end
	DisplayName.fit(text.Displayname and text.Displayname[1])
	DisplayName.fit(text.Username and text.Username[1])
	local tierSets: { { grad: UIGradient, rest: ColorSequence } } = {}
	for _, d in row:GetDescendants() do
		if d:IsA("UIGradient") and d.Name == TIER_GRADIENT then
			table.insert(tierSets, { grad = d :: UIGradient, rest = (d :: UIGradient).Color })
		end
	end
	local stroke = row:FindFirstChildOfClass("UIStroke")
	-- The badge is found through the value label it holds rather than by its own name: that name is the
	-- stat the art happened to ship with, and the flame stayed on the badge through Time Played, Most
	-- Wins and Highest Level alike.
	local value = text[SLOT_VALUE] and text[SLOT_VALUE][1]
	local built: RowCache = {
		text = text,
		values = {},
		tierSets = tierSets,
		stroke = stroke,
		strokeRest = if stroke then stroke.Transparency else 1,
		badge = value and value.Parent,
		pose = "rest",
	}
	rowCache[row] = built
	return built
end

local function setStacked(cache: RowCache, name: string, text: string)
	if cache.values[name] == text then
		return
	end
	cache.values[name] = text
	for _, l in cache.text[name] or {} do
		l.Text = text
	end
end

local function liftSequence(seq: ColorSequence, alpha: number): ColorSequence
	local keys = {}
	for _, kp in seq.Keypoints do
		table.insert(keys, ColorSequenceKeypoint.new(kp.Time, kp.Value:Lerp(Color3.new(1, 1, 1), alpha)))
	end
	return ColorSequence.new(keys)
end

-- A full-width row swelling like a tab reads as the list lurching, so it lights instead of moving.
-- The lift is applied to the tier this card is currently wearing, so a card that changes rank while
-- hovered cannot keep the old tier's colour.
local function setRowPose(cache: RowCache, pose: string)
	cache.pose = pose
	local lift = if pose == "press" then ROW_PRESS_LIFT elseif pose == "hover" then ROW_HOVER_LIFT else 0
	for _, set in cache.tierSets do
		set.grad.Color = if lift > 0 then liftSequence(set.rest, lift) else set.rest
	end
	if cache.stroke then
		cache.stroke.Transparency = if lift > 0 then ROW_HOVER_STROKE else cache.strokeRest
	end
end

-- An Icon element is authored as either art or an emoji, per tab, and the two are mid-migration —
-- so paint by what the element IS rather than by what the board has. Transparency likewise: an
-- ImageLabel ignores TextTransparency, which is what dimmed the inactive tabs.
local function paintIcon(icon: Instance?, board, transparency: number?)
	if icon and icon:IsA("ImageLabel") then
		if board.iconImage then
			icon.Image = board.iconImage
		end
		icon.ImageTransparency = transparency or 0
	elseif icon and icon:IsA("TextLabel") then
		icon.Text = board.icon
		icon.TextTransparency = transparency or 0
	end
end

-- ── the bound board ─────────────────────────────────────────────────────────
type TabRef = {
	frame: GuiObject,
	stroke: UIStroke?,
	selected: UIGradient?,
	strokeRest: number,
	icon: Instance?,
	hovered: boolean,
}

type Slot = { frame: Frame, cache: RowCache, index: number?, key: string? }

type Refs = {
	gui: SurfaceGui,
	list: ScrollingFrame,
	template: Frame,
	-- The recycled window. The card metrics are the AUTHORED ones (a scale of the board) resolved into
	-- pixels: a child's scale inside a ScrollingFrame is relative to the CANVAS, not to the window, so
	-- a canvas made tall enough to hold a hundred cards would stretch every card with it. Pixels are
	-- the only unit that survives that, and they are recomputed whenever the board resizes.
	pool: { Slot },
	podium: { [number]: Slot },
	byIndex: { [number]: Slot },
	rowScale: number,
	rowOffset: number,
	gapScale: number,
	gapOffset: number,
	rowPx: number,
	stepPx: number,
	header: TextLabel?,
	live: GuiObject?,
	loading: GuiObject?,
	tabs: { TabRef? },
}

local refs: Refs? = nil
-- The tab a press just asked for, held until the server answers. A tap used to produce nothing at all
-- until the round trip landed — and nothing ever, if you tapped the tab already showing.
local pendingTab: number? = nil

-- Identity is read off the row's attributes at press time, not captured here: a row is reused across
-- tab switches, so a closure over the entry it was first painted with would open the wrong profile.
local function bindRow(row: Frame)
	local hit = hitTarget(row, "RowHit")
	if hit:GetAttribute("Bound") then
		return
	end
	hit:SetAttribute("Bound", true)
	local cache = cacheOf(row)
	local hovered = false
	trackHover(hit, function(on)
		hovered = on
		setRowPose(cache, if on then "hover" else "rest")
	end)

	local lastFire = 0
	local function openProfile()
		-- Activated and InputEnded can both land for one press; whichever arrives first wins.
		if os.clock() - lastFire < 0.3 or WorldPanelInput.blocked() then
			return
		end
		lastFire = os.clock()
		local shown = row:GetAttribute("UserId")
		if typeof(shown) ~= "number" then
			return
		end
		UiSound.play(UiSound.OPEN, 0.5)
		PlayerProfileController.openUserId(
			shown :: number,
			row:GetAttribute("DisplayName") :: string?,
			row:GetAttribute("Username") :: string?
		)
	end

	-- Activated is NOT trusted on its own for a row. Unlike the tabs (which work), rows sit inside a
	-- ScrollingFrame with Active = true — it claims the press for drag-to-scroll, and a claimed press
	-- means Activated may never fire, which is indistinguishable from a dead button. InputBegan/Ended
	-- on the overlay still arrive whenever the press reached it at all, so the press is taken from
	-- whichever path delivers.
	local armed = false
	local function isPress(input: InputObject): boolean
		return input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch
	end
	hit.InputBegan:Connect(function(input)
		if isPress(input) then
			armed = true
			setRowPose(cache, "press")
		end
	end)
	hit.InputEnded:Connect(function(input)
		if isPress(input) then
			setRowPose(cache, if hovered then "hover" else "rest")
			if armed then
				armed = false
				openProfile()
			end
		end
	end)
	hit.MouseLeave:Connect(function()
		armed = false -- dragged off the row: that was a scroll, not a press
	end)
	hit.Activated:Connect(openProfile)
end

-- The board asks for the global TOP 100 and its window shows five of them. Cloning a hundred cards to
-- scroll past ninety-five is the whole cost, so the list is VIRTUAL: a pool of a dozen cards is moved
-- to wherever the scroll is and repainted, and the canvas is sized by arithmetic instead of by the
-- rows existing. Nothing below is per-entry work any more -- it is per-visible-card.
-- Cards kept live either side of the window, plus a floor on how many the pool holds at all. The
-- window itself only fits five, but five is a pool that runs dry the moment someone flicks the list:
-- ~20 live cards means a fast scroll lands on something already painted, and 20 frames is nothing
-- next to the hundred the board used to build.
local BUFFER = 7
local MIN_LIVE = 20

-- The authored card height and gap, in pixels of the board as it is currently sized. Returns whether
-- anything moved, so a resize can re-place the cards that are already out.
local function measure(r: Refs): boolean
	local windowY = r.list.AbsoluteSize.Y
	if windowY <= 0 then
		return false -- never rendered (a disabled SurfaceGui has no size); the next resize brings it
	end
	local rowPx = r.rowScale * windowY + r.rowOffset
	local stepPx = rowPx + r.gapScale * windowY + r.gapOffset
	if math.abs(rowPx - r.rowPx) < 0.5 and math.abs(stepPx - r.stepPx) < 0.5 then
		return false
	end
	r.rowPx, r.stepPx = rowPx, stepPx
	return true
end

local function placeSlot(r: Refs, slot: Slot)
	local rank = slot.index
	if not rank then
		return
	end
	local x = r.template.Position.X
	slot.frame.Size = UDim2.new(r.template.Size.X.Scale, r.template.Size.X.Offset, 0, r.rowPx)
	slot.frame.Position = UDim2.new(x.Scale, x.Offset, 0, (rank - 1) * r.stepPx)
end

local function newSlot(r: Refs, name: string, tier: string): Slot
	local existing = r.list:FindFirstChild(name)
	local frame: Frame
	if existing and existing:IsA("Frame") then
		frame = existing :: Frame
	else
		frame = r.template:Clone()
		frame.Name = name
		applyTier(frame, tier)
		frame.Parent = r.list
	end
	frame.Visible = false
	local slot: Slot = { frame = frame, cache = cacheOf(frame), index = nil, key = nil }
	bindRow(frame)
	return slot
end

-- Places 1-3 have a card each, for life. Nothing about a podium card changes when the tab does except
-- its text, so it never re-wears a look and never competes for a pooled one.
local function podiumSlot(r: Refs, rank: number): Slot
	local slot = r.podium[rank]
	if not slot then
		slot = newSlot(r, "Podium" .. rank, RANK_TIERS[rank])
		r.podium[rank] = slot
	end
	return slot
end

-- Everything below the podium wears 4th's look, so a recycled card never needs repainting beyond its
-- text: that is the whole reason the tier flip is gone.
local function freeSlot(r: Refs): Slot
	for _, slot in r.pool do
		if not slot.index then
			return slot
		end
	end
	local slot = newSlot(r, "Slot" .. (#r.pool + 1), RANK_TIERS[#RANK_TIERS])
	table.insert(r.pool, slot)
	return slot
end

local function slotFor(r: Refs, rank: number): Slot
	return if rank <= PODIUM then podiumSlot(r, rank) else freeSlot(r)
end

local function releaseSlot(r: Refs, slot: Slot)
	if slot.index then
		r.byIndex[slot.index] = nil
	end
	slot.index = nil
	slot.frame.Visible = false
end

-- Both halves, wherever a loop has to touch every live card.
local function eachSlot(r: Refs, fn: (Slot) -> ())
	for _, slot in r.pool do
		fn(slot)
	end
	for _, slot in r.podium do
		fn(slot)
	end
end

local function clearSlots(r: Refs)
	eachSlot(r, function(slot)
		releaseSlot(r, slot)
	end)
end

-- The sample rows the place file ships, and any card from the pre-pool build. Bind time only.
local function pruneRows(r: Refs)
	for _, c in r.list:GetChildren() do
		if c:IsA("Frame") and c ~= r.template and c.Name:match("^Row%d+$") then
			rowCache[c] = nil
			c:Destroy()
		end
	end
end

local paintTabs: () -> ()

-- tab + the server's row revision: what the cards on screen are currently showing.
local shownKey: string? = nil

local function paintSlot(r: Refs, board: any, tab: number, key: string, slot: Slot, rank: number, entry: Row)
	local cache = slot.cache
	local frame = slot.frame
	slot.index = rank
	slot.key = key
	r.byIndex[rank] = slot
	-- Geometry is arithmetic rather than a layout: the cards are out of tree order the moment one is
	-- recycled, and a UIListLayout would re-stack the pool by that order every time.
	placeSlot(r, slot)
	frame:SetAttribute("UserId", entry.userId)
	frame:SetAttribute("DisplayName", entry.display)
	frame:SetAttribute("Username", entry.user)
	setStacked(cache, "Place", ordinal(rank))
	setStacked(cache, "Displayname", DisplayName.text(entry.display))
	setStacked(cache, "Username", DisplayName.user(entry.user))
	setStacked(cache, SLOT_VALUE, entry.text)
	if cache.iconTab ~= tab then
		cache.iconTab = tab
		paintIcon(cache.badge, board)
	end
	frame.Visible = true
end

-- Called by both a new state and a scroll. Idempotent: a card already holding this rank for this
-- revision is left alone, so dragging the list one row only ever repaints the one card that rolled
-- over from the far end.
local function layoutWindow()
	local r, s = refs, state
	if not (r and s) or s.loading then
		return
	end
	local board = Config.Boards[s.tab]
	if not board then
		return
	end
	local rows = s.rows
	local n = #rows
	local key = `{s.tab}/{s.rev or 0}`

	local resized = measure(r)
	local step = r.stepPx
	r.list.CanvasSize = UDim2.new(0, 0, 0, math.max(0, n * step - (step - r.rowPx)))
	if n == 0 then
		clearSlots(r)
		r.list.Visible = false
		return
	end
	if resized then
		eachSlot(r, function(slot)
			placeSlot(r, slot)
		end)
	end

	local perWindow = if step > 0 then math.ceil(r.list.AbsoluteSize.Y / step) else 1
	local top = if step > 0 then math.floor(r.list.CanvasPosition.Y / step) + 1 else 1
	local first = math.clamp(top - BUFFER, 1, n)
	local live = math.max(perWindow + BUFFER * 2, MIN_LIVE)
	local last = math.min(n, first + live - 1)

	eachSlot(r, function(slot)
		local i = slot.index
		if i and (i < first or i > last or slot.key ~= key) then
			releaseSlot(r, slot)
		end
	end)
	for rank = first, last do
		if not r.byIndex[rank] then
			paintSlot(r, board, s.tab, key, slotFor(r, rank), rank, rows[rank])
		end
	end
	r.list.Visible = true
end

local function paint()
	local r, s = refs, state
	if not (r and s) then
		return
	end
	-- Hidden boards are not painted, only remembered. The tab rotates every 6s whether or not anyone
	-- is standing at the board, and repainting a disabled SurfaceGui is ten cards of writes for pixels
	-- that never render.
	if not shown then
		dirty = true
		return
	end
	dirty = false
	local board = Config.Boards[s.tab]
	if not board then
		return
	end

	if r.header then
		r.header.Text = if s.loading then "Loading…" else board.title
	end
	if r.live then
		r.live.Visible = not s.loading
	end
	if r.loading then
		r.loading.Visible = s.loading
	end

	if s.loading then
		releaseHover() -- a card hidden under the cursor never sends MouseLeave
		clearSlots(r)
		shownKey = nil
		r.list.Visible = false
		paintTabs()
		return
	end

	-- A NEW tab starts at its own first place. Keyed on the content rather than on "a state arrived":
	-- the rotation re-sends the tab it is already showing every six seconds, and snapping the canvas
	-- back on each of those would drag the list out from under anyone reading it.
	local key = `{s.tab}/{s.rev or 0}`
	if key ~= shownKey then
		shownKey = key
		r.list.CanvasPosition = Vector2.zero
	end
	releaseHover()
	layoutWindow()
	paintTabs()
	reacquireHover() -- the card the cursor is on is back; nothing moved, so no edge event will say so
end

-- The rim moves, the tabs stay put. `sel` is the pending pick while one is in flight, so a press reads
-- instantly instead of waiting on the server (and reads at all when you re-tap the tab already shown).
function paintTabs()
	local r, s = refs, state
	if not r then
		return
	end
	local sel = pendingTab or (s and s.tab) or 1
	for i, tab in r.tabs do
		if tab then
			local active = i == sel
			if tab.selected then
				tab.selected.Enabled = active
			end
			if tab.stroke then
				tab.stroke.Transparency = if active
					then TAB_SELECT_STROKE_TRANSPARENCY
					elseif tab.hovered then TAB_HOVER_STROKE_TRANSPARENCY
					else tab.strokeRest
			end
			paintIcon(tab.icon, Config.Boards[i], if active or tab.hovered then 0 else TAB_ICON_DIM)
		end
	end
end

-- Tapping through the tabs sends a state per tap, to everyone lobby-side, and the taps arrive faster
-- than a frame. Only the last one is worth drawing.
local paintQueued = false

local function schedulePaint()
	if paintQueued then
		return
	end
	paintQueued = true
	task.defer(function()
		paintQueued = false
		paint()
	end)
end

-- Enabled is the whole gate: a disabled SurfaceGui neither renders nor takes the raycast, so there is
-- no second switch for input to fall out of step with.
local function applyShown()
	local r = refs
	if not r then
		return
	end
	r.gui.Enabled = shown
	if shown then
		if dirty then
			paint()
		else
			reacquireHover()
		end
	else
		releaseHover() -- a hover under the cursor when the GUI went dark never sends MouseLeave
	end
end

local function bindTab(tab: GuiObject, index: number)
	local hit = hitTarget(tab, "TabHit")
	-- A rebind can hit the SAME GUI (only the streamed part was lost), and binding is not idempotent —
	-- each pass would add its own press, so one tap would fire the remote twice.
	if hit:GetAttribute("Bound") then
		return
	end
	hit:SetAttribute("Bound", true)
	UIAnim.bindButton(hit, { hover = TAB_HOVER, target = tab })
	trackHover(hit, function(on)
		if not on then
			UIAnim.scaleTo(tab, 1)
		end
		local entry = refs and refs.tabs[index]
		if entry then
			entry.hovered = on
			paintTabs()
		end
	end)
	hit.Activated:Connect(function()
		-- Belt and braces with the CanQuery drop: a press already in flight when a menu opened still
		-- lands, and switching the board from behind a menu you can't see it through is nonsense.
		if WorldPanelInput.blocked() then
			return
		end
		UiSound.play(UiSound.OPEN, 0.45)
		pendingTab = index
		paintTabs() -- the rim jumps now; the server's answer confirms or corrects it
		Network:FireServer("LeaderboardTabRequest", index)
	end)
end

-- The GUI and the part it is adorned to arrive independently: the GUI is cloned into PlayerGui at
-- spawn, the part streams in. Both have to be present before there is anything to paint or press.
local SURFACE_NAME = "DisplaySurface"

local folder: Instance? = nil

-- The Leaderboards FOLDER is not a streamed instance, so finding it once answers "does this place have
-- a board" for the whole session; the model and the part inside it stream.
local function boardFolder(): Instance?
	if folder and folder:IsDescendantOf(Workspace) then
		return folder
	end
	local scope: Instance = Workspace:FindFirstChild("Lobby") or Workspace
	folder = scope:FindFirstChild(Config.StatBoardModel, true)
	return folder
end

-- The authored Adornee is worth nothing and must not be trusted: it points at a STREAMED part, so it
-- is already nil for anyone whose client had not received the lobby when StarterGui was copied, and
-- it dies for good the first time the board streams out — the part that comes back is a new instance
-- the copied reference cannot name. The part is found in the world and the Adornee re-pointed instead.
local function boardPart(): BasePart?
	local node = boardFolder()
	-- The folder and the board model inside it carry the same name, so the find lands on either.
	local model = node and (node:FindFirstChild(Config.StatBoardModel) or node)
	local part = model and model:FindFirstChild(SURFACE_NAME)
	return if part and part:IsA("BasePart") then part :: BasePart else nil
end

local function bindBoard(): boolean
	local pg = player:FindFirstChildOfClass("PlayerGui")
	local found = pg and pg:FindFirstChild(GUI_NAME, true)
	local gui = if found and found:IsA("SurfaceGui") then found :: SurfaceGui else nil
	if not gui then
		return false
	end
	local part = boardPart()
	if not part then
		return false
	end
	gui.Adornee = part
	-- A SurfaceGui's clicks are a RAYCAST at its adornee, so a part with CanQuery off renders the board
	-- perfectly and swallows every press. Pinned for the same reason ZOffset is: it is one checkbox in
	-- Studio, it is off by default on a part built to be invisible, and nothing warns you.
	part.CanQuery = true
	-- ZOffset is in STUDS, not ZIndex, and the art shipped with 1000 of it. That renders the board's
	-- plane a thousand studs toward the camera, so its pixels win the depth test against everything in
	-- front of it -- players' overhead nameplates and their chat bubbles included, which is what the
	-- board eating both looked like. Pinned here rather than only in the place file, because a Studio
	-- re-author brings it straight back with nothing to warn you.
	gui.ZOffset = 0
	local holder = gui:FindFirstChild("DisplayHolder")
	local list = holder and holder:FindFirstChild("ScrollingFrame")
	local template = list and list:FindFirstChild("UserSlot")
	if not (list and list:IsA("ScrollingFrame") and template and template:IsA("Frame")) then
		warn("[Leaderboard] LeaderboardDisplay is missing DisplayHolder.ScrollingFrame.UserSlot")
		return false
	end
	-- The template stays parented inside the list it is painted into, so it is the one child that is
	-- never a card. Bar thickness is left exactly as authored (0) — the wheel scrolls without it.
	template.Visible = false
	list.ScrollingEnabled = true

	-- One card plus the authored gap, in the template's own units. The UIListLayout that used to
	-- provide that gap is dropped: a recycled card is out of tree order the moment it is reused, and
	-- a layout would re-stack the pool by that order every frame. Padding and canvas height are the
	-- only two things it was doing, and both are arithmetic here. Client-local, like every other edit
	-- this controller makes to its own copy of the art.
	local layout = list:FindFirstChildOfClass("UIListLayout")
	local gap = if layout then layout.Padding else UDim.new(0, 0)
	if layout then
		layout:Destroy()
	end
	if template.Size.Y.Scale <= 0 and template.Size.Y.Offset <= 0 then
		warn("[Leaderboard] UserSlot has no height; the board cannot lay its cards out")
		return false
	end
	-- Auto canvas measures the CHILDREN, and the children are now a dozen recycled cards rather than
	-- the whole table: the height has to be arithmetic or the scrollbar would only ever know about the
	-- window it can see.
	list.AutomaticCanvasSize = Enum.AutomaticSize.None
	-- Read the podium looks out of the art and strip the spares BEFORE the first clone: prepared once
	-- here rather than repeated on all twenty cards.
	prepareTemplate(template :: Frame)

	local tabsFrame = gui:FindFirstChild("Tabs")
	local frames: { GuiObject? } = {}
	local strokes: { UIStroke? } = {}
	local selectedTemplate: UIGradient? = nil
	for i = 1, #Config.Boards do
		local tab = tabsFrame and tabsFrame:FindFirstChild("Tab" .. i)
		if tab and tab:IsA("GuiObject") then
			frames[i] = tab
			local stroke = tab:FindFirstChildOfClass("UIStroke")
			strokes[i] = stroke
			local grad = stroke and stroke:FindFirstChildOfClass("UIGradient")
			selectedTemplate = selectedTemplate or grad
		end
	end

	local tabs: { TabRef? } = {}
	for i, tab in frames do
		local stroke = strokes[i]
		local selected = stroke and stroke:FindFirstChildOfClass("UIGradient")
		-- Only the sample tab was given the green rim; give the rest a copy of it so the selected look
		-- can actually travel. Cloned, never recoloured — the green stays the designer's.
		if stroke and not selected and selectedTemplate then
			selected = (selectedTemplate :: UIGradient):Clone()
			;(selected :: UIGradient).Parent = stroke
		end
		if selected then
			selected.Enabled = false
		end
		tabs[i] = {
			frame = tab,
			stroke = stroke,
			selected = selected,
			strokeRest = if stroke then stroke.Transparency else 1,
			icon = tab:FindFirstChild("Icon"),
			hovered = false,
		}
		bindTab(tab, i)
	end

	refs = {
		gui = gui :: SurfaceGui,
		list = list :: ScrollingFrame,
		template = template :: Frame,
		pool = {},
		podium = {},
		byIndex = {},
		rowScale = template.Size.Y.Scale,
		rowOffset = template.Size.Y.Offset,
		gapScale = gap.Scale,
		gapOffset = gap.Offset,
		rowPx = 0,
		stepPx = 0,
		header = gui:FindFirstChild("Header") :: TextLabel?,
		live = gui:FindFirstChild("Live") :: GuiObject?,
		loading = gui:FindFirstChild("Loading") :: GuiObject?,
		tabs = tabs,
	}
	-- The place FILE ships whatever sample rows were saved into the art; wipe them so every row on the
	-- board was painted from a state that actually arrived.
	pruneRows(refs :: Refs)

	-- Scrolling is the other half of a virtual list: the pool follows the canvas, and the cards that
	-- rolled off one end are the cards repainted at the other. AbsoluteSize covers the first render
	-- (a SurfaceGui that has never been enabled has no size to measure a window against) and any
	-- later resize.
	local r = refs :: Refs
	local function relayout()
		if shown then
			layoutWindow()
		end
	end
	list:GetPropertyChangedSignal("CanvasPosition"):Connect(relayout)
	list:GetPropertyChangedSignal("AbsoluteSize"):Connect(relayout)
	shownKey = nil

	-- The whole point (see the header): input only exists while the part is queryable. Ownership of
	-- that flag passes to WorldPanelInput, which drops it while a lobby menu is open so the board
	-- can't be hovered or pressed from behind a panel. Local-only either way — the saved place
	-- property is left alone.
	WorldPanelInput.register(part :: BasePart, releaseHover)

	dirty = true
	applyShown() -- paints if we are already lobby-side, leaves it dark and remembered if not
	return true
end

function LeaderboardTabsController:Init() end

local askForState: () -> ()

-- Re-armed rather than resolved once: the board streams (driving far enough away replaces the part),
-- and the GUI is rebuilt on respawn unless ResetOnSpawn is off. Either loss leaves the old refs
-- holding dead instances, so watch both and rebind.
--
-- The poll does NOT run out where there is a board to wait for. The part is streamed and the lobby can
-- arrive at any point in a session (a slow join, a spawn away from the board, a return from a race),
-- so a bounded retry meant one unlucky client sat in front of a dark board until it rejoined — which
-- is exactly what "it doesn't load for some players" was. The bail-out is the FOLDER being absent,
-- which is a place with no board (a match server) rather than a board that has not arrived yet.
local BIND_TRIES = 30
local IDLE_POLL = 2

local function watch()
	task.spawn(function()
		local tries = 0
		while true do
			if bindBoard() then
				local r = refs :: Refs
				local part = r.gui.Adornee :: BasePart
				local conns: { RBXScriptConnection } = {}
				local function lost()
					if r.gui:IsDescendantOf(game) and part:IsDescendantOf(Workspace) then
						return
					end
					for _, c in conns do
						c:Disconnect()
					end
					refs = nil
					watch()
				end
				table.insert(conns, part.AncestryChanged:Connect(lost))
				table.insert(conns, r.gui.AncestryChanged:Connect(lost))
				-- A board that binds after the zone enter has already run missed the only ask there
				-- was; the rotation broadcast would fill it in, but not while the player is standing
				-- at a board reading "Loading…".
				if shown and not state then
					askForState()
				end
				return
			end
			tries += 1
			if tries >= BIND_TRIES and not boardFolder() then
				return
			end
			task.wait(if tries < BIND_TRIES then 1 else IDLE_POLL)
		end
	end)
end

-- The remote only exists once LeaderboardService starts, and resolving one WAITS for it — in a place
-- with no board (a match server) that wait never ends, so both directions stay off the caller.
function askForState()
	task.spawn(function()
		Network:FireServer("LeaderboardStateRequest")
	end)
end

function LeaderboardTabsController:Start()
	task.spawn(function()
		Network.onClient("LeaderboardState", function(incoming)
			if type(incoming) ~= "table" then
				return
			end
			state = incoming :: State
			pendingTab = nil -- the server has spoken; the rim follows it again
			paintTabs() -- the rim is one write, so it never waits on the row pass
			schedulePaint()
		end)
	end)

	-- The board is a hub prop, so it is worth nothing in a race — and the server stops sending to
	-- anyone who isn't lobby-side, which is why re-entering has to ask for the tab it missed.
	Transitions.register("Leaderboard", {
		zones = { Transitions.Zone.Lobby, Transitions.Zone.Queue, Transitions.Zone.Garage },
		enter = function()
			shown = true
			applyShown()
			askForState()
		end,
		exit = function()
			shown = false
			applyShown()
		end,
		audit = function()
			return if refs and refs.gui.Enabled then "board still enabled outside the lobby" else nil
		end,
	})

	watch()
end

return LeaderboardTabsController
