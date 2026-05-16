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

function Component:Mount(parent)
	assert(not self._mounted, self.ClassName .. " already mounted")
	self._root = self:Render()
	if parent then
		self._root.Parent = parent
	end
	self._mounted = true
	self:OnMount()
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

function Component:Track(connection)
	table.insert(self._connections, connection)
	return connection
end

-- Toggle the root ScreenGui on/off without destroying it.
function Component:SetEnabled(enabled)
	if self._root then
		self._root.Enabled = enabled
	end
end

function Component:Destroy()
	if not self._mounted then return end
	self:OnDestroy()
	for _, c in ipairs(self._connections) do
		if typeof(c) == "RBXScriptConnection" then c:Disconnect() end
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
