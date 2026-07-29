--!nonstrict
--@title: GridSelector
--@author: Catalinz9
--[[@description:
	Shared driver for the authored ability picker, StarterGui.ModalUI.SelectorUI.KartSelector.
	The design owns every dimension — tab bar, grid columns, tile art, the timer's visibility.
	This module only fills in content and drives state; it must never write Position/Size/CellSize.

	Authored contract (resolved recursively, so the design can be re-nested in Studio freely):
		Title.Completed          header text
		TopSmallBoxBar.Item …    one per ability slot, in child order:
		                           a GuiButton      -> the click target
		                           AbilityIcon      -> art of the ability sitting in that slot
		                           Keybind.SHIFT    -> key badge (Q/E/R), written from the caller's label
		                           UIStroke         -> rim, golded while the tab is active
		BottomBiggerBox          the grid ScrollingFrame; its authored `Ability` children are the tile
		                         TEMPLATE — one is kept as the prototype at bind, the rest cleared
		Ability tile             .Ability name label, .AbilityIcon art, .Glow selected halo
		SelectorTimer            countdown; its authored Visible is respected (hide it in Studio, not here)
		SelectorUI.CloseButton   shown only when a caller passes onClose

	ONE shared instance: the match Selection phase and the training switcher never overlap in time,
	so this is module-level state. Each open() fully reconfigures it.

	API:
		bind(): boolean                  resolve + cache the authored UI (call in :Init)
		isBound(): boolean
		slotCount(): number              how many tab holders the design ships
		open(config)                     config = { title, tabs: {string}?, onTab, onSelect, onClose? }
		setItems(items)                  items = { { id, name, image? } }
		setSelected(id?)                 halo one tile (nil clears)
		setActiveTab(index)
		setTabContent(index, image?)     art for the ability in that slot ("" / nil clears)
		setTitle(text) / setTimer(text, urgent?)
		close()
]]

local Players = game:GetService("Players")
local player = Players.LocalPlayer

local Shared = script.Parent.Parent:WaitForChild("Shared")
local ScreenManager = require(Shared:WaitForChild("ScreenManager"))
local MatchBackdrop = require(Shared:WaitForChild("MatchBackdrop"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))

local GridSelector = {}

local SCREEN = "selection" -- ScreenManager id; it owns the wipe between loading/vote and here
local GOLD = Color3.fromRGB(255, 209, 92)
local TIMER_CALM = Color3.fromRGB(245, 247, 255)
local TIMER_URGENT = Color3.fromRGB(255, 92, 92)
local DEAL_GAP = 0.03

type Tab = {
	item: GuiObject,
	icon: ImageLabel?,
	key: TextLabel?,
	keybind: GuiObject?,
	stroke: UIStroke?,
	idleColor: Color3?,
}

local gui: GuiObject? = nil -- SelectorUI: owns the scrim, so it toggles with the screen
local frame: GuiObject? = nil -- KartSelector
local header: TextLabel? = nil
local timerLabel: TextLabel? = nil
local grid: ScrollingFrame? = nil
local tileProto: GuiObject? = nil
local closeButton: GuiButton? = nil

local tabs: { Tab } = {}
local tiles: { [string]: { tile: GuiObject, glow: GuiObject? } } = {}
local selectedId: string? = nil

local onSelectCb: ((string) -> ())? = nil
local onTabCb: ((number) -> ())? = nil
local onCloseCb: (() -> ())? = nil
local bound = false

local backdropShown = false
local function updateEnabled()
	if not (gui and frame) then return end
	local on = frame.Visible
	gui.Visible = on
	if on ~= backdropShown then
		backdropShown = on
		if on then
			MatchBackdrop.show()
		else
			MatchBackdrop.hide()
		end
	end
end

local function bindTabs(root: GuiObject)
	tabs = {}
	local bar = root:FindFirstChild("TopSmallBoxBar", true)
	if not bar then return end
	for _, item in bar:GetChildren() do
		if not item:IsA("GuiObject") then continue end
		local button = item:FindFirstChildWhichIsA("GuiButton", true)
		if not button then continue end
		local stroke = item:FindFirstChild("UIStroke")
		local key = item:FindFirstChild("SHIFT", true)
		local index = #tabs + 1
		table.insert(tabs, {
			item = item,
			icon = item:FindFirstChild("AbilityIcon", true),
			key = key,
			keybind = key and key.Parent,
			stroke = stroke and stroke:IsA("UIStroke") and stroke or nil,
			idleColor = stroke and stroke:IsA("UIStroke") and stroke.Color or nil,
		})
		-- The tabs sit in a UIListLayout, so the press feedback rides the (overflowing) icon rather
		-- than the layout child — scaling that would shove its neighbours sideways.
		UIAnim.bindButton(button, { target = tabs[index].icon or item })
		button.Activated:Connect(function()
			if onTabCb then onTabCb(index) end
		end)
	end
end

-- Keep one authored tile as the prototype and clear the rest; the design ships a full grid of them
-- purely so it can be laid out in Studio.
local function bindGrid(root: GuiObject)
	local box = root:FindFirstChild("BottomBiggerBox", true)
	grid = box and box:IsA("ScrollingFrame") and box or nil
	if not grid then
		warn("[GridSelector] KartSelector.BottomBiggerBox is not a ScrollingFrame; tiles disabled")
		return
	end
	for _, c in grid:GetChildren() do
		if not c:IsA("GuiObject") then continue end
		if not tileProto then
			tileProto = c:Clone()
		end
		c:Destroy()
	end
	if not tileProto then
		warn("[GridSelector] KartSelector.BottomBiggerBox has no authored tile to clone; tiles disabled")
	end
end

function GridSelector.bind(): boolean
	if bound then return true end
	local pg = player:WaitForChild("PlayerGui")
	local modal = pg:WaitForChild("ModalUI", 10)
	gui = modal and modal:FindFirstChild("SelectorUI", true)
	frame = gui and gui:FindFirstChild("KartSelector", true)
	if not (gui and frame) then
		warn("[GridSelector] ModalUI.SelectorUI.KartSelector missing; ability picker disabled")
		return false
	end
	gui.Visible = false -- start hidden at runtime even if left visible in Studio for editing

	header = frame:FindFirstChild("Completed", true)
	timerLabel = frame:FindFirstChild("SelectorTimer", true)
	bindTabs(frame)
	bindGrid(frame)

	closeButton = gui:FindFirstChild("CloseButton", true)
	if closeButton then
		closeButton.Visible = false
		UIAnim.bindButton(closeButton)
		closeButton.Activated:Connect(function()
			if onCloseCb then onCloseCb() end
		end)
	end

	local screen = frame
	ScreenManager.register(SCREEN, function(v)
		screen.Visible = v
		updateEnabled()
	end, screen)

	bound = true
	return true
end

function GridSelector.isBound(): boolean
	return bound
end

function GridSelector.slotCount(): number
	return #tabs
end

local function decorateTile(tile: GuiObject, item)
	local label = tile:FindFirstChild("Ability", true)
	if label and label:IsA("TextLabel") then
		label.Text = item.name or item.id
	end
	local icon = tile:FindFirstChild("AbilityIcon", true)
	if icon and icon:IsA("ImageLabel") then
		icon.Image = item.image or ""
	end
end

-- The authored tile ships no button; a transparent full-cover one is added rather than resizing any
-- of its art. Author a GuiButton inside the tile and that one is used instead.
local function clickTargetFor(tile: GuiObject): GuiButton
	local existing = tile:FindFirstChildWhichIsA("GuiButton", true)
	if existing then return existing end
	local hit = Instance.new("TextButton")
	hit.Name = "Hit"
	hit.Text = ""
	hit.BackgroundTransparency = 1
	hit.Size = UDim2.fromScale(1, 1)
	hit.ZIndex = 90
	hit.Parent = tile
	return hit
end

function GridSelector.setItems(items)
	if not (grid and tileProto) then return end
	for _, c in grid:GetChildren() do
		if c:IsA("GuiObject") then c:Destroy() end
	end
	table.clear(tiles)
	selectedId = nil

	local nodes = {}
	for i, item in items do
		local tile = tileProto:Clone()
		tile.Name = "Tile_" .. tostring(item.id)
		tile.LayoutOrder = i
		decorateTile(tile, item)
		local glow = tile:FindFirstChild("Glow", true)
		if glow then glow.Visible = false end
		local id = item.id
		local button = clickTargetFor(tile)
		UIAnim.bindButton(button, { target = tile }) -- UIGridLayout positions by CellSize, so a
		-- tile's own UIScale can't disturb the grid
		button.Activated:Connect(function()
			if onSelectCb then onSelectCb(id) end
		end)
		tile.Parent = grid
		tiles[id] = { tile = tile, glow = glow }
		table.insert(nodes, tile)
	end
	grid.CanvasPosition = Vector2.zero
	UIAnim.staggerIn(nodes, DEAL_GAP)
end

-- Selection is the authored `Glow` halo, which the design ships on so it can be seen in Studio.
function GridSelector.setSelected(id: string?)
	local previous = selectedId
	selectedId = id
	for tid, e in tiles do
		local isSel = tid == id
		if e.glow then e.glow.Visible = isSel end
		if isSel and tid ~= previous then
			UIAnim.punch(e.tile, 1.12)
		end
	end
end

function GridSelector.setActiveTab(index: number)
	for i, t in tabs do
		local active = (i == index)
		if t.stroke then
			t.stroke.Color = if active then GOLD else (t.idleColor or t.stroke.Color)
		end
		-- Pop only on the CHANGE: setActiveTab is re-asserted on every render, and an unguarded punch
		-- would restart on the live tab continuously.
		if active ~= (t.item:GetAttribute("GridActive") == true) then
			t.item:SetAttribute("GridActive", active)
			if active and t.keybind then UIAnim.punch(t.keybind, 1.14) end
		end
	end
end

function GridSelector.setTabContent(index: number, image: string?)
	local t = tabs[index]
	if not (t and t.icon) then return end
	local has = type(image) == "string" and image ~= ""
	t.icon.Image = if has then image :: string else ""
	t.icon.Visible = has
end

-- `urgent` reddens the clock and ticks it with a punch. Driven off the DISPLAYED text changing, not
-- elapsed time: callers poll this several times a second and re-send the same string, so punching on
-- every call would be a permanent vibration rather than a heartbeat.
function GridSelector.setTimer(text: string, urgent: boolean?)
	if not timerLabel then return end
	local next_ = text or ""
	local changed = timerLabel.Text ~= next_
	timerLabel.Text = next_
	timerLabel.TextColor3 = if urgent then TIMER_URGENT else TIMER_CALM
	if urgent and changed and next_ ~= "" then
		UIAnim.punch(timerLabel, 1.3)
	end
end

-- Punches on a real CHANGE, so stepping Q -> E -> R and the final "loadout set" both land as a beat
-- instead of a silent text swap.
function GridSelector.setTitle(text: string)
	if not header then return end
	local next_ = text or ""
	if header.Text ~= next_ then
		header.Text = next_
		UIAnim.punch(header, 1.1)
	end
end

function GridSelector.open(config)
	if not bound then return end
	config = config or {}
	onSelectCb, onTabCb, onCloseCb = config.onSelect, config.onTab, config.onClose
	if closeButton then
		closeButton.Visible = onCloseCb ~= nil
	end
	if header then
		header.Text = config.title or ""
	end

	local labels = config.tabs or {}
	for i, t in tabs do
		local label = labels[i]
		t.item.Visible = label ~= nil
		if label and t.key then
			t.key.Text = label
		end
	end

	GridSelector.setTimer("")
	-- soft: whatever screen we take over from floats on the same MatchBackdrop, so this hands over
	-- with an eased dip instead of a full-black snap between two lit screens.
	ScreenManager.show(SCREEN, true)
end

function GridSelector.close()
	onSelectCb, onTabCb, onCloseCb = nil, nil, nil
	if closeButton then
		closeButton.Visible = false
	end
	if ScreenManager.getCurrent() ~= SCREEN then return end
	-- Sink the picker away first so it LEAVES rather than being cut off by the hide, then hide soft
	-- (no cover) — the karts behind are already on screen and need no masking.
	if frame and frame.Visible then
		UIAnim.sinkOut(frame, 26)
	end
	task.delay(0.05, function()
		if ScreenManager.getCurrent() == SCREEN then
			ScreenManager.requestHide(SCREEN, true)
		end
	end)
end

return GridSelector
