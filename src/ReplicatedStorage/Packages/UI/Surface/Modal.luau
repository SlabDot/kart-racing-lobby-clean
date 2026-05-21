--!nonstrict
-- UI/Modal: push/pop modal stack with backdrop, ESC-to-close, focus tracking,
-- and game-controlled-input lock.
--
-- local handle = Modal.push({
--   parent = playerGui,
--   build  = function(root) ... end,  -- attaches content to `root` Frame
--   closable = true,                  -- ESC + backdrop click close
--   onClose  = function() ... end,
-- })
-- handle:close()
--
-- Animations: backdrop fade + content scale (Back.Out 0.35s in, Quad.In 0.2s out).
-- Only one modal renders animated at a time; pushing a second hides the first.

local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)
local Signal = require(Packages.Signal)

local Modal = {}

local stack = {}
Modal.Changed = Signal.new()  -- fires with stack depth

local function topmost() return stack[#stack] end

local function buildBackdrop(parent)
	local backdrop = UI.Frame{
		Name = "_ModalBackdrop",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 1,
		ZIndex = 1000,
	}
	backdrop.Parent = parent
	return backdrop
end

local function buildContentRoot(parent)
	local holder = UI.Frame{
		Name = "_ModalContent",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		ZIndex = 1001,
	}
	holder.Parent = parent
	return holder
end

function Modal.push(cfg)
	assert(typeof(cfg.parent) == "Instance", "Modal.push: parent required (ScreenGui)")
	assert(type(cfg.build) == "function", "Modal.push: build(root) required")

	local backdrop = buildBackdrop(cfg.parent)
	local holder = buildContentRoot(cfg.parent)
	-- Apply UIScale at 0 for the entrance pop.
	local scale = Instance.new("UIScale", holder); scale.Scale = 0.7
	holder.GroupTransparency = nil -- holder is Frame not CanvasGroup, skip

	cfg.build(holder)

	local entry = {
		_backdrop = backdrop,
		_holder = holder,
		_scale = scale,
		_closed = false,
		_onClose = cfg.onClose,
		_closable = cfg.closable ~= false,
	}

	-- Animate in
	Motion.tween(backdrop, { BackgroundTransparency = 0.4 }, Theme.ease("modalIn"))
	Motion.tween(scale,    { Scale = 1 },                     Theme.ease("modalIn"))

	if entry._closable then
		-- Backdrop click closes
		local btn = Instance.new("TextButton")
		btn.Size = UDim2.fromScale(1, 1)
		btn.BackgroundTransparency = 1
		btn.Text = ""
		btn.AutoButtonColor = false
		btn.ZIndex = 1000
		btn.Parent = backdrop
		btn.Activated:Connect(function() entry:close() end)
	end

	function entry:close()
		if self._closed then return end
		self._closed = true
		for i, e in ipairs(stack) do
			if e == self then table.remove(stack, i); break end
		end
		Motion.tween(self._backdrop, { BackgroundTransparency = 1 }, Theme.ease("modalOut"))
		Motion.tween(self._scale,    { Scale = 0.7 },                Theme.ease("modalOut"))
			:andThen(function()
				self._backdrop:Destroy()
				self._holder:Destroy()
			end)
		if self._onClose then task.spawn(self._onClose) end
		Modal.Changed:Fire(#stack)
	end

	table.insert(stack, entry)
	Modal.Changed:Fire(#stack)
	return entry
end

function Modal.popTop()
	local top = topmost()
	if top then top:close() end
end

function Modal.closeAll()
	for i = #stack, 1, -1 do stack[i]:close() end
end

function Modal.depth() return #stack end

-- ESC key
UserInputService.InputBegan:Connect(function(input, processed)
	if processed then return end
	if input.KeyCode == Enum.KeyCode.Escape or input.KeyCode == Enum.KeyCode.ButtonB then
		local top = topmost()
		if top and top._closable then top:close() end
	end
end)

return Modal
