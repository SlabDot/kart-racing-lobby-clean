--!nonstrict
-- UI/Toggle: on/off switch with thumb-slide animation.
--
-- local t = Toggle.new(parent, {
--   value = false, size = UDim2.fromOffset(44, 24),
--   onColor = nil, offColor = nil,         -- override theme
--   onChange = function(v) end,
-- })
-- t:setValue(true); t:value() -> bool
-- t.Changed:Connect(function(v) end)

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)
local Signal = require(Packages.Signal)
local Maid   = require(Packages.Maid)

local Toggle = {}
local Class  = {}
Class.__index = Class

function Toggle.new(parent, opts)
	opts = opts or {}
	local value = opts.value == true
	local onColor  = opts.onColor or Theme.color("success")
	local offColor = opts.offColor or Theme.color("stroke")

	local track = UI.ImageButton{
		Size = opts.size or UDim2.fromOffset(44, 24),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundColor3 = value and onColor or offColor,
		AutoButtonColor = false,
		UI.Corner(999),
	}
	local thumb = UI.Frame{
		Size = UDim2.fromOffset(18, 18),
		AnchorPoint = Vector2.new(0, 0.5),
		Position = value and UDim2.new(1, -21, 0.5, 0) or UDim2.new(0, 3, 0.5, 0),
		BackgroundColor3 = Color3.new(1, 1, 1),
		UI.Corner(999),
	}
	thumb.Parent = track
	track.Parent = parent

	local self = setmetatable({
		_track = track, _thumb = thumb, _value = value,
		_onColor = onColor, _offColor = offColor,
		_maid = Maid.new(),
		Changed = Signal.new(),
	}, Class)

	self._maid:Give(track.Activated:Connect(function()
		self:setValue(not self._value)
		if opts.onChange then opts.onChange(self._value) end
	end))
	return self
end

function Class:setValue(v)
	if v == self._value then return end
	self._value = v
	Motion.tween(self._track, { BackgroundColor3 = v and self._onColor or self._offColor }, Theme.ease("hover"))
	Motion.tween(self._thumb, {
		Position = v and UDim2.new(1, -21, 0.5, 0) or UDim2.new(0, 3, 0.5, 0),
	}, { 0.15, "Back", "Out" })
	self.Changed:Fire(v)
end
function Class:value() return self._value end
function Class:instance() return self._track end
function Class:Destroy() self._maid:Destroy(); self._track:Destroy() end

return Toggle
