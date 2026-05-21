--!nonstrict
-- UI/Divider: thin horizontal or vertical line.
--
-- Divider.h(parent, { thickness = 1, color = nil, margin = 4 })
-- Divider.v(parent, { thickness = 1, color = nil, length = UDim.new(1, 0) })

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme = require(Packages.UI.Theme)
local UI    = require(Packages.UI.Core)

local Divider = {}

function Divider.h(parent, opts)
	opts = opts or {}
	local t = opts.thickness or 1
	local margin = opts.margin or 4
	local f = UI.Frame{
		Size = UDim2.new(1, 0, 0, t),
		BackgroundColor3 = opts.color or Theme.color("stroke"),
		BackgroundTransparency = opts.transparency or 0,
		Position = opts.position or UDim2.fromOffset(0, 0),
		LayoutOrder = opts.layoutOrder,
	}
	if margin > 0 then
		local p = Instance.new("UIPadding", f)
		p.PaddingTop = UDim.new(0, margin)
		p.PaddingBottom = UDim.new(0, margin)
	end
	f.Parent = parent
	return f
end

function Divider.v(parent, opts)
	opts = opts or {}
	local t = opts.thickness or 1
	local f = UI.Frame{
		Size = UDim2.new(0, t, opts.length and opts.length.Scale or 1, opts.length and opts.length.Offset or 0),
		BackgroundColor3 = opts.color or Theme.color("stroke"),
		BackgroundTransparency = opts.transparency or 0,
		Position = opts.position or UDim2.fromOffset(0, 0),
		LayoutOrder = opts.layoutOrder,
	}
	f.Parent = parent
	return f
end

return Divider
