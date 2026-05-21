--!nonstrict
-- UI/Stack: HBox / VBox with consistent gap. Sugar over UIListLayout.
--
-- local s = Stack.h(parent, { gap = 8, align = "Center", justify = "Start" })
-- local s = Stack.v(parent, { gap = 12 })
-- s:add(child); s:add(otherChild)
-- s:instance() -> Frame  (children go here, or attach directly to the frame)
-- s:Destroy()

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local UI = require(Packages.UI.Core)

local Stack = {}
local Class = {}
Class.__index = Class

local function build(dir, parent, opts)
	opts = opts or {}
	local root = UI.Frame{
		Size = opts.size or UDim2.fromScale(1, 0),
		AutomaticSize = opts.autoSize or Enum.AutomaticSize.Y,
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundTransparency = opts.bg or 1,
	}
	local list = Instance.new("UIListLayout", root)
	list.FillDirection = dir
	list.Padding = UDim.new(0, opts.gap or 6)
	list.HorizontalAlignment = Enum.HorizontalAlignment[opts.align or "Left"]
	list.VerticalAlignment   = Enum.VerticalAlignment[opts.vAlign or "Top"]
	list.SortOrder = Enum.SortOrder[opts.sortOrder or "LayoutOrder"]
	if opts.padding then
		local p = opts.padding
		local pad = Instance.new("UIPadding", root)
		pad.PaddingTop    = UDim.new(0, p)
		pad.PaddingBottom = UDim.new(0, p)
		pad.PaddingLeft   = UDim.new(0, p)
		pad.PaddingRight  = UDim.new(0, p)
	end
	root.Parent = parent
	return root
end

function Stack.h(parent, opts) return Stack._wrap(build(Enum.FillDirection.Horizontal, parent, opts)) end
function Stack.v(parent, opts) return Stack._wrap(build(Enum.FillDirection.Vertical,   parent, opts)) end

function Stack._wrap(root) return setmetatable({ _root = root }, Class) end

function Class:add(child)
	if typeof(child) == "Instance" then child.Parent = self._root end
	return self
end
function Class:instance() return self._root end
function Class:Destroy() self._root:Destroy() end

return Stack
