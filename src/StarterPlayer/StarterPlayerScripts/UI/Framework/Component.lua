--[[
	Base class for UI screens.

	    local HUD = Component.extend("HUD")

	    function HUD:Render()
	        -- return the root Instance (use Ref = function(i) self.refs.x = i end
	        -- to capture handles you'll mutate later)
	    end

	    function HUD:OnUpdate(state)
	        -- mutate self.refs.* based on state
	    end

	    -- Optional: OnMount(), OnDestroy()

	Game code only ever calls the stable interface:
	    local hud = HUD.new(props):Mount(parent)
	    hud:Update({ gold = 5 })
	    hud:Destroy()
--]]

local ResponsiveScale = require(script.Parent:WaitForChild("ResponsiveScale"))
local Anim            = require(script.Parent:WaitForChild("Anim"))

local Component = {}
Component.__index = Component

function Component.extend(name)
	local cls = setmetatable({}, { __index = Component })
	cls.__index = cls
	cls.ClassName = name or "Component"
	return cls
end

function Component.new(cls, props)
	-- Allow both Class.new(props) and Component.new(Class, props) — the
	-- subclass case is what 99% of callers use.
	local self = setmetatable({
		props = props or {},
		state = {},
		refs = {},
		_mounted = false,
		_connections = {},
	}, cls)
	return self
end

-- Subclasses get their own .new bound to themselves via extend's __index chain.
-- This wrapper lets `MyComp.new(props)` work without each subclass redefining it.
function Component.__call(cls, props)
	return Component.new(cls, props)
end

setmetatable(Component, { __call = Component.__call })

function Component:Render()
	error(self.ClassName .. " must implement :Render()")
end

function Component:OnUpdate(_state) end
function Component:OnMount() end
function Component:OnDestroy() end

-- Default transitions: subclasses override by setting self.Transitions in
-- their constructor or Render. Shape: { enter, exit, duration?, stagger? }.
-- "None" means no animation (current behavior preserved for legacy screens).
Component.DefaultTransitions = {
	enter    = "None",
	exit     = "None",
	duration = nil,
	-- When non-nil, top-level GuiObject children of the root's first
	-- GuiObject descendant animate in sequence using the same enter
	-- preset. Useful for big panels with rows (RightPanel, Shop player col).
	stagger  = nil,
}

local function resolveTransitions(self)
	return self.Transitions or Component.DefaultTransitions
end

-- Find the first GuiObject under a ScreenGui root — that's the "panel"
-- presets should drive. For non-ScreenGui roots this just returns the root.
local function findPanel(root)
	if not root then return nil end
	if root:IsA("GuiObject") then return root end
	for _, child in ipairs(root:GetChildren()) do
		if child:IsA("GuiObject") then return child end
	end
	return nil
end

function Component:_runEnter()
	local t = resolveTransitions(self)
	if t.enter == "None" or not self._root then return end
	local panel = findPanel(self._root)
	if not panel then return end
	Anim.Run(panel, t.enter, "enter", t.duration)
	if t.stagger then
		Anim.Stagger(panel, t.enter, t.duration, t.stagger)
	end
end

function Component:_runExit(onComplete)
	local t = resolveTransitions(self)
	if t.exit == "None" or not self._root then
		if onComplete then onComplete() end
		return
	end
	local panel = findPanel(self._root)
	if not panel then
		if onComplete then onComplete() end
		return
	end
	local tw = Anim.Run(panel, t.exit, "exit", t.duration)
	if tw then
		tw.Completed:Connect(function() if onComplete then onComplete() end end)
	elseif onComplete then
		onComplete()
	end
end

function Component:Mount(parent)
	assert(not self._mounted, self.ClassName .. " already mounted")
	self._root = self:Render()
	if parent then
		self._root.Parent = parent
	end
	if self._root and self._root:IsA("LayerCollector") then
		-- Subclasses opt out of the global responsive UIScale by setting
		-- `SkipResponsiveScale = true` on the class. Used by full-screen
		-- modals (MatchEnd, AugmentPicker, etc.) whose contents are
		-- already sized to fill the viewport — applying a 0.55 multiplier
		-- on top would shrink them to ~50% of the screen.
		if self.SkipResponsiveScale then
			self._root:SetAttribute("SkipResponsiveScale", true)
		end
		ResponsiveScale.Attach(self._root)
	end
	self._mounted = true
	self:OnMount()
	self:_runEnter()
	return self
end

function Component:Update(patch)
	if patch then
		for k, v in pairs(patch) do
			self.state[k] = v
		end
	end
	if self._mounted then
		self:OnUpdate(self.state)
	end
	return self
end

-- Accepts an RBXScriptConnection, a function (called as-is on destroy),
-- or any table/object with a `Disconnect` method. Lets components track
-- cleanup from non-connection sources like Touch.BindHover.
function Component:Track(connection)
	table.insert(self._connections, connection)
	return connection
end

-- Toggle the root ScreenGui on/off, running enter/exit transitions if the
-- subclass defined them. SetEnabled(true) runs the enter preset; (false)
-- runs the exit preset and *then* disables. Callers that want the legacy
-- instant behavior set self.Transitions = {enter="None", exit="None"} (or
-- just leave it as default — DefaultTransitions is "None"/"None").
function Component:SetEnabled(enabled)
	if not self._root then return end
	if enabled then
		-- Show first so the enter animation is visible — guard against
		-- repeated SetEnabled(true) by checking current state.
		if not self._root.Enabled then
			self._root.Enabled = true
			self:_runEnter()
		end
	else
		if self._root.Enabled then
			-- Cancel any in-flight enter by running exit immediately.
			self:_runExit(function()
				-- Re-check: caller may have re-enabled mid-exit.
				if self._root and not self._pendingReenter then
					self._root.Enabled = false
				end
				self._pendingReenter = nil
			end)
		end
	end
end

function Component:Destroy()
	if not self._mounted then return end
	self:OnDestroy()
	for _, c in ipairs(self._connections) do
		if typeof(c) == "RBXScriptConnection" then
			c:Disconnect()
		elseif type(c) == "function" then
			c()
		elseif type(c) == "table" and type(c.Disconnect) == "function" then
			c:Disconnect()
		end
	end
	self._connections = {}
	if self._root then
		self._root:Destroy()
		self._root = nil
	end
	self._mounted = false
end

-- Subclass constructor helper — call as `MyClass.new(props)`.
function Component.bindNew(cls)
	function cls.new(props)
		return Component.new(cls, props)
	end
	return cls
end

return Component
