--!nonstrict
-- UI/Skeleton: shimmering placeholder used while real content loads.
--
-- local s = Skeleton.new(parent, { size = UDim2.fromOffset(200, 16) })
-- s:Destroy()
-- Skeleton.text(parent, { lines = 3, lineHeight = 14, gap = 6 })  -- a multi-line text placeholder
-- Skeleton.card(parent, { size = UDim2.fromOffset(160, 200) })    -- a card placeholder

local RunService = game:GetService("RunService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme = require(Packages.UI.Theme)
local UI    = require(Packages.UI.Core)

local Skeleton = {}
local Class    = {}
Class.__index  = Class

local function attachShimmer(frame)
	local grad = UI.Gradient{
		Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(80, 90, 110)),
			ColorSequenceKeypoint.new(0.5, Color3.fromRGB(120, 130, 150)),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(80, 90, 110)),
		}),
		Rotation = 20,
	}
	grad.Parent = frame
	local conn
	conn = RunService.Heartbeat:Connect(function(dt)
		if frame.Parent == nil then conn:Disconnect(); return end
		grad.Offset = Vector2.new(((grad.Offset.X + dt * 0.6) % 2) - 1, 0)
	end)
	return conn
end

function Skeleton.new(parent, opts)
	opts = opts or {}
	local f = UI.Frame{
		Size = opts.size or UDim2.fromOffset(200, 16),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundColor3 = Theme.color("panelAlt"),
		UI.Corner(opts.radius or 4),
	}
	f.Parent = parent
	local conn = attachShimmer(f)
	return setmetatable({ _f = f, _conn = conn }, Class)
end

function Skeleton.text(parent, opts)
	opts = opts or {}
	local lines = opts.lines or 3
	local lineH = opts.lineHeight or 14
	local gap = opts.gap or 6
	local root = UI.Frame{
		Size = UDim2.new(1, 0, 0, lines * (lineH + gap) - gap),
		BackgroundTransparency = 1,
		Position = opts.position or UDim2.fromOffset(0, 0),
	}
	local list = Instance.new("UIListLayout", root)
	list.Padding = UDim.new(0, gap)
	for i = 1, lines do
		local widthScale = i == lines and 0.6 or 1   -- last line shorter
		local bar = UI.Frame{
			Size = UDim2.new(widthScale, 0, 0, lineH),
			BackgroundColor3 = Theme.color("panelAlt"),
			UI.Corner(3),
		}
		bar.Parent = root
		attachShimmer(bar)
	end
	root.Parent = parent
	return root
end

function Skeleton.card(parent, opts)
	opts = opts or {}
	local size = opts.size or UDim2.fromOffset(160, 200)
	local root = UI.Frame{
		Size = size,
		BackgroundColor3 = Theme.color("panel"),
		UI.Corner(8),
		UI.Padding(10),
	}
	local img = UI.Frame{ Size = UDim2.new(1, 0, 0, 100), BackgroundColor3 = Theme.color("panelAlt"), UI.Corner(6) }
	img.Parent = root; attachShimmer(img)
	local t1 = UI.Frame{ Size = UDim2.new(1, 0, 0, 14), Position = UDim2.fromOffset(0, 108), BackgroundColor3 = Theme.color("panelAlt"), UI.Corner(3) }
	t1.Parent = root; attachShimmer(t1)
	local t2 = UI.Frame{ Size = UDim2.new(0.7, 0, 0, 12), Position = UDim2.fromOffset(0, 128), BackgroundColor3 = Theme.color("panelAlt"), UI.Corner(3) }
	t2.Parent = root; attachShimmer(t2)
	root.Parent = parent
	return root
end

function Class:Destroy()
	if self._conn then self._conn:Disconnect(); self._conn = nil end
	if self._f then self._f:Destroy() end
end

return Skeleton
