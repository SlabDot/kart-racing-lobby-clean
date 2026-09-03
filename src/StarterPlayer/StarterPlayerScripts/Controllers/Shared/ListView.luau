--!strict
--@title: ListView
--[[@description:
	Keyed, pooled rows: a row that survives a render is reused in place, a row that leaves is parked.
	Generalised from LeaderboardTabsController. See docs/ui-architecture.md.
	Pure helper: no Init/Start.
]]

local Conns = require(script.Parent.Conns)

local ListView = {}

export type Options = {
	key: ((item: any) -> any)?,
	pool: number?,
	detach: boolean?,
}

export type Handle = {
	render: (items: { any }, paint: (row: Instance, item: any, index: number) -> ()) -> (),
	row: (key: any) -> Instance?,
	clear: () -> (),
	destroy: () -> (),
}

local DEFAULT_POOL = 16

-- AutomaticCanvasSize feeds its own measurement when the children are scale-sized and settles at
-- about half the list, so the canvas is written from the layout instead.
local function bindCanvas(scroll: ScrollingFrame, layout: UIListLayout | UIGridLayout)
	local function apply()
		scroll.CanvasSize = UDim2.fromOffset(0, layout.AbsoluteContentSize.Y)
	end
	Conns.instance(layout, layout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(apply))
	apply()
end

function ListView.new(parent: Instance, template: Instance, opts: Options?): Handle
	local options: Options = opts or {}
	local keyOf = options.key
	local poolCap = options.pool or DEFAULT_POOL
	local detach = options.detach == true

	local layout = parent:FindFirstChildOfClass("UIListLayout") or parent:FindFirstChildOfClass("UIGridLayout")
	if layout and parent:IsA("ScrollingFrame") then
		bindCanvas(parent, layout)
	end
	if template:IsA("GuiObject") then
		template.Visible = false
	end

	local live: { [any]: Instance } = {}
	local order: { any } = {}
	local pool: { Instance } = {}

	local function park(row: Instance)
		row.Parent = nil
		if #pool < poolCap then
			table.insert(pool, row)
		else
			row:Destroy()
		end
	end

	local function clear()
		for _, key in order do
			local row = live[key]
			if row then
				park(row)
			end
		end
		table.clear(live)
		table.clear(order)
	end

	local function render(items: { any }, paint: (row: Instance, item: any, index: number) -> ())
		local keys: { any } = table.create(#items)
		local nextKeys: { [any]: boolean } = {}
		for index, item in items do
			local key = if keyOf then keyOf(item) else index
			if nextKeys[key] then
				warn(`ListView: two items share the key {key} -- one of them will never render`)
			end
			keys[index] = key
			nextKeys[key] = true
		end

		local home = parent.Parent
		if detach then
			parent.Parent = nil
		end

		-- Restored even out of a paint that threw: a list left detached renders empty for the rest of
		-- the session with nothing on screen to say why.
		local ok, err = pcall(function()
			for _, key in order do
				if not nextKeys[key] then
					local row = live[key]
					if row then
						park(row)
						live[key] = nil
					end
				end
			end
			for index, item in items do
				local key = keys[index]
				local row = live[key]
				if not row then
					row = table.remove(pool) or template:Clone()
					live[key] = row
				end
				if row:IsA("GuiObject") then
					row.LayoutOrder = index
					row.Visible = true
				end
				row.Parent = parent
				paint(row, item, index)
			end
		end)

		if detach then
			parent.Parent = home
		end
		if not ok then
			error(err, 0)
		end

		table.clear(order)
		table.move(keys, 1, #keys, 1, order)
	end

	return {
		render = render,
		row = function(key: any): Instance?
			return live[key]
		end,
		clear = clear,
		destroy = function()
			clear()
			for _, row in pool do
				row:Destroy()
			end
			table.clear(pool)
		end,
	}
end

return ListView
