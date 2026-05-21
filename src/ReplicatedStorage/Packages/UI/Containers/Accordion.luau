--!nonstrict
-- UI/Accordion: stacked collapsible sections. Opens one at a time (default)
-- or multiple (multi = true).
--
-- local a = Accordion.new(parent, {
--   sections = {
--     { id = "audio",   title = "Audio",   build = function(body) ... end },
--     { id = "video",   title = "Video",   build = function(body) ... end },
--     { id = "control", title = "Controls",build = function(body) ... end },
--   },
--   open = "audio",
--   multi = false,
-- })
-- a:open("video"); a:toggle("audio"); a:isOpen("audio")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)
local Maid   = require(Packages.Maid)
local Signal = require(Packages.Signal)

local Accordion = {}
local Class = {}
Class.__index = Class

local HEADER_H = 36

function Accordion.new(parent, opts)
	opts = opts or {}
	local root = UI.Frame{
		Size = opts.size or UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Position = opts.position or UDim2.fromOffset(0, 0),
	}
	local list = Instance.new("UIListLayout", root)
	list.Padding = UDim.new(0, 6)
	root.Parent = parent

	local self = setmetatable({
		_root = root, _sections = {}, _open = {},
		_multi = opts.multi or false,
		_maid = Maid.new(),
		Changed = Signal.new(),
	}, Class)

	for _, s in ipairs(opts.sections) do
		local section = UI.Frame{
			Name = s.id,
			Size = UDim2.new(1, 0, 0, HEADER_H),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundColor3 = Theme.color("panelAlt"),
			ClipsDescendants = true,
			UI.Corner(6),
		}
		local header = UI.Button{
			Size = UDim2.new(1, 0, 0, HEADER_H),
			BackgroundTransparency = 1,
			TextColor3 = Theme.color("text"),
			Font = Theme.font("body"), TextSize = 15,
			Text = s.title,
			TextXAlignment = Enum.TextXAlignment.Left,
			UI.Padding({ left = 12, right = 12 }),
		}
		header.Parent = section
		local chevron = UI.Text{
			Text = "▼", Size = UDim2.fromOffset(16, 16),
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -12, 0.5, 0),
			TextColor3 = Theme.color("muted"), TextSize = 10,
			Rotation = -90,
		}
		chevron.Parent = section
		local body = UI.Frame{
			Name = "_Body", Size = UDim2.new(1, 0, 0, 0),
			Position = UDim2.fromOffset(0, HEADER_H),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
			Visible = false,
			UI.Padding({ left = 12, right = 12, top = 4, bottom = 8 }),
		}
		body.Parent = section
		if s.build then s.build(body) end

		section.Parent = root
		self._sections[s.id] = { section = section, body = body, chevron = chevron }
		self._maid:Give(header.Activated:Connect(function() self:toggle(s.id) end))
	end
	if opts.open then self:open(opts.open) end
	return self
end

function Class:isOpen(id) return self._open[id] == true end

function Class:open(id)
	if self._open[id] then return end
	if not self._multi then
		for openId in pairs(self._open) do self:close(openId) end
	end
	local entry = self._sections[id]; if not entry then return end
	self._open[id] = true
	entry.body.Visible = true
	Motion.tween(entry.chevron, { Rotation = 0 }, Theme.ease("hover"))
	self.Changed:Fire(id, true)
end

function Class:close(id)
	if not self._open[id] then return end
	local entry = self._sections[id]; if not entry then return end
	self._open[id] = nil
	entry.body.Visible = false
	Motion.tween(entry.chevron, { Rotation = -90 }, Theme.ease("hover"))
	self.Changed:Fire(id, false)
end

function Class:toggle(id) if self._open[id] then self:close(id) else self:open(id) end end
function Class:instance() return self._root end
function Class:Destroy() self._maid:Destroy(); self._root:Destroy() end

return Accordion
