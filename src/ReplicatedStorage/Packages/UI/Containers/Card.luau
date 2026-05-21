--!nonstrict
-- UI/Card: themed container with optional header / body / footer slots.
-- Build your own panels without re-creating UICorner+UIStroke+UIPadding.
--
-- local card = Card.new(parent, {
--   size = UDim2.fromOffset(360, 280),
--   title = "Settings",            -- optional header text (with close button if onClose set)
--   subtitle = "Customize me",     -- optional
--   icon = "rbxassetid://...",     -- optional header icon
--   padding = 16,
--   onClose = function() end,      -- if set, adds X button to header
--   variant = "default",           -- "default" | "raised" | "outlined" | "flat"
-- })
-- card:body()      -- Frame for body content
-- card:footer()    -- Frame for footer buttons (created lazily)
-- card:setTitle("New title")
-- card:Destroy()

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme = require(Packages.UI.Theme)
local UI    = require(Packages.UI.Core)
local Maid  = require(Packages.Maid)

local Card = {}
local Class = {}
Class.__index = Class

local VARIANT = {
	default  = { bg = "panel",    stroke = "stroke", strokeT = 1 },
	raised   = { bg = "panelAlt", stroke = nil,      strokeT = 0 },
	outlined = { bg = nil,        stroke = "stroke", strokeT = 1 },
	flat     = { bg = "bg",       stroke = nil,      strokeT = 0 },
}

function Card.new(parent, opts)
	opts = opts or {}
	local v = VARIANT[opts.variant or "default"]
	local pad = opts.padding or 14

	local root = UI.Frame{
		Size = opts.size or UDim2.fromOffset(320, 200),
		Position = opts.position or UDim2.fromOffset(0, 0),
		AnchorPoint = opts.anchorPoint or Vector2.new(0, 0),
		BackgroundColor3 = v.bg and Theme.color(v.bg) or Color3.new(0,0,0),
		BackgroundTransparency = v.bg and 0 or 1,
		UI.Corner(opts.radius or 10),
	}
	if v.stroke then UI.Stroke(v.strokeT, Theme.color(v.stroke)).Parent = root end
	UI.Padding(pad).Parent = root

	local body = UI.Frame{
		Name = "_Body", Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1,
	}
	body.Parent = root

	local self = setmetatable({
		_root = root, _body = body, _header = nil, _footer = nil,
		_pad = pad,
		_headerH = 0, _footerH = 0,
		_maid = Maid.new(),
	}, Class)

	if opts.title or opts.subtitle or opts.icon or opts.onClose then
		self:_buildHeader(opts.title, opts.subtitle, opts.icon, opts.onClose)
	end

	root.Parent = parent
	return self
end

-- Internal: recompute body size given current header/footer heights.
function Class:_layoutBody()
	local topOffset    = self._headerH > 0 and (self._headerH + 8) or 0
	local bottomOffset = self._footerH > 0 and (self._footerH + 8) or 0
	self._body.Position = UDim2.fromOffset(0, topOffset)
	self._body.Size     = UDim2.new(1, 0, 1, -(topOffset + bottomOffset))
end

function Class:_buildHeader(title, subtitle, icon, onClose)
	local headerH = 36
	local h = UI.Frame{
		Name = "_Header", Size = UDim2.new(1, 0, 0, headerH),
		BackgroundTransparency = 1,
	}
	h.Parent = self._root
	self._headerH = headerH
	self:_layoutBody()

	if icon then
		UI.Image{
			Image = icon, Size = UDim2.fromOffset(28, 28),
			Position = UDim2.fromOffset(0, 4),
		}.Parent = h
	end
	if title then
		UI.Text{
			Text = title,
			Position = UDim2.fromOffset(icon and 36 or 0, 0),
			Size = UDim2.new(1, -(icon and 36 or 0) - 36, 0, subtitle and 18 or 28),
			TextColor3 = Theme.color("text"),
			Font = Theme.font("display"), TextSize = 18,
			TextXAlignment = Enum.TextXAlignment.Left,
		}.Parent = h
	end
	if subtitle then
		UI.Text{
			Text = subtitle,
			Position = UDim2.fromOffset(icon and 36 or 0, 18),
			Size = UDim2.new(1, -(icon and 36 or 0) - 36, 0, 14),
			TextColor3 = Theme.color("muted"),
			Font = Theme.font("body"), TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
		}.Parent = h
	end
	if onClose then
		local close = UI.Button{
			Text = "✕", Size = UDim2.fromOffset(28, 28),
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, 0, 0, 0),
			BackgroundColor3 = Theme.color("panelAlt"),
			TextColor3 = Theme.color("text"), TextSize = 14,
			Font = Theme.font("body"),
			UI.Corner(6),
		}
		close.Parent = h
		self._maid:Give(close.Activated:Connect(onClose))
	end
	self._header = h
end

function Class:body() return self._body end

function Class:footer(height)
	height = height or 44
	if self._footer then
		self._footer.Size = UDim2.new(1, 0, 0, height)
		self._footerH = height
		self:_layoutBody()
		return self._footer
	end
	local f = UI.Frame{
		Name = "_Footer",
		Size = UDim2.new(1, 0, 0, height),
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 0, 1, 0),
		BackgroundTransparency = 1,
	}
	f.Parent = self._root
	self._footer = f
	self._footerH = height
	self:_layoutBody()
	return f
end

function Class:setTitle(t)
	if not self._header then return end
	local label = self._header:FindFirstChildWhichIsA("TextLabel")
	if label then label.Text = t end
end
function Class:instance() return self._root end
function Class:Destroy() self._maid:Destroy(); self._root:Destroy() end

return Card
