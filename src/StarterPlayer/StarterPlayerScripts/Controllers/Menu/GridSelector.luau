--!nonstrict
--@title: GridSelector
--@author: Catalinz9
--[[@description:
	Shared driver for the authored selector UI (StarterGui.SelectorUI imported from
	Import1.MapSelector). Turns that one design into a reusable tabbed grid picker so
	map voting, kart selection and ability selection all share the same look.

	ONE shared instance: only one screen is live at a time (Voting -> Selection in the
	round loop), so this is module-level state, not per-caller objects. Each open()
	fully reconfigures it (title, tabs, callbacks, items), so there is no bleed between
	the voting and selection screens.

	Authored template contract (PlayerGui.SelectorUI.Selector):
		Title.Completed                      header text
		Title.LeftFlag / RightFlag           decorative flags
		TopSmallBoxBar.Item1..Item4          up to 4 tabs (each .MainHolder ImageButton)
		BottomBiggerBox                      grid area (we replace its static rows with a
		                                     ScrollingFrame so any item count fits)
		BottomBiggerBox.*.KartTemplate       tile prototype (.MainHolder + .Title)
		BottomBiggerBox.*.Random             "random" tile prototype

	API:
		GridSelector.bind(): boolean         resolve + cache the authored UI (call in :Init)
		GridSelector.open(config)            show & configure; config = {
			title: string,
			tabs: { string }?,               nil/empty hides the tab bar
			onTab: (index) -> ()?,
			onSelect: (id) -> ()?,           fired on tile click
			showRandom: boolean?,
			onRandom: () -> ()?,
		}
		GridSelector.setItems(items)         items = { { id, name, icon?, image?, badge? } }
		GridSelector.setSelected(id?)        highlight one tile (nil clears)
		GridSelector.setBadge(id, text)      per-tile corner text (vote tallies)
		GridSelector.setActiveTab(index)     highlight a tab
		GridSelector.setTimer(text)          top-right countdown text ("" clears)
		GridSelector.close()
		GridSelector.isBound(): boolean
]]

local Players = game:GetService("Players")
local player = Players.LocalPlayer

local GridSelector = {}

-- palette (matches the authored dark/gold theme)
local GOLD = Color3.fromRGB(255, 209, 92)
local IDLE_STROKE = Color3.fromRGB(255, 255, 255)
local TEXT = Color3.fromRGB(245, 247, 255)
local COLS = 5 -- tiles per row in the scrolling grid

-- cached refs to the single authored UI
local gui: ScreenGui? = nil
local root: Frame? = nil
local header: TextLabel? = nil
local tabBar: Instance? = nil
local timerLabel: TextLabel? = nil
local grid: ScrollingFrame? = nil
local gridLayout: UIGridLayout? = nil
local tilePrototype: GuiObject? = nil
local randomPrototype: GuiObject? = nil

-- per-tab refs { holder = ImageButton, label = TextLabel, stroke = UIStroke?, frame = Frame }
local tabs: { { holder: ImageButton, label: TextLabel, stroke: UIStroke?, frame: GuiObject } } = {}

-- live state
local tiles: { [string]: { tile: GuiObject, holder: ImageButton, stroke: UIStroke?, badge: TextLabel } } = {}
local onSelectCb: ((string) -> ())? = nil
local onTabCb: ((number) -> ())? = nil
local onRandomCb: (() -> ())? = nil
local bound = false

-- ── small helpers ─────────────────────────────────────────────────────────────
local function findByPrefix(parent: Instance, prefix: string): Instance?
	for _, c in parent:GetChildren() do
		if c.Name:sub(1, #prefix) == prefix then return c end
	end
	return nil
end

local function strokeOf(holder: Instance): UIStroke?
	-- the authored "selected" stroke (named "OuterStroke" / "OuterStroke(Selected)")
	local s = findByPrefix(holder, "OuterStroke")
	return s and s:IsA("UIStroke") and s or holder:FindFirstChildOfClass("UIStroke")
end

local function paintStroke(s: UIStroke?, selected: boolean)
	if not s then return end
	s.Color = selected and GOLD or IDLE_STROKE
	s.Thickness = selected and 3 or 1
	s.Transparency = selected and 0 or 0.55
end

-- ── one-time bind to the authored design ──────────────────────────────────────
function GridSelector.bind(): boolean
	if bound then return true end
	local pg = player:WaitForChild("PlayerGui")
	gui = pg:WaitForChild("SelectorUI", 10) :: ScreenGui
	if not gui then
		warn("[GridSelector] PlayerGui.SelectorUI missing; selector UIs disabled")
		return false
	end
	root = gui:WaitForChild("Selector", 5) :: Frame
	if not root then
		warn("[GridSelector] SelectorUI.Selector missing; disabled")
		return false
	end

	local title = root:FindFirstChild("Title")
	header = title and title:FindFirstChild("Completed") :: TextLabel

	-- countdown label (authored design has none) — add once, top-right
	timerLabel = root:FindFirstChild("SelectorTimer") :: TextLabel
	if not timerLabel then
		local t = Instance.new("TextLabel")
		t.Name = "SelectorTimer"
		t.BackgroundTransparency = 1
		t.AnchorPoint = Vector2.new(1, 0)
		t.Position = UDim2.new(1, -24, 0, 14)
		t.Size = UDim2.fromOffset(140, 40)
		t.Font = Enum.Font.GothamBlack
		t.TextScaled = false
		t.TextSize = 28
		t.TextXAlignment = Enum.TextXAlignment.Right
		t.TextColor3 = GOLD
		t.ZIndex = 10
		t.Text = ""
		t.Parent = root
		timerLabel = t
	end

	-- tabs
	tabBar = root:FindFirstChild("TopSmallBoxBar")
	tabs = {}
	if tabBar then
		for i = 1, 4 do
			local item = tabBar:FindFirstChild("Item" .. i)
			local holder = item and item:FindFirstChild("MainHolder")
			if item and holder and holder:IsA("ImageButton") then
				local lbl = holder:FindFirstChild("TabLabel") :: TextLabel
				if not lbl then
					lbl = Instance.new("TextLabel")
					lbl.Name = "TabLabel"
					lbl.BackgroundTransparency = 1
					lbl.Size = UDim2.fromScale(1, 1)
					lbl.Font = Enum.Font.GothamBlack
					lbl.TextScaled = true
					lbl.TextColor3 = TEXT
					lbl.ZIndex = 6
					lbl.Text = ""
					local pad = Instance.new("UIPadding")
					pad.PaddingLeft = UDim.new(0.18, 0)
					pad.PaddingRight = UDim.new(0.18, 0)
					pad.PaddingTop = UDim.new(0.28, 0)
					pad.PaddingBottom = UDim.new(0.28, 0)
					pad.Parent = lbl
					lbl.Parent = holder
				end
				local idx = i
				holder.Activated:Connect(function()
					if onTabCb then onTabCb(idx) end
				end)
				table.insert(tabs, { holder = holder, label = lbl, stroke = strokeOf(holder), frame = item })
			end
		end
	end

	-- grid: stash tile prototypes, then replace the static rows with a scrolling grid
	local box = root:FindFirstChild("BottomBiggerBox")
	if box then
		local protoTile = box:FindFirstChild("KartTemplate", true)
		local protoRandom = box:FindFirstChild("Random", true)
		tilePrototype = protoTile and protoTile:Clone()
		randomPrototype = protoRandom and protoRandom:Clone()
		-- hide the authored static rows (kept as layout reference / fallback)
		for _, c in box:GetChildren() do
			if c:IsA("GuiObject") then c.Visible = false end
		end
		local scroll = Instance.new("ScrollingFrame")
		scroll.Name = "Grid"
		scroll.BackgroundTransparency = 1
		scroll.BorderSizePixel = 0
		scroll.Size = UDim2.fromScale(1, 1)
		scroll.Position = UDim2.fromScale(0, 0)
		scroll.ScrollingDirection = Enum.ScrollingDirection.Y
		scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
		scroll.CanvasSize = UDim2.new()
		scroll.ScrollBarThickness = 5
		scroll.ZIndex = 3
		local layout = Instance.new("UIGridLayout")
		layout.SortOrder = Enum.SortOrder.LayoutOrder
		layout.CellPadding = UDim2.fromOffset(10, 10)
		layout.CellSize = UDim2.fromOffset(120, 104)
		layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
		layout.Parent = scroll
		local pad = Instance.new("UIPadding")
		pad.PaddingTop = UDim.new(0, 6)
		pad.Parent = scroll
		scroll.Parent = box
		grid = scroll
		gridLayout = layout
	end

	bound = true
	return true
end

function GridSelector.isBound(): boolean
	return bound
end

-- Size grid cells to fit COLS across the live width (AbsoluteSize valid once shown).
local function fitCells()
	if not (grid and gridLayout) then return end
	local w = grid.AbsoluteSize.X
	if w <= 0 then return end
	local padX = gridLayout.CellPadding.X.Offset
	local cell = math.floor((w - padX * (COLS + 1)) / COLS)
	cell = math.clamp(cell, 64, 200)
	gridLayout.CellSize = UDim2.fromOffset(cell, math.floor(cell * 0.88))
end

-- ── tile construction ─────────────────────────────────────────────────────────
local function decorateTile(tile: GuiObject, item)
	local holder = tile:FindFirstChild("MainHolder") :: ImageButton
	local titleLabel = tile:FindFirstChild("Title") :: TextLabel
	if titleLabel then titleLabel.Text = item.name or item.id end

	-- content sits on TOP of the opaque InnerFrame
	local content = holder:FindFirstChild("Content")
	if not content then
		content = Instance.new("ImageLabel")
		content.Name = "Content"
		content.BackgroundTransparency = 1
		content.AnchorPoint = Vector2.new(0.5, 0.5)
		content.Position = UDim2.fromScale(0.5, 0.5)
		content.Size = UDim2.fromScale(0.72, 0.72)
		content.ScaleType = Enum.ScaleType.Fit
		content.ZIndex = 5
		content.Parent = holder
	end
	;(content :: ImageLabel).Image = item.image or ""

	local emoji = holder:FindFirstChild("Emoji") :: TextLabel
	if not emoji then
		emoji = Instance.new("TextLabel")
		emoji.Name = "Emoji"
		emoji.BackgroundTransparency = 1
		emoji.AnchorPoint = Vector2.new(0.5, 0.5)
		emoji.Position = UDim2.fromScale(0.5, 0.46)
		emoji.Size = UDim2.fromScale(0.7, 0.55)
		emoji.Font = Enum.Font.GothamBold
		emoji.TextScaled = true
		emoji.TextColor3 = TEXT
		emoji.ZIndex = 6
		emoji.Parent = holder
	end
	-- show emoji only when there's no real image
	emoji.Text = (not item.image or item.image == "") and (item.icon or "") or ""

	-- corner badge (vote tally / count)
	local badge = holder:FindFirstChild("Badge") :: TextLabel
	if not badge then
		badge = Instance.new("TextLabel")
		badge.Name = "Badge"
		badge.BackgroundTransparency = 1
		badge.AnchorPoint = Vector2.new(1, 0)
		badge.Position = UDim2.fromScale(0.98, 0.02)
		badge.Size = UDim2.fromScale(0.55, 0.22)
		badge.Font = Enum.Font.GothamBlack
		badge.TextScaled = true
		badge.TextXAlignment = Enum.TextXAlignment.Right
		badge.TextColor3 = GOLD
		badge.ZIndex = 7
		badge.Text = ""
		badge.Parent = holder
	end
	badge.Text = item.badge or ""

	return holder, badge
end

function GridSelector.setItems(items)
	if not (grid and tilePrototype) then return end
	for _, c in grid:GetChildren() do
		if c:IsA("GuiObject") then c:Destroy() end
	end
	tiles = {}

	local order = 0
	if onRandomCb and randomPrototype then
		order += 1
		local r = randomPrototype:Clone()
		r.Name = "Random"
		r.Visible = true
		r.LayoutOrder = order
		local holder = r:FindFirstChild("MainHolder") :: ImageButton
		local titleLabel = r:FindFirstChild("Title") :: TextLabel
		if titleLabel then titleLabel.Text = "RANDOM" end
		if holder then
			holder.Activated:Connect(function()
				if onRandomCb then onRandomCb() end
			end)
		end
		r.Parent = grid
	end

	for _, item in items do
		order += 1
		local tile = tilePrototype:Clone()
		tile.Name = "Tile_" .. tostring(item.id)
		tile.Visible = true
		tile.LayoutOrder = order
		local holder, badge = decorateTile(tile, item)
		local stroke = strokeOf(holder)
		paintStroke(stroke, false)
		local id = item.id
		if holder then
			holder.Activated:Connect(function()
				if onSelectCb then onSelectCb(id) end
			end)
		end
		tile.Parent = grid
		tiles[id] = { tile = tile, holder = holder, stroke = stroke, badge = badge }
	end

	fitCells()
end

function GridSelector.setSelected(id: string?)
	for tid, e in tiles do
		paintStroke(e.stroke, tid == id)
		e.holder.BackgroundTransparency = (tid == id) and 0.15 or 1
	end
end

function GridSelector.setBadge(id: string, text: string)
	local e = tiles[id]
	if e and e.badge then e.badge.Text = text end
end

function GridSelector.setActiveTab(index: number)
	for i, t in tabs do
		local active = (i == index)
		paintStroke(t.stroke, active)
		t.label.TextColor3 = active and GOLD or TEXT
	end
end

function GridSelector.setTimer(text: string)
	if timerLabel then timerLabel.Text = text or "" end
end

-- ── open / close ───────────────────────────────────────────────────────────────
function GridSelector.open(config)
	if not bound then return end
	config = config or {}
	onSelectCb = config.onSelect
	onTabCb = config.onTab
	onRandomCb = config.showRandom and config.onRandom or nil

	if header then header.Text = config.title or "" end

	-- tabs
	local labels = config.tabs or {}
	for i, t in tabs do
		local lbl = labels[i]
		t.frame.Visible = lbl ~= nil
		if lbl then t.label.Text = lbl end
	end
	if tabBar then
		(tabBar :: GuiObject).Visible = #labels > 0
	end

	GridSelector.setTimer("")
	if gui then gui.Enabled = true end
	-- defer cell fit one frame so AbsoluteSize is valid
	task.defer(fitCells)
end

function GridSelector.close()
	onSelectCb, onTabCb, onRandomCb = nil, nil, nil
	if gui then gui.Enabled = false end
end

return GridSelector
