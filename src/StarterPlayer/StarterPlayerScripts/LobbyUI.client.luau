--!nonstrict
-- LobbyUI: HUD shown while a player is in a PartyLobby. Placeholder visuals
-- (plain Roblox UI primitives) but split into clear sections.

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Net      = require(Packages.Net)

local Remotes = Net.Define("PartyLobby", {
	Action   = "RE",
	State    = "RE",
	Lobbies  = "RF",
	GetState = "RF",
})

local player = Players.LocalPlayer
local gui = Instance.new("ScreenGui")
gui.Name = "LobbyUI"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.Parent = player:WaitForChild("PlayerGui")

local PALETTE = {
	bg       = Color3.fromRGB(18, 20, 28),
	panel    = Color3.fromRGB(28, 30, 42),
	subPanel = Color3.fromRGB(38, 42, 56),
	border   = Color3.fromRGB(60, 66, 88),
	accent   = Color3.fromRGB(120, 160, 240),
	success  = Color3.fromRGB(80, 180, 120),
	danger   = Color3.fromRGB(220, 90, 90),
	muted    = Color3.fromRGB(160, 165, 185),
	text     = Color3.fromRGB(240, 242, 250),
}

local function applyCorner(inst, r) local c = Instance.new("UICorner"); c.CornerRadius = UDim.new(0, r or 8); c.Parent = inst end
local function applyStroke(inst, color, thickness)
	local s = Instance.new("UIStroke")
	s.Color = color or PALETTE.border
	s.Thickness = thickness or 1
	s.Parent = inst
end
local function applyPadding(inst, n)
	local p = Instance.new("UIPadding")
	p.PaddingTop, p.PaddingBottom, p.PaddingLeft, p.PaddingRight = UDim.new(0, n), UDim.new(0, n), UDim.new(0, n), UDim.new(0, n)
	p.Parent = inst
end

local function makeText(parent, props)
	local t = Instance.new("TextLabel")
	t.BackgroundTransparency = 1
	t.TextColor3 = PALETTE.text
	t.Font = Enum.Font.Gotham
	t.TextXAlignment = Enum.TextXAlignment.Left
	t.TextYAlignment = Enum.TextYAlignment.Center
	for k, v in pairs(props) do t[k] = v end
	t.Parent = parent
	return t
end

local function makeButton(parent, text, color, props)
	local b = Instance.new("TextButton")
	b.AutoButtonColor = true
	b.BackgroundColor3 = color
	b.TextColor3 = PALETTE.text
	b.Font = Enum.Font.GothamBold
	b.TextSize = 16
	b.Text = text
	b.BorderSizePixel = 0
	if props then for k, v in pairs(props) do b[k] = v end end
	b.Parent = parent
	applyCorner(b, 6)
	return b
end

-- ===============================================================
-- Idle hint (no lobby) — small floating tip; players join via pads.
-- ===============================================================
local hint = Instance.new("Frame")
hint.Name = "IdleHint"
hint.AnchorPoint = Vector2.new(0.5, 1)
hint.Position = UDim2.new(0.5, 0, 1, -28)
hint.Size = UDim2.fromOffset(360, 50)
hint.BackgroundColor3 = PALETTE.panel
hint.BackgroundTransparency = 0.15
hint.BorderSizePixel = 0
hint.Parent = gui
applyCorner(hint, 10)
applyStroke(hint, PALETTE.border, 1)

local hintText = makeText(hint, {
	Size = UDim2.fromScale(1, 1),
	Position = UDim2.fromScale(0, 0),
	TextXAlignment = Enum.TextXAlignment.Center,
	Font = Enum.Font.Gotham,
	TextSize = 15,
	TextColor3 = PALETTE.muted,
	Text = "Walk into a colored zone pad to join a lobby",
})

-- ===============================================================
-- Lobby panel
-- ===============================================================
local panel = Instance.new("Frame")
panel.Name = "Lobby"
panel.AnchorPoint = Vector2.new(0.5, 0.5)
panel.Position = UDim2.fromScale(0.5, 0.5)
panel.Size = UDim2.fromOffset(480, 520)
panel.BackgroundColor3 = PALETTE.bg
panel.BorderSizePixel = 0
panel.Visible = false
panel.Parent = gui
applyCorner(panel, 14)
applyStroke(panel, PALETTE.border, 1)

local layout = Instance.new("UIListLayout")
layout.Padding = UDim.new(0, 12)
layout.SortOrder = Enum.SortOrder.LayoutOrder
layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
layout.Parent = panel
applyPadding(panel, 16)

-- --- Header ---------------------------------------------------------------
local header = Instance.new("Frame")
header.Name = "Header"
header.Size = UDim2.new(1, 0, 0, 56)
header.BackgroundTransparency = 1
header.LayoutOrder = 1
header.Parent = panel

local title = makeText(header, {
	Size = UDim2.new(1, 0, 0, 28),
	Position = UDim2.new(0, 0, 0, 0),
	Font = Enum.Font.GothamBlack,
	TextSize = 22,
	Text = "LOBBY",
	TextXAlignment = Enum.TextXAlignment.Left,
})
local subtitle = makeText(header, {
	Size = UDim2.new(1, 0, 0, 18),
	Position = UDim2.new(0, 0, 0, 30),
	Font = Enum.Font.Gotham,
	TextSize = 13,
	TextColor3 = PALETTE.muted,
	Text = "Leader: --",
})

-- --- Countdown / status ---------------------------------------------------
local statusBox = Instance.new("Frame")
statusBox.Name = "Status"
statusBox.Size = UDim2.new(1, 0, 0, 96)
statusBox.BackgroundColor3 = PALETTE.panel
statusBox.BorderSizePixel = 0
statusBox.LayoutOrder = 2
statusBox.Parent = panel
applyCorner(statusBox, 10)
applyStroke(statusBox, PALETTE.border, 1)

local countdownBig = makeText(statusBox, {
	Size = UDim2.new(1, 0, 0, 56),
	Position = UDim2.new(0, 0, 0, 6),
	Font = Enum.Font.GothamBlack,
	TextSize = 42,
	TextXAlignment = Enum.TextXAlignment.Center,
	Text = "--",
})
local countdownSub = makeText(statusBox, {
	Size = UDim2.new(1, 0, 0, 22),
	Position = UDim2.new(0, 0, 0, 62),
	Font = Enum.Font.Gotham,
	TextSize = 14,
	TextColor3 = PALETTE.muted,
	TextXAlignment = Enum.TextXAlignment.Center,
	Text = "Waiting for players",
})

-- --- Members --------------------------------------------------------------
local membersBox = Instance.new("Frame")
membersBox.Name = "Members"
membersBox.Size = UDim2.new(1, 0, 0, 150)
membersBox.BackgroundColor3 = PALETTE.panel
membersBox.BorderSizePixel = 0
membersBox.LayoutOrder = 3
membersBox.Parent = panel
applyCorner(membersBox, 10)
applyStroke(membersBox, PALETTE.border, 1)
applyPadding(membersBox, 12)

local membersHeader = makeText(membersBox, {
	Size = UDim2.new(1, 0, 0, 18),
	Position = UDim2.fromScale(0, 0),
	Font = Enum.Font.GothamBold,
	TextSize = 13,
	TextColor3 = PALETTE.muted,
	Text = "MEMBERS  (0/0)",
})

local memberList = Instance.new("Frame")
memberList.Name = "List"
memberList.Position = UDim2.new(0, 0, 0, 26)
memberList.Size = UDim2.new(1, 0, 1, -26)
memberList.BackgroundTransparency = 1
memberList.Parent = membersBox

local memberLayout = Instance.new("UIListLayout")
memberLayout.Padding = UDim.new(0, 4)
memberLayout.SortOrder = Enum.SortOrder.LayoutOrder
memberLayout.Parent = memberList

-- --- Size selector --------------------------------------------------------
local sizeBox = Instance.new("Frame")
sizeBox.Name = "SizeSelector"
sizeBox.Size = UDim2.new(1, 0, 0, 78)
sizeBox.BackgroundColor3 = PALETTE.panel
sizeBox.BorderSizePixel = 0
sizeBox.LayoutOrder = 4
sizeBox.Parent = panel
applyCorner(sizeBox, 10)
applyStroke(sizeBox, PALETTE.border, 1)
applyPadding(sizeBox, 12)

makeText(sizeBox, {
	Size = UDim2.new(1, 0, 0, 16),
	Position = UDim2.fromScale(0, 0),
	Font = Enum.Font.GothamBold,
	TextSize = 13,
	TextColor3 = PALETTE.muted,
	Text = "LOBBY SIZE  (leader)",
})

local sizeRow = Instance.new("Frame")
sizeRow.Size = UDim2.new(1, 0, 0, 38)
sizeRow.Position = UDim2.new(0, 0, 0, 22)
sizeRow.BackgroundTransparency = 1
sizeRow.Parent = sizeBox

local sizeRowLayout = Instance.new("UIListLayout")
sizeRowLayout.FillDirection = Enum.FillDirection.Horizontal
sizeRowLayout.Padding = UDim.new(0, 8)
sizeRowLayout.SortOrder = Enum.SortOrder.LayoutOrder
sizeRowLayout.HorizontalAlignment = Enum.HorizontalAlignment.Left
sizeRowLayout.Parent = sizeRow

local sizeBtns = {}
for i = 1, 4 do
	local b = makeButton(sizeRow, tostring(i), PALETTE.subPanel, {
		Size = UDim2.new(0.25, -6, 1, 0),
		LayoutOrder = i,
		TextSize = 20,
	})
	b.Activated:Connect(function() Remotes.Action:FireServer("setSize", i) end)
	sizeBtns[i] = b
end

-- --- Action row -----------------------------------------------------------
local actionRow = Instance.new("Frame")
actionRow.Name = "Actions"
actionRow.Size = UDim2.new(1, 0, 0, 48)
actionRow.BackgroundTransparency = 1
actionRow.LayoutOrder = 5
actionRow.Parent = panel

local actionLayout = Instance.new("UIListLayout")
actionLayout.FillDirection = Enum.FillDirection.Horizontal
actionLayout.Padding = UDim.new(0, 10)
actionLayout.SortOrder = Enum.SortOrder.LayoutOrder
actionLayout.Parent = actionRow

local startBtn = makeButton(actionRow, "START NOW", PALETTE.success, {
	Size = UDim2.new(0.6, -5, 1, 0), LayoutOrder = 1, TextSize = 18,
})
local leaveBtn = makeButton(actionRow, "LEAVE", PALETTE.danger, {
	Size = UDim2.new(0.4, -5, 1, 0), LayoutOrder = 2, TextSize = 18,
})

startBtn.Activated:Connect(function() Remotes.Action:FireServer("start") end)
leaveBtn.Activated:Connect(function() Remotes.Action:FireServer("leave") end)

-- ===============================================================
-- Render
-- ===============================================================
local lastSnap

local function clearMembers()
	for _, c in ipairs(memberList:GetChildren()) do
		if c:IsA("GuiObject") then c:Destroy() end
	end
end

local function addMemberRow(playerObj, isLeader, isSelf, order)
	local row = Instance.new("Frame")
	row.Size = UDim2.new(1, 0, 0, 24)
	row.BackgroundColor3 = isSelf and PALETTE.subPanel or PALETTE.panel
	row.BackgroundTransparency = isSelf and 0 or 1
	row.BorderSizePixel = 0
	row.LayoutOrder = order
	row.Parent = memberList
	applyCorner(row, 6)

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft, pad.PaddingRight = UDim.new(0, 8), UDim.new(0, 8)
	pad.Parent = row

	makeText(row, {
		Size = UDim2.new(1, -80, 1, 0),
		Position = UDim2.fromScale(0, 0),
		TextSize = 15,
		Font = Enum.Font.Gotham,
		Text = (isSelf and "👉 " or "") .. playerObj.Name,
	})
	if isLeader then
		local tag = makeText(row, {
			Size = UDim2.new(0, 70, 1, 0),
			Position = UDim2.new(1, -70, 0, 0),
			Font = Enum.Font.GothamBold,
			TextSize = 11,
			TextColor3 = PALETTE.accent,
			TextXAlignment = Enum.TextXAlignment.Right,
			Text = "LEADER",
		})
		tag.Name = "LeaderTag"
	end
end

local function render(snap)
	lastSnap = snap
	if not snap then
		panel.Visible = false
		hint.Visible = true
		return
	end
	hint.Visible = false
	panel.Visible = true

	local isLeader = snap.leader == player

	title.Text = "LOBBY"
	subtitle.Text = ("Leader: %s   •   Phase: %s"):format(
		snap.leader and snap.leader.Name or "?",
		snap.phase or "?"
	)

	if snap.phase == "counting" and snap.secsLeft then
		countdownBig.Text = tostring(snap.secsLeft)
		countdownBig.TextColor3 = (snap.secsLeft <= 5) and PALETTE.danger or PALETTE.text
		countdownSub.Text = ("Starting in %ds   •   %d / %d players"):format(snap.secsLeft, #snap.members, snap.size)
	elseif snap.phase == "launching" then
		countdownBig.Text = "GO"
		countdownBig.TextColor3 = PALETTE.success
		countdownSub.Text = ("Launching with %d players"):format(#snap.members)
	else
		countdownBig.Text = "--"
		countdownBig.TextColor3 = PALETTE.muted
		countdownSub.Text = ("Waiting   •   %d / %d players"):format(#snap.members, snap.size)
	end

	membersHeader.Text = ("MEMBERS  (%d/%d)"):format(#snap.members, snap.size)
	clearMembers()
	for i, m in ipairs(snap.members) do
		addMemberRow(m, m == snap.leader, m == player, i)
	end

	startBtn.Visible = isLeader
	sizeBox.Visible = isLeader
	for i, b in ipairs(sizeBtns) do
		local active = (i == snap.size)
		local allowed = i >= #snap.members
		b.BackgroundColor3 = active and PALETTE.accent or PALETTE.subPanel
		b.TextColor3 = allowed and PALETTE.text or PALETTE.muted
		b.AutoButtonColor = allowed
	end
end

Remotes.State.OnClientEvent:Connect(render)
task.spawn(function()
	local ok, snap = pcall(function() return Remotes.GetState:InvokeServer() end)
	if ok then render(snap) end
end)
