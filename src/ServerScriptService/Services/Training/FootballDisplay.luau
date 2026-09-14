--@title: FootballDisplay
--[[@description: The football scoreboard — team panels with live score and player avatars, plus a
	status strip carrying the last thing that happened. Built in code on every screen part under the
	ScoreboardName rig (the stadium's jumbotron is a cylinder, so it takes four flat faces); an
	authored SurfaceGui named "FootballScoreboard" carrying Score1/Score2/Status labels wins instead.
	Filled from FootballService. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FootballConfig = require(ReplicatedStorage.Config.FootballConfig)

local FootballDisplay = {}

local GUI_NAME = "FootballScoreboard"
local PPS = 12 -- pixels per stud; the board is ~160x85 studs
local AVATARS = 6
local BG = Color3.fromRGB(9, 11, 18)
local PANEL = Color3.fromRGB(17, 21, 32)
local DIM = Color3.fromRGB(140, 152, 176)

export type State = {
	scores: { number },
	target: number,
	teams: { { number } }, -- userIds per team
	status: string,
}

type Board = { score1: TextLabel?, score2: TextLabel?, status: TextLabel?, rows: { Frame } }

local boards: { Board } = {}


local function grab(gui: Instance, name: string): TextLabel?
	local found = gui:FindFirstChild(name, true)
	return if found and found:IsA("TextLabel") then found else nil
end


local function corner(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
end

local function stroke(parent: Instance, color: Color3, thickness: number, transparency: number?)
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness
	s.Transparency = transparency or 0
	s.Parent = parent
end

local function text(parent: Instance, name: string, font: Enum.Font, color: Color3): TextLabel
	local t = Instance.new("TextLabel")
	t.Name = name
	t.BackgroundTransparency = 1
	t.Font = font
	t.TextColor3 = color
	t.TextScaled = true
	t.Text = ""
	t.Parent = parent
	return t
end

local function teamPanel(parent: Instance, index: number): (TextLabel, Frame)
	local team = FootballConfig.Teams[index]
	local panel = Instance.new("Frame")
	panel.Name = "Team" .. index
	panel.Size = UDim2.fromScale(0.3, 1)
	panel.Position = UDim2.fromScale(if index == 1 then 0.02 else 0.68, 0)
	panel.BackgroundColor3 = PANEL
	panel.BorderSizePixel = 0
	panel.Parent = parent
	corner(panel, 24)
	stroke(panel, team.color, 4, 0.45)

	local bar = Instance.new("Frame")
	bar.Name = "Bar"
	bar.Size = UDim2.fromScale(1, 0.06)
	bar.BackgroundColor3 = team.color
	bar.BorderSizePixel = 0
	bar.Parent = panel
	corner(bar, 12)

	local title = text(panel, "Name", Enum.Font.GothamBlack, team.color)
	title.Size = UDim2.fromScale(0.9, 0.13)
	title.Position = UDim2.fromScale(0.05, 0.1)
	title.Text = team.name

	local score = text(panel, "Score" .. index, Enum.Font.GothamBlack, Color3.new(1, 1, 1))
	score.Size = UDim2.fromScale(0.9, 0.46)
	score.Position = UDim2.fromScale(0.05, 0.22)
	score.Text = "0"

	local row = Instance.new("Frame")
	row.Name = "Players"
	row.Size = UDim2.fromScale(0.9, 0.2)
	row.Position = UDim2.fromScale(0.05, 0.72)
	row.BackgroundTransparency = 1
	row.Parent = panel
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.Padding = UDim.new(0, 10)
	layout.Parent = row

	return score, row
end

-- The board panel that faces the pitch. The board ships as a frame plus the panel in front of it, so
-- distance to the ball's spot picks the visible face without depending on part names.
local function screenPart(root: Instance, pitch: Vector3): BasePart?
	local board = root:FindFirstChild(FootballConfig.ScoreboardName, true)
	if not board then
		return nil
	end
	if board:IsA("BasePart") then
		return board
	end
	local best, bestDist = nil, math.huge
	for _, d in board:GetDescendants() do
		if d:IsA("BasePart") then
			local dist = (d.Position - pitch).Magnitude
			if dist < bestDist then
				best, bestDist = d, dist
			end
		end
	end
	return best
end

local function faceToward(part: BasePart, target: Vector3): Enum.NormalId
	local dir = target - part.Position
	if dir.Magnitude < 0.01 then
		return Enum.NormalId.Front
	end
	dir = dir.Unit
	local best, bestDot = Enum.NormalId.Front, -math.huge
	for _, id in Enum.NormalId:GetEnumItems() do
		local dot = part.CFrame:VectorToWorldSpace(Vector3.FromNormalId(id)):Dot(dir)
		if dot > bestDot then
			best, bestDot = id, dot
		end
	end
	return best
end

local function build(part: BasePart, face: Enum.NormalId): Board
	local existing = part:FindFirstChild(GUI_NAME)
	if existing then
		existing:Destroy()
	end

	local sg = Instance.new("SurfaceGui")
	sg.Name = GUI_NAME
	sg.Face = face
	sg.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	sg.PixelsPerStud = PPS
	sg.LightInfluence = 0
	sg.Brightness = 2
	sg.Parent = part

	local bg = Instance.new("Frame")
	bg.Name = "Board"
	bg.Size = UDim2.fromScale(1, 1)
	bg.BackgroundColor3 = BG
	bg.BorderSizePixel = 0
	bg.Parent = sg
	local grad = Instance.new("UIGradient")
	grad.Color = ColorSequence.new(Color3.fromRGB(22, 27, 42), BG)
	grad.Rotation = 90
	grad.Parent = bg
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 26)
	pad.PaddingBottom = UDim.new(0, 26)
	pad.PaddingLeft = UDim.new(0, 34)
	pad.PaddingRight = UDim.new(0, 34)
	pad.Parent = bg

	local header = Instance.new("Frame")
	header.Name = "Header"
	header.Size = UDim2.fromScale(1, 0.13)
	header.BackgroundTransparency = 1
	header.Parent = bg

	local brand = text(header, "Brand", Enum.Font.GothamBlack, Color3.new(1, 1, 1))
	brand.Size = UDim2.fromScale(0.5, 1)
	brand.TextXAlignment = Enum.TextXAlignment.Left
	brand.Text = "⚽  FOOTBALL"

	local chip = Instance.new("Frame")
	chip.Name = "Target"
	chip.AnchorPoint = Vector2.new(1, 0.5)
	chip.Position = UDim2.fromScale(1, 0.5)
	chip.Size = UDim2.fromScale(0.26, 0.7)
	chip.BackgroundColor3 = PANEL
	chip.BorderSizePixel = 0
	chip.Parent = header
	corner(chip, 999)
	stroke(chip, DIM, 3, 0.5)
	local chipText = text(chip, "Text", Enum.Font.GothamBold, DIM)
	chipText.Size = UDim2.fromScale(0.86, 0.6)
	chipText.Position = UDim2.fromScale(0.07, 0.2)
	chipText.Text = string.format("FIRST TO %d", FootballConfig.ScoreToWin)

	local body = Instance.new("Frame")
	body.Name = "Body"
	body.Size = UDim2.fromScale(1, 0.63)
	body.Position = UDim2.fromScale(0, 0.15)
	body.BackgroundTransparency = 1
	body.Parent = bg

	local score1, row1 = teamPanel(body, 1)
	local score2, row2 = teamPanel(body, 2)

	local divider = Instance.new("Frame")
	divider.Name = "Divider"
	divider.AnchorPoint = Vector2.new(0.5, 0)
	divider.Position = UDim2.fromScale(0.5, 0.08)
	divider.Size = UDim2.new(0, 4, 0.44, 0)
	divider.BackgroundColor3 = DIM
	divider.BackgroundTransparency = 0.65
	divider.BorderSizePixel = 0
	divider.Parent = body

	local vs = text(body, "Versus", Enum.Font.GothamBold, DIM)
	vs.Size = UDim2.fromScale(0.3, 0.12)
	vs.Position = UDim2.fromScale(0.35, 0.62)
	vs.Text = "KART FOOTBALL"

	local footer = Instance.new("Frame")
	footer.Name = "Footer"
	footer.Size = UDim2.fromScale(1, 0.16)
	footer.Position = UDim2.fromScale(0, 0.84)
	footer.BackgroundColor3 = PANEL
	footer.BorderSizePixel = 0
	footer.Parent = bg
	corner(footer, 18)

	local status = text(footer, "Status", Enum.Font.GothamBold, Color3.fromRGB(235, 240, 255))
	status.Size = UDim2.fromScale(0.94, 0.6)
	status.Position = UDim2.fromScale(0.03, 0.2)
	status.Text = ""

	return { score1 = score1, score2 = score2, status = status, rows = { row1, row2 } }
end


function FootballDisplay.build(root: Instance, pitch: Vector3)
	table.clear(boards)

	local authored = root:FindFirstChild(GUI_NAME, true)
	if authored and authored:IsA("SurfaceGui") then
		local score1, score2 = grab(authored, "Score1"), grab(authored, "Score2")
		if score1 and score2 then
			table.insert(boards, { score1 = score1, score2 = score2, status = grab(authored, "Status"), rows = {} })
			return
		end
	end

	-- A folder of screens is the jumbotron: each face is authored pointing away from the drum, so the
	-- board goes on its Front rather than on whichever side happens to look at the pitch.
	local rig = root:FindFirstChild(FootballConfig.ScoreboardName, true)
	if rig and not rig:IsA("BasePart") then
		local screens: { BasePart } = {}
		for _, d in rig:GetChildren() do
			if d:IsA("BasePart") then
				table.insert(screens, d)
			end
		end
		table.sort(screens, function(a, b)
			return a.Name < b.Name
		end)
		if #screens > 0 then
			for _, screen in screens do
				table.insert(boards, build(screen, Enum.NormalId.Front))
			end
			return
		end
	end

	local part = screenPart(root, pitch)
	if not part then
		warn(`[FootballDisplay] no {FootballConfig.ScoreboardName} board under {root.Name}`)
		return
	end
	table.insert(boards, build(part, faceToward(part, pitch)))
end

local function fillAvatars(row: Frame, userIds: { number })
	for _, c in row:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
	for i = 1, math.min(#userIds, AVATARS) do
		local icon = Instance.new("ImageLabel")
		icon.Name = "Avatar" .. i
		icon.Size = UDim2.fromScale(0.15, 1)
		icon.BackgroundColor3 = BG
		icon.BorderSizePixel = 0
		icon.Image = "rbxthumb://type=AvatarHeadShot&id=" .. userIds[i] .. "&w=150&h=150"
		icon.Parent = row
		local ratio = Instance.new("UIAspectRatioConstraint")
		ratio.AspectRatio = 1
		ratio.Parent = icon
		corner(icon, 999)
	end
end

function FootballDisplay.apply(state: State)
	for _, board in boards do
		if board.score1 then
			board.score1.Text = tostring(state.scores[1] or 0)
		end
		if board.score2 then
			board.score2.Text = tostring(state.scores[2] or 0)
		end
		if board.status then
			board.status.Text = state.status
		end
		for i, row in board.rows do
			fillAvatars(row, state.teams[i] or {})
		end
	end
end

return FootballDisplay
