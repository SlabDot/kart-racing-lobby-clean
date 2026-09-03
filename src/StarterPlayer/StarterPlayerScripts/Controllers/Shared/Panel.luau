--!strict
--@title: Panel
--[[@description:
	A screen's lifecycle: bind on appear, repaint only when visible and dirty, tear down on disappear.
	Built on UI.observe, so a re-copied screen rebinds instead of being written to after it is dead.
	See docs/ui-architecture.md. Pure helper: no Init/Start.
]]

local UI = require(script.Parent.UI)
local View = require(script.Parent.View)

local Panel = {}

export type Def = {
	schema: View.Schema?,
	bind: ((widgets: View.Bound, root: Instance) -> ())?,
	paint: ((widgets: View.Bound, root: Instance) -> ())?,
	release: ((root: Instance) -> ())?,
}

export type Handle = {
	invalidate: () -> (),
	root: () -> Instance?,
	widgets: () -> View.Bound?,
	destroy: () -> (),
}

local function isShown(node: Instance): boolean
	if node:IsA("ScreenGui") then
		return node.Enabled
	end
	return not node:IsA("GuiObject") or node.Visible
end

function Panel.new(screenName: string, def: Def): Handle
	local root: Instance? = nil
	local widgets: View.Bound? = nil
	local dirty = true

	local function flush()
		local node, bound = root, widgets
		if not node or not bound or not dirty or not isShown(node) then
			return
		end
		dirty = false
		if def.paint then
			def.paint(bound, node)
		end
	end

	local stop = UI.observe(screenName, function(node: Instance)
		root = node
		widgets = View.bind(node, def.schema or {})
		dirty = true
		if def.bind then
			def.bind(widgets :: View.Bound, node)
		end

		local property = if node:IsA("ScreenGui") then "Enabled" else "Visible"
		local shown = node:GetPropertyChangedSignal(property):Connect(flush)
		flush()

		return function()
			shown:Disconnect()
			if def.release then
				def.release(node)
			end
			if root == node then
				root, widgets = nil, nil
			end
		end
	end)

	return {
		invalidate = function()
			dirty = true
			flush()
		end,
		root = function(): Instance?
			return root
		end,
		widgets = function(): View.Bound?
			return widgets
		end,
		destroy = stop,
	}
end

return Panel
