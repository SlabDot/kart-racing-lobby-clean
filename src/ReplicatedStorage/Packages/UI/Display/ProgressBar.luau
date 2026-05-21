--!nonstrict
-- UI/ProgressBar: reusable fill bar with optional centered label.
--
-- local Bar = require(Packages.UI.ProgressBar)
-- local bar = Bar.new(parentFrame, {
--   color       = Theme.color("success"),
--   bg          = Theme.color("panelAlt"),
--   height      = 12,
--   corner      = 6,
--   showLabel   = true,
--   labelFormat = function(v, max) return v .. "/" .. max end,
-- })
-- bar:set(45, 100)            -- instant
-- bar:tweenTo(60, 100, 0.4)   -- animated (returns Motion promise)
-- bar:setColor(Color3.new(1, 0, 0))
-- bar:Destroy()

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)

local ProgressBar = {}
local Bar = {}
Bar.__index = Bar

local function defaultFormat(v, max)
	return tostring(math.floor(v + 0.5)) .. " / " .. tostring(math.floor(max + 0.5))
end

function ProgressBar.new(parent: Instance, opts)
	opts = opts or {}
	local height = opts.height or 12
	local corner = opts.corner or math.floor(height / 2)
	local bgColor = opts.bg or Theme.color("panelAlt")
	local fillColor = opts.color or Theme.color("accent")

	local frame = UI.Frame{
		Name = "ProgressBar",
		Size = UDim2.new(1, 0, 0, height),
		BackgroundColor3 = bgColor,
		BorderSizePixel = 0,
		UI.Corner(corner),
	}

	local fill = UI.Frame{
		Name = "Fill",
		Size = UDim2.new(0, 0, 1, 0),
		BackgroundColor3 = fillColor,
		BorderSizePixel = 0,
		UI.Corner(corner),
	}
	fill.Parent = frame

	local label
	if opts.showLabel then
		label = UI.Text{
			Name = "Label",
			Size = UDim2.fromScale(1, 1),
			Position = UDim2.fromScale(0, 0),
			TextColor3 = Theme.color("text"),
			Font = Theme.font("body"),
			TextSize = math.max(11, height - 2),
			TextXAlignment = Enum.TextXAlignment.Center,
			TextYAlignment = Enum.TextYAlignment.Center,
			ZIndex = 2,
			Text = "",
		}
		label.Parent = frame
	end

	frame.Parent = parent

	local self = setmetatable({
		_frame  = frame,
		_fill   = fill,
		_label  = label,
		_format = opts.labelFormat or defaultFormat,
		_value  = 0,
		_max    = 1,
		_tween  = nil,
	}, Bar)

	return self
end

local function setLabel(self)
	if self._label then
		self._label.Text = self._format(self._value, self._max)
	end
end

local function clampFraction(v, max)
	if max <= 0 then return 0 end
	return math.clamp(v / max, 0, 1)
end

function Bar:set(value: number, max: number?)
	if max ~= nil then self._max = max end
	self._value = value or 0
	if self._tween then self._tween:cancel(); self._tween = nil end
	self._fill.Size = UDim2.new(clampFraction(self._value, self._max), 0, 1, 0)
	setLabel(self)
end

function Bar:tweenTo(value: number, max: number?, duration: number?)
	if max ~= nil then self._max = max end
	self._value = value or 0
	local dur = duration or 0.3
	if self._tween then self._tween:cancel() end
	local goal = UDim2.new(clampFraction(self._value, self._max), 0, 1, 0)
	setLabel(self)
	self._tween = Motion.tween(self._fill, { Size = goal }, { dur, "Quint", "Out" })
	return self._tween
end

function Bar:setColor(color: Color3)
	self._fill.BackgroundColor3 = color
end

function Bar:setBackground(color: Color3)
	self._frame.BackgroundColor3 = color
end

function Bar:value() return self._value end
function Bar:max() return self._max end
function Bar:instance() return self._frame end

function Bar:Destroy()
	if self._tween then self._tween:cancel(); self._tween = nil end
	if self._frame then self._frame:Destroy() end
end

return ProgressBar
