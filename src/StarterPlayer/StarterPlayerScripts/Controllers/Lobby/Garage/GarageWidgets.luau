--!strict
--@title: GarageWidgets
--[[@description:
	The garage HUD's palette and stateless Instance builders. Split out of KartShowcaseController,
	which is over the soft file-length target and near Luau's 200-local cap.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))

local GarageWidgets = {}

GarageWidgets.INK = Color3.fromRGB(14, 16, 24)
GarageWidgets.INK2 = Color3.fromRGB(26, 30, 44)
GarageWidgets.LINE = Color3.fromRGB(70, 80, 112)
GarageWidgets.TEXT = Color3.fromRGB(236, 240, 250)
GarageWidgets.SUBTLE = Color3.fromRGB(150, 158, 180)
GarageWidgets.GOLD = Color3.fromRGB(245, 205, 90)
GarageWidgets.GREEN = Color3.fromRGB(100, 215, 140)
GarageWidgets.BLUE = Color3.fromRGB(90, 150, 250)
GarageWidgets.CYAN = Color3.fromRGB(120, 220, 235)
GarageWidgets.RED = Color3.fromRGB(225, 95, 95)

function GarageWidgets.corner(inst: Instance, r: number): UICorner
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, r)
	c.Parent = inst
	return c
end

function GarageWidgets.stroke(inst: Instance, color: Color3, thickness: number, transparency: number?): UIStroke
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness
	s.Transparency = transparency or 0
	s.Parent = inst
	return s
end

function GarageWidgets.gradient(inst: Instance, a: Color3, b: Color3, rot: number): UIGradient
	local g = Instance.new("UIGradient")
	g.Color = ColorSequence.new(a, b)
	g.Rotation = rot
	g.Parent = inst
	return g
end

function GarageWidgets.pad(inst: Instance, p: number)
	local u = Instance.new("UIPadding")
	u.PaddingLeft = UDim.new(0, p)
	u.PaddingRight = UDim.new(0, p)
	u.PaddingTop = UDim.new(0, p)
	u.PaddingBottom = UDim.new(0, p)
	u.Parent = inst
end

function GarageWidgets.label(
	parent: Instance,
	text: string,
	size: UDim2,
	pos: UDim2,
	font: Enum.Font,
	color: Color3
): TextLabel
	local l = Instance.new("TextLabel")
	l.Size = size
	l.Position = pos
	l.BackgroundTransparency = 1
	l.Text = text
	l.TextColor3 = color
	l.TextScaled = true
	l.Font = font
	l.Parent = parent
	return l
end

function GarageWidgets.glass(parent: Instance, size: UDim2, pos: UDim2, anchor: Vector2): Frame
	local f = Instance.new("Frame")
	f.Size = size
	f.Position = pos
	f.AnchorPoint = anchor
	f.BackgroundColor3 = GarageWidgets.INK
	f.BackgroundTransparency = 0.12
	GarageWidgets.corner(f, 16)
	GarageWidgets.gradient(f, Color3.fromRGB(40, 46, 66), GarageWidgets.INK, 90)
	GarageWidgets.stroke(f, GarageWidgets.LINE, 1.5, 0.2)
	f.Parent = parent
	return f
end

function GarageWidgets.iconButton(
	parent: Instance,
	glyph: string,
	size: UDim2,
	pos: UDim2,
	anchor: Vector2,
	onClick: () -> ()
): TextButton
	local b = Instance.new("TextButton")
	b.Size = size
	b.Position = pos
	b.AnchorPoint = anchor
	b.BackgroundColor3 = GarageWidgets.INK
	b.BackgroundTransparency = 0.12
	b.Text = glyph
	b.TextScaled = true
	b.Font = Enum.Font.GothamBlack
	b.TextColor3 = GarageWidgets.TEXT
	b.AutoButtonColor = false
	GarageWidgets.corner(b, 200)
	GarageWidgets.stroke(b, GarageWidgets.LINE, 1.5, 0.2)
	GarageWidgets.pad(b, 8)
	b.Parent = parent
	UIAnim.bindButton(b)
	b.Activated:Connect(onClick)
	return b
end

return GarageWidgets
