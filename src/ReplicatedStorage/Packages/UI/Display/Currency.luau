--!nonstrict
-- UI/Currency: animated number rollups for cash / gems / xp.
--
-- local counter = Currency.bind(textLabel, { format = Format.Number, duration = 0.4 })
-- counter:set(12345)        -- rolls from current displayed value
-- counter:add(500)          -- shortcut for set(current + 500)
-- counter:flash("+500")     -- floating gain popup above the label

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Format = require(Packages.Format)
local Motion = require(Packages.Motion)
local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)

local Currency = {}
local Counter = {}
Counter.__index = Counter

function Currency.bind(label: TextLabel, opts)
	opts = opts or {}
	local format = opts.format or Format.Number
	local duration = opts.duration or 0.4

	-- Strip non-digits before parsing — labels often arrive formatted ("12,345" / "$1.2K").
	local stripped = (label.Text or ""):gsub("[^%d%-]", "")
	local initial = tonumber(stripped) or (opts.initial or 0)

	local self = setmetatable({
		_label = label,
		_value = initial,
		_format = format,
		_duration = duration,
		_conn = nil,
	}, Counter)
	label.Text = format(self._value)
	return self
end

function Counter:set(target: number)
	if self._conn then self._conn:Disconnect(); self._conn = nil end
	local from = self._value
	self._value = target
	local elapsed = 0
	local RunService = game:GetService("RunService")
	self._conn = RunService.RenderStepped:Connect(function(dt)
		elapsed += dt
		local a = math.min(1, elapsed / self._duration)
		local t = 1 - (1 - a) * (1 - a)        -- ease-out quad
		local v = from + (target - from) * t
		self._label.Text = self._format(math.floor(v + 0.5))
		if a >= 1 then
			if self._conn then self._conn:Disconnect(); self._conn = nil end
		end
	end)
end

function Counter:add(delta: number) self:set(self._value + delta) end
function Counter:value() return self._value end

function Counter:flash(text: string, color: Color3?)
	local parent = self._label.Parent
	if not parent then return end
	local pop = UI.Text{
		Text = text,
		TextColor3 = color or Theme.color("success"),
		Font = Theme.font("body"),
		TextSize = Theme.size("body"),
		TextStrokeTransparency = 0.4,
		Size = UDim2.fromScale(1, 1),
		Position = UDim2.fromScale(0, 0),
		ZIndex = self._label.ZIndex + 1,
	}
	pop.Parent = parent
	Motion.parallel({
		Motion.tween(pop, { Position = UDim2.new(0, 0, 0, -30), TextTransparency = 1 }, { 0.9, "Quint", "Out" }),
	}):andThen(function() pop:Destroy() end)
end

function Counter:Destroy()
	if self._conn then self._conn:Disconnect(); self._conn = nil end
end

return Currency
