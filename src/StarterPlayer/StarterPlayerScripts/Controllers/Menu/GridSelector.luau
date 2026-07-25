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
		BottomBiggerBox.Grid                 authored ScrollingFrame we fill with tiles

	Tile prefabs are SHARED, in ReplicatedStorage.Assets.Templates (so any system can reuse
	them and spawn as many as needed):
		SelectorTile                         tile prefab (.MainHolder + .Title), cloned per item
		SelectorRandom                       "random" tile prefab

	API:
		GridSelector.bind(): boolean         resolve + cache the authored UI (call in :Init)
		GridSelector.open(config)            show & configure; config = {
			title: string,
			tabs: { string }?,               nil/empty hides the tab bar
			onTab: (index) -> ()?,
			onSelect: (id) -> ()?,           fired on tile click
			onClose: () -> ()?,              shows the screen-level CloseButton (else hidden)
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
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local player = Players.LocalPlayer

local ScreenManager = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("ScreenManager"))
local MatchBackdrop = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("MatchBackdrop"))
local spr = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("spr"))
local UIAnim = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UIAnim"))

local GridSelector = {}

-- hover / selected lift (a UIScale per tile, so the grid layout is untouched — UIGridLayout positions
-- by its own CellSize, which a child's UIScale cannot disturb)
local HOVER_SCALE = 1.06
local SELECT_SCALE = 1.1
local ENTER_SCALE = 0.72 -- what a tile springs UP from as the grid deals in
local ENTER_GAP = 0.028 -- per-tile stagger
local selectedId: string? = nil

local function scaleTo(uiScale: UIScale?, target: number)
	if not uiScale then return end
	-- Snappy spring: hover/select tiles pop and settle instead of easing on a fixed timer.
	spr.target(uiScale, 0.82, 9, { Scale = target })
end

-- Kick past `rest` and spring back to it. UIAnim.punch always returns to 1, which is wrong for a tile
-- whose resting scale is SELECT_SCALE — it would quietly drop the selected tile's lift.
local function kickTo(uiScale: UIScale?, peak: number, rest: number)
	if not uiScale then return end
	spr.stop(uiScale, "Scale")
	uiScale.Scale = peak
	spr.target(uiScale, 0.55, 6, { Scale = rest })
end

local function restScaleFor(id: string?): number
	return if id ~= nil and selectedId == id then SELECT_SCALE else 1
end

-- palette (matches the authored dark/gold theme)
local GOLD = Color3.fromRGB(255, 209, 92)
local IDLE_STROKE = Color3.fromRGB(255, 255, 255)
local TEXT = Color3.fromRGB(245, 247, 255)

-- cached refs to the single authored UI
local gui: ScreenGui? = nil
local root: Frame? = nil -- the active frame (MapSelector or KartSelector)
local mapFrame: Frame? = nil
local kartFrame: Frame? = nil
local header: TextLabel? = nil
local tabBar: Instance? = nil
local timerLabel: TextLabel? = nil
local grid: ScrollingFrame? = nil
local gridLayout: UIGridLayout? = nil
local boxFrame: Frame? = nil -- BottomBiggerBox; open() can resize it per layout
local tilePrototype: GuiObject? = nil
local randomPrototype: GuiObject? = nil

-- ScreenManager screen id for each mode (the central manager owns the transitions)
local function screenIdFor(mode: string?): string
	return mode == "kart" and "selection" or "vote"
end

-- per-tab refs { holder = ImageButton, label = TextLabel, stroke = UIStroke?, frame = Frame, icon = ImageLabel? }
local tabs: { { holder: ImageButton, label: TextLabel, stroke: UIStroke?, frame: GuiObject, icon: ImageLabel? } } = {}

-- live state
local tiles: { [string]: { tile: GuiObject, holder: ImageButton, stroke: UIStroke?, badge: TextLabel, scale: UIScale? } } = {}
-- Build order, so the entrance can deal the grid in left-to-right (`tiles` is keyed by id and has none).
local tileOrder: { { tile: GuiObject, scale: UIScale?, id: string? } } = {}
-- True while the deal-in is still landing. setItems is followed immediately by setSelected, whose
-- scaleTo would snap every tile to full size before its turn and wipe the stagger out; while entering,
-- setSelected therefore paints strokes only and lets each tile's own delayed spring pick the target up.
local entering = false
local enterGen = 0
local onSelectCb: ((string) -> ())? = nil
local onTabCb: ((number) -> ())? = nil
local onRandomCb: (() -> ())? = nil
local onCloseCb: (() -> ())? = nil
local closeButton: ImageButton? = nil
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

-- The authored "OuterStroke(Selected)" ships Enabled=false on the unselected tabs/tiles, so a
-- colour swap alone shows nothing on them. Selection therefore TOGGLES Enabled (and golds it
-- when on); thickness stays whatever Studio authored.
local function paintStroke(s: UIStroke?, selected: boolean)
	if not s then return end
	s.Enabled = selected
	if selected then
		s.Color = GOLD
		s.Transparency = 0
	end
end

-- ── frame binding ─────────────────────────────────────────────────────────────
-- Point all the live refs at ONE authored selector frame (MapSelector / KartSelector).
-- Each frame's whole design — size, position, columns, tabs — is authored in StarterGui.
local function bindFrame(frame: Frame)
	root = frame

	local title = frame:FindFirstChild("Title")
	header = title and title:FindFirstChild("Completed") :: TextLabel?
	timerLabel = frame:FindFirstChild("SelectorTimer") :: TextLabel?

	-- Hide the decorative flags flanking the header.
	if title then
		for _, flagName in { "LeftFlag", "RightFlag" } do
			local flag = title:FindFirstChild(flagName)
			if flag and flag:IsA("GuiObject") then
				flag.Visible = false
			end
		end
	end

	tabBar = frame:FindFirstChild("TopSmallBoxBar")
	tabs = {}
	if tabBar then
		for i = 1, 4 do
			local item = tabBar:FindFirstChild("Item" .. i)
			local holder = item and item:FindFirstChild("MainHolder")
			if item and holder and holder:IsA("ImageButton") then
				-- Authored SelectorUI buttons ship Active=false, so Activated never fires;
				-- force it on or tab clicks are dead (matchmaking hid this by auto-advancing tabs).
				holder.Active = true
				if not holder:GetAttribute("Wired") then
					holder:SetAttribute("Wired", true)
					local idx = i
					holder.Activated:Connect(function()
						if onTabCb then onTabCb(idx) end
					end)
				end
				-- Overlay image for the picked kart/ability icon (real asset, not the emoji text).
				-- Sits above the authored button art; hidden until setTabContent gives it an image.
				local iconImg = holder:FindFirstChild("TabIcon") :: ImageLabel?
				if not iconImg then
					iconImg = Instance.new("ImageLabel")
					iconImg.Name = "TabIcon"
					iconImg.BackgroundTransparency = 1
					iconImg.AnchorPoint = Vector2.new(0.5, 0.5)
					iconImg.Position = UDim2.fromScale(0.5, 0.5)
					iconImg.Size = UDim2.fromScale(0.72, 0.72)
					iconImg.ScaleType = Enum.ScaleType.Fit
					iconImg.ZIndex = holder.ZIndex + 5
					iconImg.Visible = false
					iconImg.Parent = holder
				end
				table.insert(tabs, {
					holder = holder,
					label = holder:FindFirstChild("TabLabel") :: TextLabel,
					stroke = strokeOf(holder),
					frame = item,
					icon = iconImg,
				})
			end
		end
	end

	boxFrame = frame:FindFirstChild("BottomBiggerBox") :: Frame?
	grid = boxFrame and boxFrame:FindFirstChild("Grid")
	gridLayout = grid and grid:FindFirstChildOfClass("UIGridLayout")
end

-- Bind refs to the frame for this mode. Visibility is owned by ScreenManager, not here.
local function selectFrame(mode: string?): boolean
	local frame = (mode == "kart" and kartFrame) or mapFrame
	if not frame then return false end
	bindFrame(frame)
	return true
end

-- Keep SelectorUI enabled while either frame is shown (ScreenManager toggles the frames). The shared
-- MatchBackdrop (same as the map vote) is the background; toggle it with the selector so vote +
-- selection read on ONE background. SelectorUI's own Backdrop is hidden at bind in favor of it.
local backdropShown = false
local function updateEnabled()
	if not gui then
		return
	end
	local on = (mapFrame ~= nil and mapFrame.Visible) or (kartFrame ~= nil and kartFrame.Visible)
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

-- ── one-time bind to the authored design ──────────────────────────────────────
function GridSelector.bind(): boolean
	if bound then return true end
	local pg = player:WaitForChild("PlayerGui")
	gui = pg:WaitForChild("ModalUI", 10) and pg:FindFirstChild("SelectorUI", true) :: Frame
	if not gui then
		warn("[GridSelector] ModalUI.SelectorUI missing; selector UIs disabled")
		return false
	end
	gui.Visible = false -- start hidden at runtime even if left visible in Studio for editing
	-- Drop SelectorUI's own Backdrop in favor of the shared MatchBackdrop (toggled in updateEnabled), so
	-- the vote and selection screens read on ONE background. SelectorUI stays above MatchBackdrop's order.
	local ownBackdrop = gui:FindFirstChild("Backdrop")
	if ownBackdrop and ownBackdrop:IsA("GuiObject") then
		ownBackdrop.Visible = false
	end
	mapFrame = gui:WaitForChild("MapSelector", 5) :: Frame?
	kartFrame = gui:FindFirstChild("KartSelector") :: Frame?
	if not mapFrame then
		warn("[GridSelector] SelectorUI.MapSelector missing; disabled")
		return false
	end

	-- Screen-level close button (for mobile, where there's no keyboard toggle). Hidden unless a
	-- caller passes onClose in open() — the match Selection screen is timer-driven, so it stays off.
	closeButton = gui:FindFirstChild("CloseButton") :: ImageButton?
	if closeButton then
		closeButton.Active = true
		closeButton.Visible = false
		closeButton.Activated:Connect(function()
			if onCloseCb then onCloseCb() end
		end)
	end

	-- Register the two selector frames as ScreenManager screens; it owns showing/hiding
	-- (and the dark-wipe transition) so handing off loading -> vote -> selection is smooth.
	ScreenManager.register("vote", function(v)
		if mapFrame then mapFrame.Visible = v end
		updateEnabled()
	end, mapFrame)
	ScreenManager.register("selection", function(v)
		if kartFrame then kartFrame.Visible = v end
		updateEnabled()
	end, kartFrame)

	-- Tiles spawn from a SHARED prefab in ReplicatedStorage.Assets.Templates.
	local assets = ReplicatedStorage:WaitForChild("Assets", 10)
	local templates = assets and assets:WaitForChild("Templates", 10)
	local protoTile = templates and templates:WaitForChild("SelectorTile", 10)
	local protoRandom = templates and templates:FindFirstChild("SelectorRandom")
	tilePrototype = protoTile and protoTile:Clone()
	randomPrototype = protoRandom and protoRandom:Clone()
	if tilePrototype then tilePrototype.Visible = true end
	if randomPrototype then randomPrototype.Visible = true end
	if not tilePrototype then
		warn("[GridSelector] ReplicatedStorage.Assets.Templates.SelectorTile missing; tiles disabled")
	end

	selectFrame("map") -- default until open() picks
	bound = true
	return true
end

function GridSelector.isBound(): boolean
	return bound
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
		content.Position = UDim2.fromScale(0.5, 0.38)
		content.Size = UDim2.fromScale(0.68, 0.68)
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
		emoji.Position = UDim2.fromScale(0.5, 0.37)
		emoji.Size = UDim2.fromScale(0.66, 0.5)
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
		badge.Position = UDim2.fromScale(0.95, 0.05)
		badge.Size = UDim2.fromScale(0.5, 0.2)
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

-- Make a tile clickable + hover-lifted. `id` nil for the Random tile (no selected state).
-- Returns the UIScale driving the lift.
local function wireTile(tile: GuiObject, holder: ImageButton, id: string?): UIScale?
	if not holder then return nil end
	holder.Active = true -- without this, Activated never fires (imported design had it off)
	holder.AutoButtonColor = false
	local sc = tile:FindFirstChildOfClass("UIScale") or Instance.new("UIScale")
	sc.Parent = tile
	holder.MouseEnter:Connect(function()
		scaleTo(sc, (id ~= nil and selectedId == id) and SELECT_SCALE or HOVER_SCALE)
	end)
	holder.MouseLeave:Connect(function()
		scaleTo(sc, (id ~= nil and selectedId == id) and SELECT_SCALE or 1)
	end)
	return sc
end

-- Deal the grid in: every tile starts shrunk and springs to its resting scale a beat after the one
-- before. Each tile reads selectedId at FIRE time, not now, so a setSelected landing mid-deal still
-- lands the right tile lifted.
local function dealIn()
	enterGen += 1
	local gen = enterGen
	entering = #tileOrder > 0
	for i, e in tileOrder do
		if e.scale then
			spr.stop(e.scale, "Scale")
			e.scale.Scale = ENTER_SCALE
		end
		task.delay(ENTER_GAP * (i - 1), function()
			if enterGen ~= gen or not e.tile.Parent then
				return -- a newer grid replaced this one mid-deal
			end
			scaleTo(e.scale, restScaleFor(e.id))
			if i == #tileOrder then
				entering = false
			end
		end)
	end
end

function GridSelector.setItems(items)
	if not (grid and tilePrototype) then return end
	for _, c in grid:GetChildren() do
		if c:IsA("GuiObject") then c:Destroy() end
	end
	tiles = {}
	table.clear(tileOrder)
	selectedId = nil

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
			local rScale = wireTile(r, holder, nil)
			table.insert(tileOrder, { tile = r, scale = rScale, id = nil })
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
		local scale = wireTile(tile, holder, id)
		if holder then
			holder.Activated:Connect(function()
				if onSelectCb then onSelectCb(id) end
			end)
		end
		tile.Parent = grid
		tiles[id] = { tile = tile, holder = holder, stroke = stroke, badge = badge, scale = scale }
		table.insert(tileOrder, { tile = tile, scale = scale, id = id })
	end
	dealIn()
end

-- Selection = gold OuterStroke + a persistent lift (the selected tile stays scaled up).
function GridSelector.setSelected(id: string?)
	local previous = selectedId
	selectedId = id
	for tid, e in tiles do
		local isSel = tid == id
		paintStroke(e.stroke, isSel)
		if entering then
			continue -- the deal-in owns the scale until it lands; it reads selectedId at fire time
		end
		if isSel and tid ~= previous then
			kickTo(e.scale, SELECT_SCALE * 1.16, SELECT_SCALE) -- the pick pops, then settles lifted
		else
			scaleTo(e.scale, isSel and SELECT_SCALE or 1)
		end
	end
end

function GridSelector.setBadge(id: string, text: string)
	local e = tiles[id]
	if not (e and e.badge) then return end
	local changed = e.badge.Text ~= text
	e.badge.Text = text
	-- A vote landing is the moment the screen exists for; pop the number so it can't be missed.
	if changed and text ~= "" then
		UIAnim.punch(e.badge, 1.35)
	end
end

function GridSelector.setActiveTab(index: number)
	for i, t in tabs do
		local active = (i == index)
		local was = t.holder:GetAttribute("GridActive") == true
		paintStroke(t.stroke, active)
		t.label.TextColor3 = active and GOLD or TEXT
		-- Pop only on the CHANGE: setActiveTab is re-asserted on every render, and an unguarded punch
		-- would restart on the live tab continuously. MainHolder sits inside the layout child, so
		-- scaling it can't shove the neighbouring tabs.
		if active ~= was then
			t.holder:SetAttribute("GridActive", active)
			if active then UIAnim.punch(t.holder, 1.12) end
		end
	end
end

-- Set what a tab shows in the upper bar. `content` is either a string (emoji / label text) or
-- { image = "rbxassetid://…", text = "fallback" }: a real image wins, otherwise the text shows.
function GridSelector.setTabContent(index: number, content: string | { image: string?, text: string? })
	local t = tabs[index]
	if not t then return end
	local image: string? = nil
	local text: string? = nil
	if type(content) == "table" then
		image, text = content.image, content.text
	else
		text = content
	end
	local hasImage = type(image) == "string" and image ~= ""
	if t.icon then
		t.icon.Image = if hasImage then image :: string else ""
		t.icon.Visible = hasImage
	end
	if t.label then
		-- Blank the text when a real image is shown so the emoji doesn't sit under it.
		t.label.Text = if hasImage then "" else (text or "")
	end
end

-- `urgent` reddens the clock and ticks it with a punch. Driven off the DISPLAYED text changing, not
-- elapsed time: callers poll this several times a second and re-send the same string, so punching on
-- every call would be a permanent vibration rather than a heartbeat.
local TIMER_CALM = Color3.fromRGB(245, 247, 255)
local TIMER_URGENT = Color3.fromRGB(255, 92, 92)

function GridSelector.setTimer(text: string, urgent: boolean?)
	if not timerLabel then
		return
	end
	local next_ = text or ""
	local changed = timerLabel.Text ~= next_
	timerLabel.Text = next_
	timerLabel.TextColor3 = if urgent then TIMER_URGENT else TIMER_CALM
	if urgent and changed and next_ ~= "" then
		UIAnim.punch(timerLabel, 1.3)
	end
end

-- Update the header after open() (e.g. to track the active tab step-by-step).
-- Punches on a real CHANGE, so stepping Q -> E -> R and the final "loadout set" both land as a beat
-- instead of a silent text swap. Re-asserting the same title is a no-op.
function GridSelector.setTitle(text: string)
	if not header then
		return
	end
	local next_ = text or ""
	if header.Text ~= next_ then
		header.Text = next_
		UIAnim.punch(header, 1.1)
	end
end

-- ── open / close ───────────────────────────────────────────────────────────────
-- Configure for this mode, then hand the show/transition to ScreenManager. Content is set
-- on the (still-hidden) frame; the wipe reveals it populated.
function GridSelector.open(config)
	if not bound then return end
	config = config or {}
	onSelectCb = config.onSelect
	onTabCb = config.onTab
	onRandomCb = config.showRandom and config.onRandom or nil
	onCloseCb = config.onClose
	if closeButton then
		closeButton.Visible = onCloseCb ~= nil
	end

	-- pick the authored frame for this layout (its size/columns/tabs are all in StarterGui)
	selectFrame(config.mode)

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
	-- soft: the map vote is already on screen over the same MatchBackdrop, so this hands over with an
	-- eased dip instead of a full-black snap between two lit screens.
	ScreenManager.show(screenIdFor(config.mode), true)
end

function GridSelector.close()
	onSelectCb, onTabCb, onRandomCb, onCloseCb = nil, nil, nil, nil
	if closeButton then
		closeButton.Visible = false
	end
	-- Bow out after a beat — if a newer screen (selection after vote) took over meanwhile,
	-- ScreenManager.requestHide is a no-op, so we don't cause an extra wipe to nothing.
	local was = ScreenManager.getCurrent()
	if was == "vote" or was == "selection" then
		-- Sink the picker away first so it LEAVES rather than being cut off by the hide, then hide
		-- soft (no cover) -- the grid and karts behind are already on screen, so the old black dip was
		-- a flash over a reveal that needed no masking.
		local leaving = if was == "selection" then kartFrame else mapFrame
		if leaving and leaving.Visible then
			UIAnim.sinkOut(leaving, 26)
		end
		task.delay(0.05, function()
			if ScreenManager.getCurrent() == was then
				ScreenManager.requestHide(was, true)
			end
		end)
	end
end

return GridSelector
