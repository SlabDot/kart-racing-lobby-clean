--!nonstrict
-- UI/Spinner: rotating arc loading indicator.
--
-- local sp = Spinner.new(parent, { size = 32, color = nil, thickness = 3 })
-- sp:Destroy()
-- (Auto-rotates while parented; stops on Destroy.)

local RunService = game:GetService("RunService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme = require(Packages.UI.Theme)
local UI    = require(Packages.UI.Core)

local Spinner = {}
local Class   = {}
Class.__index = Class

local SPINNER_TEX = "rbxasset://textures/loading/robloxTilt.png"

function Spinner.new(parent, opts)
	opts = opts or {}
	local size = opts.size or 28
	local img = UI.Image{
		Image = SPINNER_TEX,
		Size = UDim2.fromOffset(size, size),
		AnchorPoint = opts.anchorPoint or Vector2.new(0, 0),
		Position = opts.position or UDim2.fromOffset(0, 0),
		ImageColor3 = opts.color or Theme.color("accent"),
		BackgroundTransparency = 1,
	}
	img.Parent = parent

	local self = setmetatable({ _img = img }, Class)
	self._conn = RunService.Heartbeat:Connect(function(dt)
		if img.Parent == nil then self:Destroy(); return end
		img.Rotation = (img.Rotation + dt * 360) % 360
	end)
	return self
end

function Class:Destroy()
	if self._conn then self._conn:Disconnect(); self._conn = nil end
	if self._img then self._img:Destroy() end
end

return Spinner
