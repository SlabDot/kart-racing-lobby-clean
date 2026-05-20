-- Admin panel UI. Tabbed layout with a shared target picker. Built in code so
-- there's no sibling rbxlx to maintain. Only renders if the server confirms
-- admin status. Toggle with F2.
--
-- Layout:
--   ┌─────────────┬──────────────────────────────────┐
--   │  Sidebar    │  Target picker (shared)          │
--   │  ──────     │  ───────────────────────────     │
--   │  Data       │                                  │
--   │  Stats      │  Active tab content              │
--   │  Movement   │                                  │
--   │  Abilities  │                                  │
--   │  Misc       │                                  │
--   ├─────────────┴──────────────────────────────────┤
--   │  Log strip (always visible)                    │
--   └────────────────────────────────────────────────┘
--
-- Every action just fires Remotes.AdminAction; server re-validates admin on
-- each call so the client UI is purely cosmetic.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")

local Remotes = require(ReplicatedStorage.Shared.Remotes)

local screenGui = script.Parent
screenGui.Enabled = false
screenGui.IgnoreGuiInset = true

local TOGGLE_KEY = Enum.KeyCode.F2
local localPlayer = Players.LocalPlayer

local C = {
	bg          = Color3.fromRGB(16, 18, 24),
	panel       = Color3.fromRGB(24, 28, 36),
	row         = Color3.fromRGB(32, 38, 48),
	rowHover    = Color3.fromRGB(42, 50, 64),
	accent      = Color3.fromRGB(115, 175, 255),
	accentDark  = Color3.fromRGB(60, 110, 200),
	danger      = Color3.fromRGB(235, 95, 95),
	dangerDark  = Color3.fromRGB(170, 50, 50),
	ok          = Color3.fromRGB(120, 220, 150),
	text        = Color3.fromRGB(240, 244, 252),
	muted       = Color3.fromRGB(140, 152, 170),
	border      = Color3.fromRGB(50, 60, 76),
	tabActive   = Color3.fromRGB(36, 44, 58),
}

local function corner(p, r) local c = Instance.new("UICorner"); c.CornerRadius = UDim.new(0, r or 6); c.Parent = p; return c end
local function stroke(p, color, thick) local s = Instance.new("UIStroke"); s.Color = color or C.border; s.Thickness = thick or 1; s.Parent = p; return s end
local function pad(p, l, t, r, b)
	local u = Instance.new("UIPadding")
	u.PaddingLeft   = UDim.new(0, l or 0)
	u.PaddingTop    = UDim.new(0, t or l or 0)
	u.PaddingRight  = UDim.new(0, r or l or 0)
	u.PaddingBottom = UDim.new(0, b or t or l or 0)
	u.Parent = p
	return u
end
local function hoverFx(btn, base, hover)
	btn.MouseEnter:Connect(function() TweenService:Create(btn, TweenInfo.new(0.12), {BackgroundColor3 = hover}):Play() end)
	btn.MouseLeave:Connect(function() TweenService:Create(btn, TweenInfo.new(0.12), {BackgroundColor3 = base}):Play() end)
end

-- ── Root ──────────────────────────────────────────────────────────────────

local root = Instance.new("Frame")
root.Name = "Root"
root.Size = UDim2.new(0, 560, 0, 460)
root.Position = UDim2.new(0.5, -280, 0.5, -230)
root.BackgroundColor3 = C.bg
root.BorderSizePixel = 0
root.Active = true
root.Draggable = true
root.Parent = screenGui
corner(root, 12)
stroke(root, C.border, 1)

-- Header
local header = Instance.new("Frame")
header.Size = UDim2.new(1, 0, 0, 44)
header.BackgroundColor3 = C.panel
header.BorderSizePixel = 0
header.Parent = root
corner(header, 12)

-- Round only top of header
local headerMask = Instance.new("Frame")
headerMask.Size = UDim2.new(1, 0, 0, 12)
headerMask.Position = UDim2.new(0, 0, 1, -12)
headerMask.BackgroundColor3 = C.panel
headerMask.BorderSizePixel = 0
headerMask.ZIndex = 0
headerMask.Parent = header

local titleDot = Instance.new("Frame")
titleDot.Size = UDim2.new(0, 8, 0, 8)
titleDot.Position = UDim2.new(0, 16, 0.5, -4)
titleDot.BackgroundColor3 = C.ok
titleDot.BorderSizePixel = 0
titleDot.Parent = header
corner(titleDot, 4)

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -90, 1, 0)
title.Position = UDim2.new(0, 32, 0, 0)
title.BackgroundTransparency = 1
title.Text = "Admin Panel"
title.TextColor3 = C.text
title.TextXAlignment = Enum.TextXAlignment.Left
title.Font = Enum.Font.GothamBold
title.TextSize = 15
title.Parent = header

local subTitle = Instance.new("TextLabel")
subTitle.Size = UDim2.new(0, 160, 1, 0)
subTitle.Position = UDim2.new(1, -200, 0, 0)
subTitle.BackgroundTransparency = 1
subTitle.Text = "F2 to toggle"
subTitle.TextColor3 = C.muted
subTitle.TextXAlignment = Enum.TextXAlignment.Right
subTitle.Font = Enum.Font.Gotham
subTitle.TextSize = 11
subTitle.Parent = header

local closeBtn = Instance.new("TextButton")
closeBtn.Size = UDim2.new(0, 28, 0, 28)
closeBtn.Position = UDim2.new(1, -36, 0.5, -14)
closeBtn.BackgroundColor3 = C.row
closeBtn.Text = "✕"
closeBtn.TextColor3 = C.text
closeBtn.Font = Enum.Font.GothamBold
closeBtn.TextSize = 12
closeBtn.BorderSizePixel = 0
closeBtn.Parent = header
corner(closeBtn, 6)
hoverFx(closeBtn, C.row, C.danger)
closeBtn.MouseButton1Click:Connect(function() screenGui.Enabled = false end)

-- ── Body wrapper (sidebar + content) ──────────────────────────────────────

local bodyWrap = Instance.new("Frame")
bodyWrap.Size = UDim2.new(1, 0, 1, -44 - 110)
bodyWrap.Position = UDim2.new(0, 0, 0, 44)
bodyWrap.BackgroundTransparency = 1
bodyWrap.Parent = root

-- Sidebar
local sidebar = Instance.new("Frame")
sidebar.Size = UDim2.new(0, 140, 1, 0)
sidebar.BackgroundColor3 = C.panel
sidebar.BorderSizePixel = 0
sidebar.Parent = bodyWrap
pad(sidebar, 10, 10, 8, 10)

local sideLayout = Instance.new("UIListLayout")
sideLayout.SortOrder = Enum.SortOrder.LayoutOrder
sideLayout.Padding = UDim.new(0, 4)
sideLayout.Parent = sidebar

-- Content area
local content = Instance.new("Frame")
content.Size = UDim2.new(1, -140, 1, 0)
content.Position = UDim2.new(0, 140, 0, 0)
content.BackgroundTransparency = 1
content.Parent = bodyWrap
pad(content, 14, 12, 14, 12)

local contentLayout = Instance.new("UIListLayout")
contentLayout.SortOrder = Enum.SortOrder.LayoutOrder
contentLayout.Padding = UDim.new(0, 10)
contentLayout.Parent = content

-- ── Shared target picker (lives in content, above tab body) ───────────────

local targetCard = Instance.new("Frame")
targetCard.Size = UDim2.new(1, 0, 0, 60)
targetCard.BackgroundColor3 = C.panel
targetCard.BorderSizePixel = 0
targetCard.LayoutOrder = 0
targetCard.Parent = content
corner(targetCard, 8)
pad(targetCard, 10)

local targetLabel = Instance.new("TextLabel")
targetLabel.Size = UDim2.new(1, 0, 0, 14)
targetLabel.BackgroundTransparency = 1
targetLabel.Text = "TARGET"
targetLabel.TextColor3 = C.muted
targetLabel.TextXAlignment = Enum.TextXAlignment.Left
targetLabel.Font = Enum.Font.GothamBold
targetLabel.TextSize = 10
targetLabel.Parent = targetCard

local targetRow = Instance.new("Frame")
targetRow.Size = UDim2.new(1, 0, 0, 28)
targetRow.Position = UDim2.new(0, 0, 0, 16)
targetRow.BackgroundTransparency = 1
targetRow.Parent = targetCard
local targetRowLayout = Instance.new("UIListLayout")
targetRowLayout.FillDirection = Enum.FillDirection.Horizontal
targetRowLayout.Padding = UDim.new(0, 6)
targetRowLayout.SortOrder = Enum.SortOrder.LayoutOrder
targetRowLayout.Parent = targetRow

local targetInput = Instance.new("TextBox")
targetInput.Size = UDim2.new(1, -200, 1, 0)
targetInput.BackgroundColor3 = C.row
targetInput.BorderSizePixel = 0
targetInput.PlaceholderText = "Player name, 'me', or 'all'"
targetInput.PlaceholderColor3 = C.muted
targetInput.Text = "me"
targetInput.TextColor3 = C.text
targetInput.Font = Enum.Font.Gotham
targetInput.TextSize = 13
targetInput.ClearTextOnFocus = false
targetInput.LayoutOrder = 1
targetInput.Parent = targetRow
corner(targetInput, 6)
pad(targetInput, 10)

local function quickBtn(label, layoutOrder, color)
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(0, 60, 1, 0)
	b.BackgroundColor3 = color or C.row
	b.BorderSizePixel = 0
	b.Text = label
	b.TextColor3 = C.text
	b.Font = Enum.Font.GothamBold
	b.TextSize = 12
	b.LayoutOrder = layoutOrder
	b.Parent = targetRow
	corner(b, 6)
	hoverFx(b, color or C.row, C.rowHover)
	return b
end

local meBtn  = quickBtn("Me", 2)
local allBtn = quickBtn("All", 3)
local nextBtn = quickBtn("Cycle", 4)

meBtn.MouseButton1Click:Connect(function() targetInput.Text = "me" end)
allBtn.MouseButton1Click:Connect(function() targetInput.Text = "all" end)

local function getTarget()
	local s = targetInput.Text
	if s == nil or s == "" then return "me" end
	return s
end

local function cycleTarget()
	-- Move to the next online player not equal to current name.
	local list = Players:GetPlayers()
	table.sort(list, function(a, b) return a.Name < b.Name end)
	local current = targetInput.Text
	local idx = 1
	for i, p in ipairs(list) do
		if p.Name == current then idx = i + 1; break end
	end
	if idx > #list then idx = 1 end
	if list[idx] then targetInput.Text = list[idx].Name end
end
nextBtn.MouseButton1Click:Connect(cycleTarget)

-- ── Tab pages container ──────────────────────────────────────────────────

local pageHost = Instance.new("Frame")
pageHost.Size = UDim2.new(1, 0, 1, -70)
pageHost.BackgroundTransparency = 1
pageHost.LayoutOrder = 1
pageHost.Parent = content
pageHost.ClipsDescendants = true

local pages: { [string]: Frame } = {}
local tabButtons: { [string]: TextButton } = {}
local currentTab = nil

local function makePage(name)
	local p = Instance.new("ScrollingFrame")
	p.Size = UDim2.new(1, 0, 1, 0)
	p.BackgroundTransparency = 1
	p.BorderSizePixel = 0
	p.ScrollBarThickness = 3
	p.ScrollBarImageColor3 = C.border
	p.CanvasSize = UDim2.new(0, 0, 0, 0)
	p.AutomaticCanvasSize = Enum.AutomaticSize.Y
	p.Visible = false
	p.Parent = pageHost
	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 8)
	layout.Parent = p
	pages[name] = p
	return p
end

local function setTab(name)
	if currentTab == name then return end
	if currentTab and pages[currentTab] then pages[currentTab].Visible = false end
	if currentTab and tabButtons[currentTab] then
		TweenService:Create(tabButtons[currentTab], TweenInfo.new(0.12), {BackgroundColor3 = C.panel}):Play()
		local lbl = tabButtons[currentTab]:FindFirstChild("Label")
		if lbl then lbl.TextColor3 = C.muted end
	end
	currentTab = name
	if pages[name] then pages[name].Visible = true end
	if tabButtons[name] then
		TweenService:Create(tabButtons[name], TweenInfo.new(0.12), {BackgroundColor3 = C.tabActive}):Play()
		local lbl = tabButtons[name]:FindFirstChild("Label")
		if lbl then lbl.TextColor3 = C.text end
	end
end

local function makeTab(name, order)
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(1, 0, 0, 32)
	b.BackgroundColor3 = C.panel
	b.BorderSizePixel = 0
	b.Text = ""
	b.AutoButtonColor = false
	b.LayoutOrder = order
	b.Parent = sidebar
	corner(b, 6)

	local lbl = Instance.new("TextLabel")
	lbl.Name = "Label"
	lbl.Size = UDim2.new(1, -12, 1, 0)
	lbl.Position = UDim2.new(0, 12, 0, 0)
	lbl.BackgroundTransparency = 1
	lbl.Text = name
	lbl.TextColor3 = C.muted
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Font = Enum.Font.GothamBold
	lbl.TextSize = 12
	lbl.Parent = b

	b.MouseButton1Click:Connect(function() setTab(name) end)
	tabButtons[name] = b
	makePage(name)
	return b
end

-- ── Page-building helpers ────────────────────────────────────────────────

local function actionBtn(parent, label, danger, layoutOrder)
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(1, 0, 0, 34)
	local base = danger and C.danger or C.accent
	local dark = danger and C.dangerDark or C.accentDark
	b.BackgroundColor3 = base
	b.BorderSizePixel = 0
	b.Text = label
	b.TextColor3 = Color3.fromRGB(12, 14, 20)
	b.Font = Enum.Font.GothamBold
	b.TextSize = 13
	b.AutoButtonColor = false
	b.LayoutOrder = layoutOrder or 1
	b.Parent = parent
	corner(b, 6)
	hoverFx(b, base, dark)
	return b
end

local function inputBox(parent, placeholder, layoutOrder)
	local t = Instance.new("TextBox")
	t.Size = UDim2.new(1, 0, 0, 30)
	t.BackgroundColor3 = C.row
	t.BorderSizePixel = 0
	t.PlaceholderText = placeholder
	t.PlaceholderColor3 = C.muted
	t.Text = ""
	t.TextColor3 = C.text
	t.Font = Enum.Font.Gotham
	t.TextSize = 13
	t.ClearTextOnFocus = false
	t.LayoutOrder = layoutOrder or 1
	t.Parent = parent
	corner(t, 6)
	pad(t, 8)
	return t
end

local function hRow(parent, layoutOrder, height)
	local r = Instance.new("Frame")
	r.Size = UDim2.new(1, 0, 0, height or 34)
	r.BackgroundTransparency = 1
	r.LayoutOrder = layoutOrder or 1
	r.Parent = parent
	local h = Instance.new("UIListLayout")
	h.FillDirection = Enum.FillDirection.Horizontal
	h.SortOrder = Enum.SortOrder.LayoutOrder
	h.Padding = UDim.new(0, 6)
	h.Parent = r
	return r
end

local function sectionHeader(parent, text, layoutOrder)
	local l = Instance.new("TextLabel")
	l.Size = UDim2.new(1, 0, 0, 14)
	l.BackgroundTransparency = 1
	l.Text = text
	l.TextColor3 = C.muted
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.Font = Enum.Font.GothamBold
	l.TextSize = 10
	l.LayoutOrder = layoutOrder or 1
	l.Parent = parent
	return l
end

-- ── Build tabs ────────────────────────────────────────────────────────────

makeTab("Data",      1)
makeTab("Stats",     2)
makeTab("Movement",  3)
makeTab("Abilities", 4)
makeTab("Misc",      5)

local function fire(action, ...)
	Remotes.AdminAction:FireServer(action, ...)
end

-- DATA tab — destructive ops live alone
do
	local p = pages["Data"]
	sectionHeader(p, "RESET DATA (wipes + kicks)", 1)
	local resetSelf = actionBtn(p, "Reset Selected Target", true, 2)
	local resetAll = actionBtn(p, "Reset ALL Players", true, 3)
	resetSelf.MouseButton1Click:Connect(function() fire("reset", getTarget()) end)
	resetAll.MouseButton1Click:Connect(function() fire("reset", "all") end)

	sectionHeader(p, "TUTORIAL", 4)
	local tutBtn = actionBtn(p, "Re-fire Tutorial", false, 5)
	tutBtn.MouseButton1Click:Connect(function() fire("tutorial", getTarget()) end)
end

-- STATS tab — cash + rebirths
do
	local p = pages["Stats"]
	sectionHeader(p, "CASH", 1)
	local cashRow = hRow(p, 2)
	local cashAmt = inputBox(cashRow, "Amount", 1); cashAmt.Size = UDim2.new(0.65, -3, 1, 0)
	local cashBtn = actionBtn(cashRow, "Set Cash", false, 2); cashBtn.Size = UDim2.new(0.35, -3, 1, 0)
	cashBtn.MouseButton1Click:Connect(function()
		local n = tonumber(cashAmt.Text); if not n then return end
		fire("cash", getTarget(), n)
	end)

	sectionHeader(p, "REBIRTHS", 3)
	local rbRow = hRow(p, 4)
	local rbAmt = inputBox(rbRow, "Amount", 1); rbAmt.Size = UDim2.new(0.65, -3, 1, 0)
	local rbBtn = actionBtn(rbRow, "Set Rebirths", false, 2); rbBtn.Size = UDim2.new(0.35, -3, 1, 0)
	rbBtn.MouseButton1Click:Connect(function()
		local n = tonumber(rbAmt.Text); if not n then return end
		fire("rebirths", getTarget(), n)
	end)
end

-- MOVEMENT tab — goto/bring/tp/fly
do
	local p = pages["Movement"]
	sectionHeader(p, "TELEPORT", 1)
	local tpRow1 = hRow(p, 2)
	local gotoBtn  = actionBtn(tpRow1, "Goto Target",  false, 1); gotoBtn.Size  = UDim2.new(0.5, -3, 1, 0)
	local bringBtn = actionBtn(tpRow1, "Bring Target", false, 2); bringBtn.Size = UDim2.new(0.5, -3, 1, 0)
	gotoBtn.MouseButton1Click:Connect(function() fire("goto", getTarget()) end)
	bringBtn.MouseButton1Click:Connect(function() fire("bring", getTarget()) end)

	sectionHeader(p, "TP (A → B)", 3)
	local tpRow2 = hRow(p, 4)
	local aBox = inputBox(tpRow2, "From", 1); aBox.Size = UDim2.new(0.35, -3, 1, 0)
	local bBox = inputBox(tpRow2, "To",   2); bBox.Size = UDim2.new(0.35, -3, 1, 0)
	local tpBtn = actionBtn(tpRow2, "Teleport", false, 3); tpBtn.Size = UDim2.new(0.3, -3, 1, 0)
	tpBtn.MouseButton1Click:Connect(function()
		if aBox.Text == "" or bBox.Text == "" then return end
		fire("tp", aBox.Text, bBox.Text)
	end)

	sectionHeader(p, "FLY", 5)
	local flyRow = hRow(p, 6)
	local flyOn  = actionBtn(flyRow, "Toggle Fly", false, 1); flyOn.Size  = UDim2.new(0.5, -3, 1, 0)
	local flyOff = actionBtn(flyRow, "Unfly",      true,  2); flyOff.Size = UDim2.new(0.5, -3, 1, 0)
	flyOn.MouseButton1Click:Connect(function() fire("fly", getTarget()) end)
	flyOff.MouseButton1Click:Connect(function() fire("unfly", getTarget()) end)
end

-- ABILITIES tab — speed/jump/heal
do
	local p = pages["Abilities"]
	sectionHeader(p, "WALK SPEED (default 16)", 1)
	local spRow = hRow(p, 2)
	local spAmt = inputBox(spRow, "WalkSpeed", 1); spAmt.Size = UDim2.new(0.65, -3, 1, 0)
	local spBtn = actionBtn(spRow, "Set", false, 2); spBtn.Size = UDim2.new(0.35, -3, 1, 0)
	spBtn.MouseButton1Click:Connect(function()
		local n = tonumber(spAmt.Text); if not n then return end
		fire("speed", getTarget(), n)
	end)

	sectionHeader(p, "JUMP POWER (default 50)", 3)
	local jpRow = hRow(p, 4)
	local jpAmt = inputBox(jpRow, "JumpPower", 1); jpAmt.Size = UDim2.new(0.65, -3, 1, 0)
	local jpBtn = actionBtn(jpRow, "Set", false, 2); jpBtn.Size = UDim2.new(0.35, -3, 1, 0)
	jpBtn.MouseButton1Click:Connect(function()
		local n = tonumber(jpAmt.Text); if not n then return end
		fire("jump", getTarget(), n)
	end)

	sectionHeader(p, "HEALTH", 5)
	local healBtn = actionBtn(p, "Full Heal", false, 6)
	healBtn.MouseButton1Click:Connect(function() fire("heal", getTarget()) end)
end

-- MISC tab — playtime/kick/help
do
	local p = pages["Misc"]
	sectionHeader(p, "PLAYTIME", 1)
	local ptBtn = actionBtn(p, "Show Playtime", false, 2)
	ptBtn.MouseButton1Click:Connect(function() fire("playtime", getTarget()) end)

	sectionHeader(p, "MODERATION", 3)
	local kickBtn = actionBtn(p, "Kick Target", true, 4)
	kickBtn.MouseButton1Click:Connect(function()
		if getTarget() == "me" or getTarget() == "all" then return end
		fire("kick", getTarget())
	end)

	sectionHeader(p, "HELP", 5)
	local helpBtn = actionBtn(p, "Print Commands to Log", false, 6)
	helpBtn.MouseButton1Click:Connect(function() fire("help") end)
end

setTab("Data")

-- ── Log strip (bottom, always visible) ───────────────────────────────────

local logWrap = Instance.new("Frame")
logWrap.Size = UDim2.new(1, 0, 0, 110)
logWrap.Position = UDim2.new(0, 0, 1, -110)
logWrap.BackgroundColor3 = C.panel
logWrap.BorderSizePixel = 0
logWrap.Parent = root
pad(logWrap, 12, 8, 12, 12)

local logHeader = Instance.new("TextLabel")
logHeader.Size = UDim2.new(1, 0, 0, 14)
logHeader.BackgroundTransparency = 1
logHeader.Text = "LOG"
logHeader.TextColor3 = C.muted
logHeader.TextXAlignment = Enum.TextXAlignment.Left
logHeader.Font = Enum.Font.GothamBold
logHeader.TextSize = 10
logHeader.Parent = logWrap

local logScroll = Instance.new("ScrollingFrame")
logScroll.Size = UDim2.new(1, 0, 1, -16)
logScroll.Position = UDim2.new(0, 0, 0, 16)
logScroll.BackgroundColor3 = C.bg
logScroll.BorderSizePixel = 0
logScroll.ScrollBarThickness = 3
logScroll.ScrollBarImageColor3 = C.border
logScroll.CanvasSize = UDim2.new(0, 0, 0, 0)
logScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
logScroll.Parent = logWrap
corner(logScroll, 6)
pad(logScroll, 8)

local logBox = Instance.new("TextLabel")
logBox.Size = UDim2.new(1, 0, 0, 0)
logBox.AutomaticSize = Enum.AutomaticSize.Y
logBox.BackgroundTransparency = 1
logBox.Text = ""
logBox.TextColor3 = C.text
logBox.TextXAlignment = Enum.TextXAlignment.Left
logBox.TextYAlignment = Enum.TextYAlignment.Top
logBox.TextWrapped = true
logBox.Font = Enum.Font.Code
logBox.TextSize = 12
logBox.RichText = true
logBox.Parent = logScroll

local logLines = {}
local MAX_LOG_LINES = 50

local function timeTag()
	local sec = math.floor(tick() % 86400)
	local h = math.floor(sec / 3600)
	local m = math.floor((sec % 3600) / 60)
	local s = sec % 60
	return string.format("%02d:%02d:%02d", h, m, s)
end

local function appendLog(msg)
	local stamp = timeTag()
	for line in tostring(msg):gmatch("[^\n]+") do
		table.insert(logLines,
			string.format("<font color=\"#7C8AA6\">%s</font>  %s", stamp, line))
	end
	while #logLines > MAX_LOG_LINES do table.remove(logLines, 1) end
	logBox.Text = table.concat(logLines, "\n")
	-- Auto-scroll to bottom on next frame after CanvasSize updates.
	task.defer(function()
		logScroll.CanvasPosition = Vector2.new(0, logScroll.AbsoluteCanvasSize.Y)
	end)
end

Remotes.AdminNotify.OnClientEvent:Connect(appendLog)

-- ── Gate on admin status ──────────────────────────────────────────────────

local function checkAdmin()
	for _ = 1, 10 do
		local ok, result = pcall(function() return Remotes.AdminIsAdmin:InvokeServer() end)
		if ok then return result == true end
		task.wait(0.5)
	end
	return false
end

if not checkAdmin() then
	screenGui:Destroy()
	return
end

UserInputService.InputBegan:Connect(function(input, processed)
	if processed then return end
	if input.KeyCode == TOGGLE_KEY then
		screenGui.Enabled = not screenGui.Enabled
	end
end)

screenGui.Enabled = true
appendLog("Admin panel ready — uid=" .. localPlayer.UserId .. " (F2 to toggle)")
