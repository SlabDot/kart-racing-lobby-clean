--!nonstrict
-- UI/Snackbar: bottom-of-screen action toast. Unlike Toast, has an action
-- button ("Undo") and stays until dismissed or timeout.
--
-- Snackbar.mount(playerGui)
-- Snackbar.show({
--   text = "Item deleted",
--   action = "Undo",           -- optional button label
--   onAction = function() ... end,
--   duration = 4,              -- seconds; nil = persistent
--   kind = "info",             -- "info" | "success" | "warning" | "danger"
-- })
-- Only one snackbar visible at a time; new ones replace the current.

local RS = game:GetService("ReplicatedStorage")
local Packages = RS:WaitForChild("Packages")
local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)

local Snackbar = {}

local _mount        -- the persistent ScreenGui slot
local _active       -- currently visible Frame
local _activeTimer  -- task.delay handle

local KIND_BG = { info = "panel", success = "success", warning = "warning", danger = "danger" }

function Snackbar.mount(parent: Instance)
	_mount = { parent = parent }
end

function Snackbar.show(cfg)
	assert(_mount, "Snackbar.show: call Snackbar.mount(parent) first")
	if _active then
		Motion.tween(_active, { Position = UDim2.new(0.5, 0, 1, 80), BackgroundTransparency = 1 }, Theme.ease("toastOut"))
			:andThen(function() if _active then _active:Destroy() end end)
		_active = nil
	end
	if _activeTimer then task.cancel(_activeTimer); _activeTimer = nil end

	local bar = UI.Frame{
		Name = "_Snackbar",
		Size = UDim2.fromOffset(360, 44),
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, 80),     -- starts off-screen-bottom
		BackgroundColor3 = Theme.color(KIND_BG[cfg.kind or "info"]),
		ZIndex = Theme.zindex("toast"),
		UI.Corner(8),
		UI.Stroke(1, Theme.color("stroke")),
		UI.Padding({ left = 14, right = 6 }),
	}
	local row = Instance.new("UIListLayout", bar)
	row.FillDirection = Enum.FillDirection.Horizontal
	row.VerticalAlignment = Enum.VerticalAlignment.Center
	row.Padding = UDim.new(0, 12)

	UI.Text{
		Text = cfg.text or "",
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.new(0, 0, 1, 0),
		TextColor3 = Theme.color("text"),
		Font = Theme.font("body"), TextSize = 15,
		LayoutOrder = 1,
	}.Parent = bar

	if cfg.action then
		local actionBtn = UI.Button{
			Text = cfg.action:upper(),
			Size = UDim2.new(0, 80, 0, 30),
			BackgroundTransparency = 1,
			TextColor3 = Theme.color("accent"),
			Font = Theme.font("display"), TextSize = 14,
			LayoutOrder = 2,
		}
		actionBtn.Parent = bar
		actionBtn.Activated:Connect(function()
			if cfg.onAction then task.spawn(cfg.onAction) end
			Snackbar.dismiss()
		end)
	end

	bar.Parent = _mount.parent
	_active = bar
	Motion.tween(bar, { Position = UDim2.new(0.5, 0, 1, -24) }, Theme.ease("slide"))

	if cfg.duration then
		_activeTimer = task.delay(cfg.duration, Snackbar.dismiss)
	end
end

function Snackbar.dismiss()
	if not _active then return end
	local bar = _active
	_active = nil
	if _activeTimer then task.cancel(_activeTimer); _activeTimer = nil end
	Motion.tween(bar, {
		Position = UDim2.new(0.5, 0, 1, 80),
		BackgroundTransparency = 1,
	}, Theme.ease("toastOut")):andThen(function() bar:Destroy() end)
end

return Snackbar
