--!nonstrict
-- UI/List: scrollable list with item renderer. Optional virtualization for
-- large lists (>200 items): only items within the viewport are instantiated.
--
-- local list = List.new(parent, {
--   size       = UDim2.fromOffset(280, 400),
--   items      = { ... },                    -- array of any
--   itemHeight = 48,                         -- fixed-height items
--   render     = function(item, frame) ... end,   -- attach content to `frame`
--   gap        = 4,
--   virtual    = true,                       -- only render visible items
-- })
-- list:setItems(newArray)
-- list:scrollToIndex(50)
-- list.Selected:Connect(function(index, item) end)
-- list:Destroy()

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme = require(Packages.UI.Theme)
local UI    = require(Packages.UI.Core)
local Signal = require(Packages.Signal)
local Maid   = require(Packages.Maid)

local List = {}
local Class = {}
Class.__index = Class

function List.new(parent, opts)
	opts = opts or {}
	local scroll = UI.Scroll{
		Size = opts.size or UDim2.fromOffset(280, 400),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundColor3 = opts.bg or Theme.color("panel"),
		BackgroundTransparency = opts.bgTransparency or 0,
		ScrollBarThickness = 4,
		CanvasSize = UDim2.fromScale(0, 0),
		AutomaticCanvasSize = opts.virtual and Enum.AutomaticSize.None or Enum.AutomaticSize.Y,
		UI.Corner(opts.radius or 6),
	}
	if not opts.virtual then
		local list = Instance.new("UIListLayout", scroll)
		list.Padding = UDim.new(0, opts.gap or 4)
	end
	scroll.Parent = parent

	local self = setmetatable({
		_scroll = scroll, _opts = opts,
		_items = opts.items or {},
		_renderedRange = nil,
		_pool = {},                  -- index -> Frame
		_maid = Maid.new(),
		Selected = Signal.new(),
	}, Class)

	if opts.virtual then
		self:_renderVirtual()
		self._maid:Give(scroll:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
			self:_renderVirtual()
		end))
	else
		self:_renderAll()
	end
	return self
end

function Class:_renderAll()
	for _, f in pairs(self._pool) do f:Destroy() end
	self._pool = {}
	local h = self._opts.itemHeight or 36
	for i, item in ipairs(self._items) do
		local f = UI.Frame{
			Name = "Item_" .. i,
			Size = UDim2.new(1, 0, 0, h),
			BackgroundTransparency = 1,
			LayoutOrder = i,
		}
		f.Parent = self._scroll
		self._pool[i] = f
		if self._opts.render then self._opts.render(item, f, i) end
	end
end

function Class:_renderVirtual()
	local h = self._opts.itemHeight or 36
	local gap = self._opts.gap or 4
	local stride = h + gap
	local total = #self._items
	self._scroll.CanvasSize = UDim2.fromOffset(0, total * stride)

	local viewTop = self._scroll.CanvasPosition.Y
	local viewBot = viewTop + self._scroll.AbsoluteSize.Y
	local firstIdx = math.max(1, math.floor(viewTop / stride) - 2)
	local lastIdx  = math.min(total, math.ceil(viewBot / stride) + 2)

	-- Recycle out-of-range pool entries
	for i, f in pairs(self._pool) do
		if i < firstIdx or i > lastIdx then f:Destroy(); self._pool[i] = nil end
	end
	for i = firstIdx, lastIdx do
		if not self._pool[i] then
			local item = self._items[i]
			local f = UI.Frame{
				Name = "Item_" .. i,
				Size = UDim2.new(1, 0, 0, h),
				Position = UDim2.fromOffset(0, (i - 1) * stride),
				BackgroundTransparency = 1,
			}
			f.Parent = self._scroll
			self._pool[i] = f
			if self._opts.render then self._opts.render(item, f, i) end
		end
	end
end

function Class:setItems(items)
	self._items = items
	if self._opts.virtual then
		for _, f in pairs(self._pool) do f:Destroy() end
		self._pool = {}
		self:_renderVirtual()
	else
		self:_renderAll()
	end
end

function Class:scrollToIndex(i)
	local h = self._opts.itemHeight or 36
	local gap = self._opts.gap or 4
	self._scroll.CanvasPosition = Vector2.new(0, (i - 1) * (h + gap))
end

function Class:instance() return self._scroll end
function Class:Destroy() self._maid:Destroy(); self._scroll:Destroy() end

return List
