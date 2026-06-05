--!nonstrict
-- nonstrict: Studio plugin UI; raw-Instance construction trips strict typing.
--@title: UiKit
--[[@description:
	Pure, self-contained UI factory for the Ability Assets plugin panel. No other
	module requires, no `plugin` global, no business logic — it only builds and
	returns GuiObjects with a consistent dark Studio theme.

	Required by a plugin panel via `require(script.Parent:FindFirstChild("UiKit"))`.

	Every constructor parents the object it creates to the `parent` argument and
	returns it, so callers can keep chaining or stash the handle. Sizes/fonts are
	tuned for a narrow (~360px) dock panel.

	API:
	  UiKit.theme                         — Color3 palette, reuse it everywhere
	  UiKit.scroll(parent)        -> ScrollingFrame  — vertical list container
	  UiKit.hbar(parent, height?) -> Frame           — horizontal button bar
	  UiKit.button(parent, props) -> TextButton      — accent action button
	  UiKit.row(parent, props)    -> TextButton      — full-width clickable row
	  UiKit.label(parent, props)  -> TextLabel        — full-width header/label
	  UiKit.clear(container)                          — destroy child GuiObjects
]]

local UiKit = {}

UiKit.theme = {
	bg = Color3.fromRGB(33, 35, 38),
	header = Color3.fromRGB(60, 64, 70),
	row = Color3.fromRGB(46, 49, 54),
	ok = Color3.fromRGB(120, 200, 130),
	warn = Color3.fromRGB(235, 180, 90),
	miss = Color3.fromRGB(225, 110, 110),
	text = Color3.fromRGB(235, 237, 240),
	accent = Color3.fromRGB(70, 110, 175),
	muted = Color3.fromRGB(150, 150, 155),
}

local theme = UiKit.theme

-- A vertical list container that fills its parent and grows its canvas to fit.
function UiKit.scroll(parent: Instance): ScrollingFrame
	local frame = Instance.new("ScrollingFrame")
	frame.Size = UDim2.fromScale(1, 1)
	frame.BackgroundTransparency = 1
	frame.BorderSizePixel = 0
	frame.ScrollBarThickness = 8
	frame.CanvasSize = UDim2.new()
	frame.AutomaticCanvasSize = Enum.AutomaticSize.Y
	frame.Parent = parent

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 2)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = frame

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 6)
	pad.PaddingRight = UDim.new(0, 6)
	pad.PaddingTop = UDim.new(0, 4)
	pad.Parent = frame

	return frame
end

-- A horizontal bar to hold buttons.
function UiKit.hbar(parent: Instance, height: number?): Frame
	local bar = Instance.new("Frame")
	bar.Size = UDim2.new(1, 0, 0, height or 30)
	bar.BackgroundColor3 = theme.header
	bar.BorderSizePixel = 0
	bar.Parent = parent

	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.Padding = UDim.new(0, 4)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.Parent = bar

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 6)
	pad.Parent = bar

	return bar
end

-- An accent-colored action button.
function UiKit.button(
	parent: Instance,
	props: { text: string, color: Color3?, width: number?, height: number?, order: number?, onClick: (() -> ())? }
): TextButton
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(0, props.width or 108, 0, props.height or 22)
	b.LayoutOrder = props.order or 0
	b.BackgroundColor3 = props.color or theme.accent
	b.BorderSizePixel = 0
	b.Text = props.text
	b.TextColor3 = theme.text
	b.Font = Enum.Font.GothamMedium
	b.TextSize = 12
	b.AutoButtonColor = true
	b.Parent = parent
	if props.onClick then
		b.Activated:Connect(props.onClick)
	end
	return b
end

-- A full-width, left-aligned, clickable list row.
function UiKit.row(
	parent: Instance,
	props: { text: string, color: Color3?, height: number?, order: number?, onClick: (() -> ())? }
): TextButton
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(1, 0, 0, props.height or 20)
	b.LayoutOrder = props.order or 0
	b.BackgroundColor3 = theme.row
	b.BorderSizePixel = 0
	b.Text = props.text
	b.TextColor3 = props.color or theme.text
	b.TextXAlignment = Enum.TextXAlignment.Left
	b.Font = Enum.Font.Gotham
	b.TextSize = 12
	b.AutoButtonColor = true
	b.Parent = parent
	if props.onClick then
		b.Activated:Connect(props.onClick)
	end
	return b
end

-- A full-width, left-aligned header/label.
function UiKit.label(
	parent: Instance,
	props: { text: string, color: Color3?, height: number?, order: number?, bold: boolean? }
): TextLabel
	local l = Instance.new("TextLabel")
	l.Size = UDim2.new(1, 0, 0, props.height or 22)
	l.LayoutOrder = props.order or 0
	l.BackgroundColor3 = theme.header
	l.BorderSizePixel = 0
	l.Text = props.text
	l.TextColor3 = props.color or theme.text
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.Font = if props.bold then Enum.Font.GothamBold else Enum.Font.Gotham
	l.TextSize = 12
	l.Parent = parent
	return l
end

-- Destroy every child GuiObject of `container`, leaving UIComponent layout
-- helpers (UIListLayout / UIPadding / UICorner / …) intact.
function UiKit.clear(container: Instance)
	for _, child in container:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
end

return UiKit
