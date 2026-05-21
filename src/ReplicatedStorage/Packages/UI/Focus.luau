--!nonstrict
-- UI/Focus: focus stack + Tab cycling for modal/menu navigation.
--
-- local scope = Focus.scope("MyModal")
-- scope:register(button1)
-- scope:register(button2)
-- scope:register(slider1)
-- scope:focus(button1)
-- -- Tab cycles forward through registered elements; Shift-Tab backward.
-- -- ESC pops scope (calls scope:Destroy()).
-- scope:Destroy()
--
-- Modals push a new scope; on close, the previous scope is restored
-- automatically. Gamepad navigation (DPad) maps to Tab.

local UserInputService = game:GetService("UserInputService")
local GuiService       = game:GetService("GuiService")

local RS = game:GetService("ReplicatedStorage")
local Packages = RS:WaitForChild("Packages")
local Maid     = require(Packages.Maid)
local Signal   = require(Packages.Signal)

local Focus = {}
Focus.ScopeChanged = Signal.new()    -- (currentScope or nil)

local stack = {}                     -- LIFO of scopes

local Scope = {}
Scope.__index = Scope

local function topmost() return stack[#stack] end

local function tryFocus(inst: GuiObject?)
	if not inst then return end
	GuiService.SelectedObject = inst
end

function Focus.scope(name: string?)
	local scope = setmetatable({
		_name = name or "anonymous",
		_elements = {},    -- ordered list
		_maid = Maid.new(),
		_prevSelected = GuiService.SelectedObject,
		_destroyed = false,
	}, Scope)
	table.insert(stack, scope)
	Focus.ScopeChanged:Fire(scope)
	return scope
end

function Scope:register(inst: GuiObject)
	if not inst:IsA("GuiButton") and not inst:IsA("TextBox") then
		-- Skip non-focusable
		return
	end
	inst.Selectable = true
	table.insert(self._elements, inst)
	-- Auto-deregister when destroyed
	self._maid:Give(inst.AncestryChanged:Connect(function(_, parent)
		if parent == nil then self:unregister(inst) end
	end))
end

function Scope:unregister(inst)
	for i, e in ipairs(self._elements) do
		if e == inst then table.remove(self._elements, i); break end
	end
end

function Scope:focus(inst)
	if not inst then inst = self._elements[1] end
	tryFocus(inst)
end

function Scope:focusNext(direction)
	direction = direction or 1
	local n = #self._elements
	if n == 0 then return end
	local current = GuiService.SelectedObject
	local idx = 1
	for i, e in ipairs(self._elements) do
		if e == current then idx = i; break end
	end
	idx = ((idx - 1 + direction) % n) + 1
	tryFocus(self._elements[idx])
end

function Scope:isTop() return topmost() == self end

function Scope:Destroy()
	if self._destroyed then return end
	self._destroyed = true
	for i, s in ipairs(stack) do
		if s == self then table.remove(stack, i); break end
	end
	self._maid:Destroy()
	-- Restore previous scope's focus or the prior SelectedObject
	local prev = topmost()
	if prev and prev._elements[1] then
		tryFocus(prev._elements[1])
	else
		GuiService.SelectedObject = self._prevSelected
	end
	Focus.ScopeChanged:Fire(prev)
end

-- Global key bindings (Tab + Shift-Tab) once per session
local _bound = false
local function ensureBindings()
	if _bound then return end
	_bound = true
	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		local top = topmost()
		if not top then return end
		if input.KeyCode == Enum.KeyCode.Tab then
			local shift = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)
			top:focusNext(shift and -1 or 1)
		elseif input.KeyCode == Enum.KeyCode.DPadDown or input.KeyCode == Enum.KeyCode.DPadRight then
			top:focusNext(1)
		elseif input.KeyCode == Enum.KeyCode.DPadUp or input.KeyCode == Enum.KeyCode.DPadLeft then
			top:focusNext(-1)
		elseif input.KeyCode == Enum.KeyCode.Escape or input.KeyCode == Enum.KeyCode.ButtonB then
			top:Destroy()
		end
	end)
end

function Focus.start() ensureBindings() end
function Focus.top()   return topmost() end
function Focus.depth() return #stack end

return Focus
