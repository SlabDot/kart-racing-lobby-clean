--!nonstrict
-- UI/Layout: pre-configured UIListLayout / UIGridLayout / safe-area helpers.

local Layout = {}

function Layout.List(opts)
	opts = opts or {}
	local l = Instance.new("UIListLayout")
	l.FillDirection = opts.direction == "Horizontal" and Enum.FillDirection.Horizontal or Enum.FillDirection.Vertical
	l.Padding = UDim.new(0, opts.spacing or 4)
	l.SortOrder = Enum.SortOrder[opts.sortOrder or "LayoutOrder"]
	l.HorizontalAlignment = Enum.HorizontalAlignment[opts.hAlign or "Left"]
	l.VerticalAlignment = Enum.VerticalAlignment[opts.vAlign or "Top"]
	if opts.wraps ~= nil then l.Wraps = opts.wraps end
	return l
end

function Layout.Grid(opts)
	opts = opts or {}
	local g = Instance.new("UIGridLayout")
	g.CellSize = opts.cellSize or UDim2.fromOffset(80, 80)
	g.CellPadding = opts.padding or UDim2.fromOffset(4, 4)
	g.SortOrder = Enum.SortOrder[opts.sortOrder or "LayoutOrder"]
	if opts.fillRow ~= nil then g.FillDirectionMaxCells = opts.fillRow end
	return g
end

function Layout.Page(opts)
	opts = opts or {}
	local p = Instance.new("UIPageLayout")
	p.EasingStyle = Enum.EasingStyle[opts.style or "Quint"]
	p.EasingDirection = Enum.EasingDirection[opts.direction or "Out"]
	p.TweenTime = opts.duration or 0.4
	p.Padding = UDim.new(0, opts.spacing or 0)
	return p
end

function Layout.SafeArea(opts)
	-- Pad against device notch / status bar. Apply to a fullscreen frame.
	local GuiService = game:GetService("GuiService")
	local inset = GuiService:GetGuiInset()
	local p = Instance.new("UIPadding")
	p.PaddingTop = UDim.new(0, math.max(inset.Y, opts and opts.minTop or 0))
	p.PaddingLeft = UDim.new(0, opts and opts.minLeft or 0)
	p.PaddingRight = UDim.new(0, opts and opts.minRight or 0)
	p.PaddingBottom = UDim.new(0, opts and opts.minBottom or 0)
	return p
end

return Layout
