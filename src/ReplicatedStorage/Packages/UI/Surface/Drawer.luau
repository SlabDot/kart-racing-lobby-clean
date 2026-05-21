--!nonstrict
-- UI/Drawer: side-slide panel. Less heavyweight than Modal — no backdrop by
-- default; ideal for inventory side-rails, friend lists, settings flyouts.
--
-- local d = Drawer.open(playerGui, {
--   side = "Right",                    -- "Left" | "Right" | "Top" | "Bottom"
--   size = UDim2.fromOffset(320, 600), -- size along the long axis
--   backdrop = false,                  -- true to dim background
--   build = function(root) ... end,    -- attach content to root Frame
--   onClose = function() end,
-- })
-- d:close()

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)
local Maid   = require(Packages.Maid)
local Signal = require(Packages.Signal)

local Drawer = {}

local SIDE_LAYOUT = {
	Right  = { anchor = Vector2.new(1, 0.5),    pos = UDim2.new(1, 0, 0.5, 0),  off = UDim2.new(1, 0, 0.5, 0),    dim = "x" },
	Left   = { anchor = Vector2.new(0, 0.5),    pos = UDim2.new(0, 0, 0.5, 0),  off = UDim2.new(0, -10, 0.5, 0),  dim = "x", negate = true },
	Top    = { anchor = Vector2.new(0.5, 0),    pos = UDim2.new(0.5, 0, 0, 0),  off = UDim2.new(0.5, 0, 0, -10),  dim = "y", negate = true },
	Bottom = { anchor = Vector2.new(0.5, 1),    pos = UDim2.new(0.5, 0, 1, 0),  off = UDim2.new(0.5, 0, 1, 10),   dim = "y" },
}

function Drawer.open(parent, cfg)
	local s = SIDE_LAYOUT[cfg.side or "Right"]
	local maid = Maid.new()

	local backdrop
	if cfg.backdrop then
		backdrop = UI.Frame{
			Size = UDim2.fromScale(1, 1),
			BackgroundColor3 = Color3.new(0, 0, 0),
			BackgroundTransparency = 1,
			ZIndex = 1000,
		}
		backdrop.Parent = parent
		Motion.tween(backdrop, { BackgroundTransparency = 0.5 }, Theme.ease("slide"))
	end

	local panel = UI.Frame{
		Size = cfg.size or UDim2.fromOffset(320, 600),
		AnchorPoint = s.anchor,
		Position = s.off,                       -- start off-screen
		BackgroundColor3 = Theme.color("panel"),
		ZIndex = 1001,
		UI.Corner(10),
		UI.Stroke(1, Theme.color("stroke")),
	}
	panel.Parent = parent
	if cfg.build then cfg.build(panel) end

	-- Slide in
	Motion.tween(panel, { Position = s.pos }, { 0.3, "Quint", "Out" })

	local closed = Signal.new()
	local handle = {}
	function handle:close()
		Motion.tween(panel, { Position = s.off }, { 0.25, "Quint", "In" })
			:andThen(function() panel:Destroy() end)
		if backdrop then
			Motion.tween(backdrop, { BackgroundTransparency = 1 }, Theme.ease("slide"))
				:andThen(function() backdrop:Destroy() end)
		end
		maid:Destroy()
		if cfg.onClose then cfg.onClose() end
		closed:Fire()
	end
	if cfg.backdrop and backdrop then
		local catcher = Instance.new("TextButton")
		catcher.Size = UDim2.fromScale(1, 1)
		catcher.BackgroundTransparency = 1
		catcher.Text = ""
		catcher.AutoButtonColor = false
		catcher.Parent = backdrop
		catcher.Activated:Connect(function() handle:close() end)
	end
	handle.Closed = closed
	handle.instance = function() return panel end
	handle.Destroy = handle.close
	return handle
end

return Drawer
