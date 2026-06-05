--!strict
--@title: AdminPanel
--[[@description:
	Admin "chaos" panel for messing with other players' karts. Three tabs: Actions
	(teleport/swap/launch/speed/freeze/reset), Abilities (force any catalog ability
	onto the target), Combos (preset chains). A header Intensity selector scales the
	direct actions. Everything funnels to ONE remote, AdminActionRequest(payload);
	the server re-checks admin authority and owns all tuning, so this UI is a dumb
	sender (spoofing the client IsAdmin attribute buys nothing). Toggle with P or the
	floating button (both admin-gated); the window drags by its header.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local AbilityConfigs = require(ReplicatedStorage.Shared.Abilities)
local UiKit = require(script.Parent:WaitForChild("AdminPanel_UiKit"))
local MenuManager = require(script.Parent.Parent:WaitForChild("MenuManager"))

local AdminPanel = {}

export type Handle = { detach: () -> () }

local TOGGLE_KEY = Enum.KeyCode.P
local EVERYONE = "all" -- sentinel target meaning "every player in the server"
local INTENSITY_NAMES = { "Mild", "Wild", "Insane" }

-- Palette
local BG = Color3.fromRGB(15, 16, 23)
local PANEL = Color3.fromRGB(21, 23, 33)
local CARD = Color3.fromRGB(31, 34, 48)
local CARD_SEL = Color3.fromRGB(55, 42, 64)
local STROKE = Color3.fromRGB(46, 50, 68)
local TEXT = Color3.fromRGB(231, 234, 243)
local SUBTLE = Color3.fromRGB(143, 150, 170)
local MAGENTA = Color3.fromRGB(236, 72, 153)
local CYAN = Color3.fromRGB(56, 189, 248)
local AMBER = Color3.fromRGB(251, 191, 36)
local RED = Color3.fromRGB(248, 96, 96)
local GREEN = Color3.fromRGB(74, 222, 128)
local VIOLET = Color3.fromRGB(167, 139, 250)

-- Direct-action catalog (Actions tab). `id` is the server action name.
local MOVE_ACTIONS = {
	{ id = "bringToMe", icon = "🧲", label = "Bring to Me", color = CYAN },
	{ id = "goTo", icon = "🏃", label = "Go to Them", color = CYAN },
	{ id = "swap", icon = "🔀", label = "Swap w/ Me", color = VIOLET },
	{ id = "shuffle", icon = "🎲", label = "Shuffle All", color = VIOLET },
	{ id = "launch", icon = "🚀", label = "Launch", color = RED },
	{ id = "scramble", icon = "🌀", label = "TP Spam", color = RED },
	{ id = "bomb", icon = "💣", label = "Giant Bomb", color = RED },
	{ id = "rocketRain", icon = "☄️", label = "Rocket Rain", color = RED },
}
local STATE_ACTIONS = {
	{ id = "speed", icon = "⚡", label = "Speed Hack", color = AMBER },
	{ id = "cooldown", icon = "⏱️", label = "Cooldown %", color = AMBER },
	{ id = "slow", icon = "🐌", label = "Slow", color = AMBER },
	{ id = "freeze", icon = "🧊", label = "Freeze", color = CYAN },
	{ id = "reset", icon = "🧹", label = "Reset", color = GREEN },
}

-- Combo presets (Combos tab).
local COMBOS = {
	{ name = "Tiny Terror", icon = "🤏", seq = { "MiniMode", "Shockwave" } },
	{ name = "Yeet", icon = "🚀", seq = { "Jump", "Shockwave" } },
	{ name = "Big Bully", icon = "🦣", seq = { "GiantMode" } },
	{ name = "Comedy Hour", icon = "🤡", seq = { "DiscoFever", "FartCloud", "Earthquake" } },
	{ name = "Punch & Peel", icon = "🥊", seq = { "BoxingGlove", "BananaPeel" } },
	{ name = "Full Chaos", icon = "🌀", seq = { "MiniMode", "Jump", "Shockwave", "OilSpill" } },
}

-- UI helpers: stateless Instance constructors from the sibling AdminPanel_UiKit,
-- aliased so the call sites stay unchanged.
local round = UiKit.round
local stroke = UiKit.stroke
local pad = UiKit.pad
local label = UiKit.label

local function findRemote(name: string): RemoteEvent?
	local events = ReplicatedStorage:FindFirstChild("Events")
	if not events then return nil end
	local r = events:FindFirstChild(name)
	return if r and r:IsA("RemoteEvent") then r else nil
end

function AdminPanel.attach(): Handle
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui") :: PlayerGui
	local conns: { RBXScriptConnection } = {}

	local selectedTarget: (number | string) = EVERYONE
	local intensity = 2 -- default Wild
	local amountBox: TextBox? = nil -- optional explicit magnitude for Speed / Launch
	local refreshTargets: () -> () = function() end
	local refreshIntensity: () -> () = function() end
	local setStatus: (msg: string, good: boolean?) -> () = function() end

	-- Root + floating toggle
	local gui = Instance.new("ScreenGui")
	gui.Name = "AdminPanel"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 50
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Enabled = false
	gui.Parent = playerGui

	local toggleBtn = Instance.new("TextButton")
	toggleBtn.Name = "ToggleBtn"
	toggleBtn.AnchorPoint = Vector2.new(0, 1)
	toggleBtn.Position = UDim2.new(0, 18, 1, -18)
	toggleBtn.Size = UDim2.new(0, 52, 0, 52)
	toggleBtn.BackgroundColor3 = Color3.fromRGB(24, 25, 34)
	toggleBtn.Text = "🛠"
	toggleBtn.TextSize = 26
	toggleBtn.Font = Enum.Font.GothamBold
	toggleBtn.TextColor3 = TEXT
	toggleBtn.AutoButtonColor = true
	toggleBtn.Parent = gui
	round(toggleBtn, 14)
	stroke(toggleBtn, 2, MAGENTA)

	-- Window
	local window = Instance.new("Frame")
	window.Name = "Window"
	window.AnchorPoint = Vector2.new(0.5, 0.5)
	window.Position = UDim2.new(0.5, 0, 0.5, 0)
	window.Size = UDim2.new(0, 788, 0, 520)
	window.BackgroundColor3 = BG
	window.BorderSizePixel = 0
	window.Visible = false
	window.Parent = gui
	round(window, 18)
	stroke(window, 2, Color3.fromRGB(70, 48, 70))

	-- Header (drag handle)
	local header = Instance.new("Frame")
	header.Name = "Header"
	header.Size = UDim2.new(1, 0, 0, 58)
	header.BackgroundColor3 = Color3.fromRGB(27, 21, 30)
	header.BorderSizePixel = 0
	header.Active = true
	header.Parent = window
	round(header, 18)
	do
		local grad = Instance.new("UIGradient")
		grad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(44, 24, 38)),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(20, 22, 34)),
		})
		grad.Rotation = 6
		grad.Parent = header
	end

	local titleLbl = label(header, "🛠  ADMIN — CHAOS PANEL", 19, Color3.fromRGB(255, 236, 244))
	titleLbl.Position = UDim2.new(0, 18, 0, 8)
	titleLbl.Size = UDim2.new(0, 320, 0, 22)
	local subLbl = label(header, "", 12, SUBTLE)
	subLbl.Font = Enum.Font.GothamMedium
	subLbl.Position = UDim2.new(0, 18, 0, 31)
	subLbl.Size = UDim2.new(0, 360, 0, 16)

	-- Intensity segmented control.
	local intCtrl = Instance.new("Frame")
	intCtrl.AnchorPoint = Vector2.new(1, 0.5)
	intCtrl.Position = UDim2.new(1, -56, 0.5, 0)
	intCtrl.Size = UDim2.new(0, 246, 0, 32)
	intCtrl.BackgroundColor3 = Color3.fromRGB(18, 19, 27)
	intCtrl.Parent = header
	round(intCtrl, 10)
	do
		local l = Instance.new("UIListLayout")
		l.FillDirection = Enum.FillDirection.Horizontal
		l.Padding = UDim.new(0, 4)
		l.HorizontalAlignment = Enum.HorizontalAlignment.Center
		l.VerticalAlignment = Enum.VerticalAlignment.Center
		l.Parent = intCtrl
		pad(intCtrl, 4)
	end
	local intPills: { TextButton } = {}
	for lvl = 1, 3 do
		local pill = Instance.new("TextButton")
		pill.Size = UDim2.new(0, 76, 1, 0)
		pill.BackgroundColor3 = CARD
		pill.Text = INTENSITY_NAMES[lvl]
		pill.Font = Enum.Font.GothamBold
		pill.TextSize = 12
		pill.TextColor3 = SUBTLE
		pill.AutoButtonColor = false
		pill.Parent = intCtrl
		round(pill, 8)
		intPills[lvl] = pill
		table.insert(conns, pill.Activated:Connect(function()
			intensity = lvl
			refreshIntensity()
		end))
	end
	refreshIntensity = function()
		for lvl, pill in intPills do
			local on = lvl == intensity
			pill.BackgroundColor3 = if on then MAGENTA else CARD
			pill.TextColor3 = if on then Color3.fromRGB(255, 255, 255) else SUBTLE
		end
	end

	local closeBtn = Instance.new("TextButton")
	closeBtn.AnchorPoint = Vector2.new(1, 0.5)
	closeBtn.Position = UDim2.new(1, -12, 0.5, 0)
	closeBtn.Size = UDim2.new(0, 34, 0, 34)
	closeBtn.BackgroundColor3 = Color3.fromRGB(50, 31, 38)
	closeBtn.Text = "✕"
	closeBtn.TextSize = 18
	closeBtn.Font = Enum.Font.GothamBold
	closeBtn.TextColor3 = Color3.fromRGB(255, 200, 205)
	closeBtn.Parent = header
	round(closeBtn, 9)

	-- Drag the window by the header background.
	do
		local dragging, dragStart, startPos = false, Vector2.zero, window.Position
		table.insert(conns, header.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1
				or input.UserInputType == Enum.UserInputType.Touch then
				dragging = true
				dragStart = input.Position
				startPos = window.Position
			end
		end))
		table.insert(conns, header.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1
				or input.UserInputType == Enum.UserInputType.Touch then
				dragging = false
			end
		end))
		table.insert(conns, UserInputService.InputChanged:Connect(function(input)
			if not dragging then return end
			if input.UserInputType == Enum.UserInputType.MouseMovement
				or input.UserInputType == Enum.UserInputType.Touch then
				local d = input.Position - dragStart
				window.Position = UDim2.new(
					startPos.X.Scale, startPos.X.Offset + d.X,
					startPos.Y.Scale, startPos.Y.Offset + d.Y)
			end
		end))
	end

	-- Body
	local body = Instance.new("Frame")
	body.Position = UDim2.new(0, 0, 0, 58)
	body.Size = UDim2.new(1, 0, 1, -58)
	body.BackgroundTransparency = 1
	body.Parent = window
	pad(body, 12)

	-- LEFT: target column.
	local targetCol = Instance.new("Frame")
	targetCol.Size = UDim2.new(0, 226, 1, 0)
	targetCol.BackgroundColor3 = PANEL
	targetCol.BorderSizePixel = 0
	targetCol.Parent = body
	round(targetCol, 12)
	pad(targetCol, 8)
	label(targetCol, "TARGET", 12, SUBTLE).Size = UDim2.new(1, 0, 0, 18)

	local targetScroll = Instance.new("ScrollingFrame")
	targetScroll.Position = UDim2.new(0, 0, 0, 24)
	targetScroll.Size = UDim2.new(1, 0, 1, -24)
	targetScroll.BackgroundTransparency = 1
	targetScroll.BorderSizePixel = 0
	targetScroll.ScrollBarThickness = 4
	targetScroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	targetScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	targetScroll.Parent = targetCol
	do
		local l = Instance.new("UIListLayout")
		l.SortOrder = Enum.SortOrder.LayoutOrder
		l.Padding = UDim.new(0, 5)
		l.Parent = targetScroll
	end

	-- RIGHT: tab bar + content.
	local rightCol = Instance.new("Frame")
	rightCol.AnchorPoint = Vector2.new(1, 0)
	rightCol.Position = UDim2.new(1, 0, 0, 0)
	rightCol.Size = UDim2.new(1, -238, 1, 0)
	rightCol.BackgroundTransparency = 1
	rightCol.Parent = body

	local tabBar = Instance.new("Frame")
	tabBar.Size = UDim2.new(1, 0, 0, 34)
	tabBar.BackgroundTransparency = 1
	tabBar.Parent = rightCol
	do
		local l = Instance.new("UIListLayout")
		l.FillDirection = Enum.FillDirection.Horizontal
		l.Padding = UDim.new(0, 8)
		l.Parent = tabBar
	end

	local content = Instance.new("Frame")
	content.Position = UDim2.new(0, 0, 0, 42)
	content.Size = UDim2.new(1, 0, 1, -68)
	content.BackgroundTransparency = 1
	content.Parent = rightCol

	local status = label(rightCol, "Pick a target, then an action.", 13, SUBTLE)
	status.Font = Enum.Font.Gotham
	status.AnchorPoint = Vector2.new(0, 1)
	status.Position = UDim2.new(0, 2, 1, 0)
	status.Size = UDim2.new(1, -4, 0, 18)

	setStatus = function(msg: string, good: boolean?)
		status.Text = msg
		status.TextColor3 = if good == false then RED elseif good == true then GREEN else SUBTLE
	end

	-- Target/intensity-aware label + send.
	local function targetLabel(): string
		if selectedTarget == EVERYONE then return "EVERYONE" end
		local p = Players:GetPlayerByUserId(selectedTarget :: number)
		return if p then p.DisplayName else tostring(selectedTarget)
	end

	local function send(payload: { [string]: any })
		local remote = findRemote("AdminActionRequest")
		if not remote then
			setStatus("AdminActionRequest remote not ready yet", false)
			return
		end
		payload.target = selectedTarget
		payload.intensity = intensity
		if amountBox then
			local n = tonumber(amountBox.Text)
			if n then payload.amount = n end
		end
		remote:FireServer(payload)
	end

	-- Tab plumbing
	local pages: { [string]: Frame } = {}
	local tabBtns: { [string]: TextButton } = {}
	local currentTab = "Actions"

	local function makePage(name: string): Frame
		local page = Instance.new("Frame")
		page.Name = name
		page.Size = UDim2.new(1, 0, 1, 0)
		page.BackgroundTransparency = 1
		page.Visible = false
		page.Parent = content
		pages[name] = page
		return page
	end

	local function setTab(name: string)
		currentTab = name
		for n, page in pages do
			page.Visible = (n == name)
		end
		for n, btn in tabBtns do
			local on = n == name
			btn.BackgroundColor3 = if on then MAGENTA else CARD
			btn.TextColor3 = if on then Color3.fromRGB(255, 255, 255) else SUBTLE
		end
	end

	for _, name in { "Actions", "Abilities", "Combos" } do
		local btn = Instance.new("TextButton")
		btn.Size = UDim2.new(0, 130, 1, 0)
		btn.BackgroundColor3 = CARD
		btn.Text = name
		btn.Font = Enum.Font.GothamBold
		btn.TextSize = 14
		btn.TextColor3 = SUBTLE
		btn.AutoButtonColor = false
		btn.Parent = tabBar
		round(btn, 9)
		tabBtns[name] = btn
		table.insert(conns, btn.Activated:Connect(function()
			setTab(name)
		end))
	end

	-- ACTIONS page
	local function makeActionCard(parent: Instance, icon: string, text: string, color: Color3, onClick: () -> ())
		local card = Instance.new("TextButton")
		card.Size = UDim2.new(0, 118, 0, 62)
		card.BackgroundColor3 = CARD
		card.Text = ""
		card.AutoButtonColor = true
		card.Parent = parent
		round(card, 10)
		stroke(card, 1, STROKE)
		local bar = Instance.new("Frame")
		bar.Size = UDim2.new(0, 4, 1, -16)
		bar.Position = UDim2.new(0, 8, 0, 8)
		bar.BackgroundColor3 = color
		bar.BorderSizePixel = 0
		bar.Parent = card
		round(bar, 2)
		local ic = Instance.new("TextLabel")
		ic.BackgroundTransparency = 1
		ic.Position = UDim2.new(0, 18, 0, 8)
		ic.Size = UDim2.new(1, -22, 0, 28)
		ic.Text = icon
		ic.Font = Enum.Font.GothamBold
		ic.TextSize = 22
		ic.TextColor3 = TEXT
		ic.TextXAlignment = Enum.TextXAlignment.Left
		ic.Parent = card
		local tx = label(card, text, 13, TEXT)
		tx.Font = Enum.Font.GothamMedium
		tx.Position = UDim2.new(0, 18, 1, -24)
		tx.Size = UDim2.new(1, -22, 0, 18)
		table.insert(conns, card.Activated:Connect(onClick))
	end

	local function makeGrid(parent: Instance, count: number): Frame
		local perRow = 3
		local rows = math.ceil(count / perRow)
		local frame = Instance.new("Frame")
		frame.BackgroundTransparency = 1
		frame.Size = UDim2.new(1, 0, 0, rows * 62 + (rows - 1) * 8)
		frame.Parent = parent
		local g = Instance.new("UIGridLayout")
		g.CellSize = UDim2.new(0, 118, 0, 62)
		g.CellPadding = UDim2.new(0, 8, 0, 8)
		g.SortOrder = Enum.SortOrder.LayoutOrder
		g.Parent = frame
		return frame
	end

	do
		local page = makePage("Actions")
		local scroll = Instance.new("ScrollingFrame")
		scroll.Size = UDim2.new(1, 0, 1, 0)
		scroll.BackgroundTransparency = 1
		scroll.BorderSizePixel = 0
		scroll.ScrollBarThickness = 5
		scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
		scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
		scroll.Parent = page
		local list = Instance.new("UIListLayout")
		list.SortOrder = Enum.SortOrder.LayoutOrder
		list.Padding = UDim.new(0, 8)
		list.Parent = scroll

		local function section(title: string, actions: { any })
			local hdr = label(scroll, title, 12, SUBTLE)
			hdr.Size = UDim2.new(1, 0, 0, 16)
			local grid = makeGrid(scroll, #actions)
			for _, a in actions do
				makeActionCard(grid, a.icon, a.label, a.color, function()
					send({ action = a.id })
					setStatus(string.format("%s %s → %s (%s)", a.icon, a.label, targetLabel(), INTENSITY_NAMES[intensity]), true)
				end)
			end
		end
		section("MOVEMENT  ·  teleport & swap", MOVE_ACTIONS)
		section("SPEED & STATE", STATE_ACTIONS)

		-- Explicit magnitude box (used by Speed / Launch; blank = intensity tier).
		local amtHdr = label(scroll, "AMOUNT  ·  Speed / Launch / Cooldown% / Size×  (blank = tier)", 12, SUBTLE)
		amtHdr.Size = UDim2.new(1, 0, 0, 16)
		local box = Instance.new("TextBox")
		box.Size = UDim2.new(0, 180, 0, 32)
		box.BackgroundColor3 = CARD
		box.PlaceholderText = "e.g. 120"
		box.PlaceholderColor3 = SUBTLE
		box.Text = ""
		box.ClearTextOnFocus = false
		box.Font = Enum.Font.GothamMedium
		box.TextSize = 14
		box.TextColor3 = TEXT
		box.Parent = scroll
		round(box, 8)
		stroke(box, 1, STROKE)
		amountBox = box

		-- God mode.
		local powHdr = label(scroll, "POWER", 12, SUBTLE)
		powHdr.Size = UDim2.new(1, 0, 0, 16)
		local powGrid = makeGrid(scroll, 2)
		makeActionCard(powGrid, "🛡", "God ON", GREEN, function()
			send({ action = "god", on = true })
			setStatus(string.format("🛡 God ON → %s", targetLabel()), true)
		end)
		makeActionCard(powGrid, "💀", "God OFF", RED, function()
			send({ action = "god", on = false })
			setStatus(string.format("💀 God OFF → %s", targetLabel()))
		end)

		-- Server-wide announcement.
		-- Size: forces the proven Giant / Mini abilities (visual + hitbox + spectator-synced).
		local sizeHdr = label(scroll, "SIZE", 12, SUBTLE)
		sizeHdr.Size = UDim2.new(1, 0, 0, 16)
		local sizeGrid = makeGrid(scroll, 3)
		makeActionCard(sizeGrid, "🦣", "Make Giant", VIOLET, function()
			send({ action = "ability", abilityId = "GiantMode" })
			setStatus(string.format("🦣 Giant → %s", targetLabel()), true)
		end)
		makeActionCard(sizeGrid, "🐜", "Make Tiny", VIOLET, function()
			send({ action = "ability", abilityId = "MiniMode" })
			setStatus(string.format("🐜 Tiny → %s", targetLabel()), true)
		end)
		makeActionCard(sizeGrid, "📐", "Resize [x]", VIOLET, function()
			send({ action = "size" })
			setStatus(string.format("📐 Resize → %s  (AMOUNT = scale, e.g. 2 or 0.5)", targetLabel()), true)
		end)

		-- More: fly / wheels / delete-restore car / give car / ability slots.
		local moreHdr = label(scroll, "MORE  ·  AMOUNT = fly speed · slot count", 12, SUBTLE)
		moreHdr.Size = UDim2.new(1, 0, 0, 16)
		local moreGrid = makeGrid(scroll, 8)
		makeActionCard(moreGrid, "🦅", "Fly [x]", CYAN, function()
			send({ action = "fly" })
			setStatus(string.format("🦅 Fly → %s  (Reset = land)", targetLabel()), true)
		end)
		makeActionCard(moreGrid, "🛞", "Remove Wheels", AMBER, function()
			send({ action = "removeWheels" })
			setStatus(string.format("🛞 wheels off → %s", targetLabel()), true)
		end)
		makeActionCard(moreGrid, "🔧", "Add Wheels", GREEN, function()
			send({ action = "addWheels" })
			setStatus(string.format("🔧 wheels back → %s", targetLabel()), true)
		end)
		makeActionCard(moreGrid, "🚮", "Delete Car", RED, function()
			send({ action = "deleteCar" })
			setStatus(string.format("🚮 car gone → %s  (walk!)", targetLabel()), true)
		end)
		makeActionCard(moreGrid, "🚗", "Restore Car", GREEN, function()
			send({ action = "restoreCar" })
			setStatus(string.format("🚗 car back → %s", targetLabel()), true)
		end)
		makeActionCard(moreGrid, "🏎️", "Give Default", VIOLET, function()
			send({ action = "changeCar", kartId = "Default" })
			setStatus(string.format("🏎️ Default → %s", targetLabel()), true)
		end)
		makeActionCard(moreGrid, "🚙", "Give Heavy", VIOLET, function()
			send({ action = "changeCar", kartId = "Heavy" })
			setStatus(string.format("🚙 Heavy → %s", targetLabel()), true)
		end)
		makeActionCard(moreGrid, "🎰", "Ability Slots", AMBER, function()
			send({ action = "slots" })
			setStatus(string.format("🎰 slots → %s  (AMOUNT = count)", targetLabel()), true)
		end)

		local annHdr = label(scroll, "ANNOUNCEMENT  ·  shown to everyone", 12, SUBTLE)
		annHdr.Size = UDim2.new(1, 0, 0, 16)
		local annRow = Instance.new("Frame")
		annRow.Size = UDim2.new(1, 0, 0, 36)
		annRow.BackgroundTransparency = 1
		annRow.Parent = scroll
		local annBox = Instance.new("TextBox")
		annBox.Size = UDim2.new(1, -120, 1, 0)
		annBox.BackgroundColor3 = CARD
		annBox.PlaceholderText = "Type a message…"
		annBox.PlaceholderColor3 = SUBTLE
		annBox.Text = ""
		annBox.ClearTextOnFocus = false
		annBox.Font = Enum.Font.GothamMedium
		annBox.TextSize = 14
		annBox.TextColor3 = TEXT
		annBox.TextXAlignment = Enum.TextXAlignment.Left
		annBox.Parent = annRow
		round(annBox, 8)
		stroke(annBox, 1, STROKE)
		pad(annBox, 8)
		local annBtn = Instance.new("TextButton")
		annBtn.AnchorPoint = Vector2.new(1, 0.5)
		annBtn.Position = UDim2.new(1, 0, 0.5, 0)
		annBtn.Size = UDim2.new(0, 110, 1, 0)
		annBtn.BackgroundColor3 = MAGENTA
		annBtn.Text = "📢 Send"
		annBtn.Font = Enum.Font.GothamBold
		annBtn.TextSize = 14
		annBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
		annBtn.AutoButtonColor = true
		annBtn.Parent = annRow
		round(annBtn, 8)
		table.insert(conns, annBtn.Activated:Connect(function()
			if #annBox.Text == 0 then
				setStatus("Type a message first", false)
				return
			end
			send({ action = "announce", text = annBox.Text })
			annBox.Text = ""
		end))
	end

	-- ABILITIES page
	do
		local page = makePage("Abilities")
		local scroll = Instance.new("ScrollingFrame")
		scroll.Size = UDim2.new(1, 0, 1, 0)
		scroll.BackgroundTransparency = 1
		scroll.BorderSizePixel = 0
		scroll.ScrollBarThickness = 5
		scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
		scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
		scroll.Parent = page
		local list = Instance.new("UIListLayout")
		list.SortOrder = Enum.SortOrder.LayoutOrder
		list.Padding = UDim.new(0, 8)
		list.Parent = scroll

		-- Grid frame (fixed height from row count) so each section sits in the list.
		local function abilityGrid(count: number): Frame
			local perRow = 3
			local rows = math.ceil(count / perRow)
			local frame = Instance.new("Frame")
			frame.BackgroundTransparency = 1
			frame.Size = UDim2.new(1, 0, 0, rows * 44 + math.max(0, rows - 1) * 8)
			frame.Parent = scroll
			local g = Instance.new("UIGridLayout")
			g.CellSize = UDim2.new(0, 162, 0, 44)
			g.CellPadding = UDim2.new(0, 8, 0, 8)
			g.SortOrder = Enum.SortOrder.LayoutOrder
			g.Parent = frame
			return frame
		end

		local function abilityButton(parent: Instance, id: string, cfg: any, adminOnly: boolean)
			local btn = Instance.new("TextButton")
			btn.BackgroundColor3 = CARD
			btn.Text = string.format("  %s  %s", cfg.Icon, cfg.Name)
			btn.TextXAlignment = Enum.TextXAlignment.Left
			btn.Font = Enum.Font.GothamMedium
			btn.TextSize = 12
			btn.TextColor3 = TEXT
			btn.AutoButtonColor = true
			btn.Parent = parent
			round(btn, 8)
			stroke(btn, 1, (if adminOnly then MAGENTA else STROKE))
			table.insert(conns, btn.Activated:Connect(function()
				send({ action = "ability", abilityId = id })
				setStatus(string.format("⚡ %s → %s", cfg.Name, targetLabel()), true)
			end))
		end

		local function abilitySection(title: string, ids: { string }, adminOnly: boolean)
			if #ids == 0 then return end
			local hdr = label(scroll, title, 12, (if adminOnly then MAGENTA else SUBTLE))
			hdr.Size = UDim2.new(1, 0, 0, 16)
			local grid = abilityGrid(#ids)
			for _, id in ids do
				local cfg = AbilityConfigs.get(id)
				if cfg then abilityButton(grid, id, cfg, adminOnly) end
			end
		end

		abilitySection("NORMAL ABILITIES", AbilityConfigs.playerIds(), false)
		abilitySection("ADMIN ABILITIES  ·  force-only", AbilityConfigs.adminIds(), true)
	end

	-- COMBOS page
	do
		local page = makePage("Combos")
		local scroll = Instance.new("ScrollingFrame")
		scroll.Size = UDim2.new(1, 0, 1, 0)
		scroll.BackgroundTransparency = 1
		scroll.BorderSizePixel = 0
		scroll.ScrollBarThickness = 5
		scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
		scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
		scroll.Parent = page
		local l = Instance.new("UIListLayout")
		l.SortOrder = Enum.SortOrder.LayoutOrder
		l.Padding = UDim.new(0, 8)
		l.Parent = scroll
		for idx, combo in COMBOS do
			local btn = Instance.new("TextButton")
			btn.Size = UDim2.new(1, 0, 0, 52)
			btn.BackgroundColor3 = Color3.fromRGB(44, 28, 38)
			btn.Text = ""
			btn.LayoutOrder = idx
			btn.AutoButtonColor = true
			btn.Parent = scroll
			round(btn, 10)
			stroke(btn, 1, Color3.fromRGB(90, 50, 70))
			local name = label(btn, string.format("%s  %s", combo.icon, combo.name), 15, Color3.fromRGB(255, 224, 232))
			name.Position = UDim2.new(0, 14, 0, 8)
			name.Size = UDim2.new(1, -20, 0, 18)
			local seqLbl = label(btn, table.concat(combo.seq, "  →  "), 12, SUBTLE)
			seqLbl.Font = Enum.Font.GothamMedium
			seqLbl.Position = UDim2.new(0, 14, 1, -22)
			seqLbl.Size = UDim2.new(1, -20, 0, 16)
			table.insert(conns, btn.Activated:Connect(function()
				send({ action = "combo", seq = combo.seq })
				setStatus(string.format("🌀 %s → %s", combo.name, targetLabel()), true)
			end))
		end
	end

	setTab("Actions")

	-- Target rows
	local function makeTargetRow(value: number | string, displayName: string, userId: number?, order: number)
		local row = Instance.new("TextButton")
		row.Size = UDim2.new(1, 0, 0, 42)
		row.BackgroundColor3 = if value == selectedTarget then CARD_SEL else CARD
		row.Text = ""
		row.AutoButtonColor = false
		row.LayoutOrder = order
		row.Parent = targetScroll
		round(row, 9)
		stroke(row, 1.5, if value == selectedTarget then MAGENTA else STROKE)

		if userId then
			local img = Instance.new("ImageLabel")
			img.AnchorPoint = Vector2.new(0, 0.5)
			img.Position = UDim2.new(0, 6, 0.5, 0)
			img.Size = UDim2.new(0, 32, 0, 32)
			img.BackgroundColor3 = Color3.fromRGB(40, 42, 56)
			img.Image = string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=48&h=48", userId)
			img.Parent = row
			round(img, 8)
		else
			local glyph = Instance.new("TextLabel")
			glyph.AnchorPoint = Vector2.new(0, 0.5)
			glyph.Position = UDim2.new(0, 6, 0.5, 0)
			glyph.Size = UDim2.new(0, 32, 0, 32)
			glyph.BackgroundTransparency = 1
			glyph.Text = "🌐"
			glyph.TextSize = 22
			glyph.Parent = row
		end

		local nameLbl = label(row, displayName, 14, TEXT)
		nameLbl.Font = Enum.Font.GothamMedium
		nameLbl.AnchorPoint = Vector2.new(0, 0.5)
		nameLbl.Position = UDim2.new(0, 46, 0.5, 0)
		nameLbl.Size = UDim2.new(1, -52, 1, 0)

		table.insert(conns, row.Activated:Connect(function()
			selectedTarget = value
			refreshTargets()
			subLbl.Text = "Target: " .. targetLabel()
			setStatus("Target: " .. targetLabel())
		end))
	end

	refreshTargets = function()
		for _, child in targetScroll:GetChildren() do
			if child:IsA("GuiObject") then child:Destroy() end
		end
		makeTargetRow(EVERYONE, "EVERYONE", nil, 0)
		local order = 1
		for _, p in Players:GetPlayers() do
			makeTargetRow(p.UserId, p.DisplayName, p.UserId, order)
			order += 1
		end
		subLbl.Text = "Target: " .. targetLabel()
	end
	refreshTargets()
	refreshIntensity()
	table.insert(conns, Players.PlayerAdded:Connect(function()
		if selectedTarget ~= EVERYONE and not Players:GetPlayerByUserId(selectedTarget :: number) then
			selectedTarget = EVERYONE
		end
		refreshTargets()
	end))
	table.insert(conns, Players.PlayerRemoving:Connect(function(left)
		if selectedTarget == left.UserId then selectedTarget = EVERYONE end
		task.defer(refreshTargets)
	end))

	-- Open / close + admin gate
	local function setOpen(open: boolean)
		window.Visible = open
		if open then subLbl.Text = "Target: " .. targetLabel() end
	end
	table.insert(conns, toggleBtn.Activated:Connect(function() MenuManager.toggle("AdminPanel") end))
	table.insert(conns, closeBtn.Activated:Connect(function() MenuManager.close("AdminPanel") end))

	-- Server feedback: AdminActions relays a one-line summary of each request.
	local function bindResult()
		local r = findRemote("AdminActionResult")
		if not r then return false end
		table.insert(conns, r.OnClientEvent:Connect(function(msg, good)
			if type(msg) == "string" then setStatus(msg, good == true) end
		end))
		return true
	end
	if not bindResult() then
		local events = ReplicatedStorage:FindFirstChild("Events")
		if events then
			local addConn: RBXScriptConnection
			addConn = events.ChildAdded:Connect(function(child)
				if child:IsA("RemoteEvent") and child.Name == "AdminActionResult" then
					addConn:Disconnect()
					bindResult()
				end
			end)
			table.insert(conns, addConn)
		end
	end

	local function applyAdminState()
		local isAdmin = player:GetAttribute("IsAdmin") == true
		gui.Enabled = isAdmin
		if isAdmin then
			MenuManager.register("AdminPanel", { key = TOGGLE_KEY, group = "panel", setOpen = setOpen })
		else
			setOpen(false)
			MenuManager.unregister("AdminPanel")
		end
	end
	applyAdminState()
	table.insert(conns, player:GetAttributeChangedSignal("IsAdmin"):Connect(applyAdminState))

	return {
		detach = function()
			MenuManager.unregister("AdminPanel")
			for _, c in conns do c:Disconnect() end
			conns = {}
			if gui and gui.Parent then gui:Destroy() end
		end,
	}
end

return AdminPanel
