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
type State = { tab: number, loading: boolean, rows: { Row } }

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
type RowCache = {
	text: { [string]: { TextLabel } },
	gradients: { UIGradient },
	gradRest: { [UIGradient]: ColorSequence },
	stroke: UIStroke?,
	strokeRest: number,
	badge: Instance?,
	pose: string,
}

local rowCache: { [Frame]: RowCache } = {}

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
	local gradients: { UIGradient } = {}
	local gradRest: { [UIGradient]: ColorSequence } = {}
	for _, d in row:GetDescendants() do
		if d:IsA("UIGradient") and table.find(RANK_TIERS, d.Name) then
			table.insert(gradients, d)
			gradRest[d] = d.Color
		end
	end
	local stroke = row:FindFirstChildOfClass("UIStroke")
	-- The badge is found through the value label it holds rather than by its own name: that name is the
	-- stat the art happened to ship with, and the flame stayed on the badge through Time Played, Most
	-- Wins and Highest Level alike.
	local value = text[SLOT_VALUE] and text[SLOT_VALUE][1]
	local built: RowCache = {
		text = text,
		gradients = gradients,
		gradRest = gradRest,
		stroke = stroke,
		strokeRest = if stroke then stroke.Transparency else 1,
		badge = value and value.Parent,
		pose = "rest",
	}
	rowCache[row] = built
	return built
end

local function setStacked(cache: RowCache, name: string, text: string)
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
-- Every tier is written, not just the live one: the disabled gradients have to be handed their rest
-- colour back or a card that changes rank while hovered keeps the old tier's lift.
local function setRowPose(cache: RowCache, pose: string)
	cache.pose = pose
	local lift = if pose == "press" then ROW_PRESS_LIFT elseif pose == "hover" then ROW_HOVER_LIFT else 0
	for _, g in cache.gradients do
		local rest = cache.gradRest[g]
		g.Color = if lift > 0 and g.Enabled then liftSequence(rest, lift) else rest
	end
	if cache.stroke then
		cache.stroke.Transparency = if lift > 0 then ROW_HOVER_STROKE else cache.strokeRest
	end
end

-- The slot card, its accent line and its place text each ship one gradient per podium tier, named
-- for it. Leave this row's tier enabled and switch the rest off; past 4th they all wear 4th's.
local function applyRankTier(cache: RowCache, rank: number)
	local tier = RANK_TIERS[math.min(rank, #RANK_TIERS)]
	for _, g in cache.gradients do
		g.Enabled = g.Name == tier
	end
	setRowPose(cache, cache.pose) -- the tier that just came on has to wear whatever pose is live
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

type Refs = {
	gui: SurfaceGui,
	list: ScrollingFrame,
	template: Frame,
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

-- Repaint the row already holding this rank rather than rebuilding it, so a tab switch or a fetch
-- doesn't pull the press target out from under the cursor or snap the scroll back to the top.
local function slotFor(r: Refs, rank: number): Frame
	local existing = r.list:FindFirstChild("Row" .. rank)
	if existing and existing:IsA("Frame") and existing ~= r.template then
		return existing
	end
	local row = r.template:Clone()
	row.Name = "Row" .. rank
	row.Parent = r.list
	return row
end

local function pruneRows(r: Refs, keep: number)
	for _, c in r.list:GetChildren() do
		if c:IsA("Frame") and c ~= r.template then
			local rank = tonumber(c.Name:match("^Row(%d+)$") or "")
			if not rank or rank > keep then
				rowCache[c] = nil
				c:Destroy()
			end
		end
	end
end

local paintTabs: () -> ()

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

	-- Paint with the list hidden and reveal it once every row is final, so a tab swap can never be
	-- seen half applied.
	r.list.Visible = false
	releaseHover() -- a row hidden under the cursor never sends MouseLeave
	if not s.loading then
		for rank, entry in s.rows do
			local row = slotFor(r, rank)
			local cache = cacheOf(row)
			row.LayoutOrder = rank
			row.Visible = true
			row:SetAttribute("UserId", entry.userId)
			row:SetAttribute("DisplayName", entry.display)
			row:SetAttribute("Username", entry.user)
			applyRankTier(cache, rank)
			setStacked(cache, "Place", ordinal(rank))
			setStacked(cache, "Displayname", DisplayName.text(entry.display))
			setStacked(cache, "Username", DisplayName.user(entry.user))
			setStacked(cache, SLOT_VALUE, entry.text)
			paintIcon(cache.badge, board)
			bindRow(row)
		end
	end
	pruneRows(r, if s.loading then 0 else #s.rows)
	r.list.Visible = (not s.loading) and #s.rows > 0
	paintTabs()
	reacquireHover() -- the row the cursor is on is back; nothing moved, so no edge event will say so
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
local function bindBoard(): boolean
	local pg = player:FindFirstChildOfClass("PlayerGui")
	local gui = pg and pg:FindFirstChild(GUI_NAME)
	if not (gui and gui:IsA("SurfaceGui")) then
		return false
	end
	local part = gui.Adornee
	if not (part and part:IsA("BasePart") and part:IsDescendantOf(Workspace)) then
		return false
	end
	local holder = gui:FindFirstChild("DisplayHolder")
	local list = holder and holder:FindFirstChild("ScrollingFrame")
	local template = list and list:FindFirstChild("UserSlot")
	if not (list and list:IsA("ScrollingFrame") and template and template:IsA("Frame")) then
		warn("[Leaderboard] LeaderboardDisplay is missing DisplayHolder.ScrollingFrame.UserSlot")
		return false
	end
	-- The template stays parented inside the list it is painted into, so it is the one child that is
	-- never a row. Bar thickness is left exactly as authored (0) — the wheel scrolls without it.
	template.Visible = false
	list.ScrollingEnabled = true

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
		header = gui:FindFirstChild("Header") :: TextLabel?,
		live = gui:FindFirstChild("Live") :: GuiObject?,
		loading = gui:FindFirstChild("Loading") :: GuiObject?,
		tabs = tabs,
	}
	-- The place FILE ships whatever sample rows were saved into the art; wipe them so every row on the
	-- board was painted from a state that actually arrived.
	pruneRows(refs :: Refs, 0)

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

-- Re-armed rather than resolved once: the board streams (driving far enough away replaces the part),
-- and the GUI is rebuilt on respawn unless ResetOnSpawn is off. Either loss leaves the old refs
-- holding dead instances, so watch both and rebind. Polling only ever runs while nothing is bound, so
-- a place with no leaderboard costs 30 lookups and then nothing.
local function watch()
	task.spawn(function()
		for _ = 1, 30 do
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
				return
			end
			task.wait(1)
		end
	end)
end

-- The remote only exists once LeaderboardService starts, and resolving one WAITS for it — in a place
-- with no board (a match server) that wait never ends, so both directions stay off the caller.
local function askForState()
	task.spawn(function()
		Network:FireServer("LeaderboardStateRequest")
	end)
end

function LeaderboardTabsController:Start()
	task.spawn(function()
		Network.OnClientEvent("LeaderboardState"):Connect(function(incoming)
			if type(incoming) ~= "table" then
				return
			end
			state = incoming :: State
			pendingTab = nil -- the server has spoken; the rim follows it again
			paint()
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
