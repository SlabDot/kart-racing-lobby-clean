--!strict
--@title: View
--[[@description:
	Widget lookup for authored UI: name a screen's parts once, resolved in one traversal, and hold the
	result. Replaces `root:FindFirstChild(name, true)`, which walks the whole subtree per widget.
	See docs/ui-architecture.md. Pure helper: no Init/Start.
]]

local Conns = require(script.Parent.Conns)

local View = {}

export type Schema = { [string]: string }
export type Bound = { [string]: any }

local function depthUnder(root: Instance, node: Instance): number
	local depth, cur = 0, node.Parent
	while cur and cur ~= root do
		depth += 1
		cur = cur.Parent
	end
	return depth
end

local function walkPath(root: Instance, path: string): Instance?
	local node: Instance? = root
	for segment in string.gmatch(path, "[^/]+") do
		if not node then
			return nil
		end
		node = (node :: Instance):FindFirstChild(segment)
	end
	return node
end

-- An undeclared key errors rather than returning nil: a typo and an absent widget otherwise read the
-- same, and the bug hides for as long as the panel tolerates it.
local function guard(values: { [string]: any }, declared: { [string]: boolean }, label: string): Bound
	return setmetatable({}, {
		__index = function(_, key: string)
			if declared[key] then
				return values[key]
			end
			error(`View: "{key}" is not in the schema for {label}`, 2)
		end,
		__newindex = function()
			error("View: a bound table is read-only", 2)
		end,
	}) :: any
end

function View.bind(root: Instance, schema: Schema): Bound
	local values: { [string]: any } = {}
	local declared: { [string]: boolean } = {}
	local optional: { [string]: boolean } = {}
	local wanted: { [string]: { string } } = {}
	local searching = false

	for key, spec in schema do
		declared[key] = true
		local body = spec
		if string.sub(body, -1) == "?" then
			optional[key] = true
			body = string.sub(body, 1, -2)
		end
		if string.find(body, "/", 1, true) then
			values[key] = walkPath(root, body)
		elseif wanted[body] then
			table.insert(wanted[body], key)
		else
			wanted[body] = { key }
			searching = true
		end
	end

	if searching then
		-- Shallowest wins, and a tie warns: FindFirstChild(name, true) promises nothing about which
		-- namesake it returns, which is how a UIGradient named Equip once shadowed the Equip button.
		local best: { [string]: { node: Instance, depth: number, ties: number } } = {}
		for _, node in root:GetDescendants() do
			if wanted[node.Name] then
				local depth = depthUnder(root, node)
				local hit = best[node.Name]
				if not hit then
					best[node.Name] = { node = node, depth = depth, ties = 0 }
				elseif depth < hit.depth then
					hit.node, hit.depth, hit.ties = node, depth, hit.ties + 1
				else
					hit.ties += 1
				end
			end
		end
		for name, keys in wanted do
			local hit = best[name]
			if hit and hit.ties > 0 then
				warn(`View: "{name}" is ambiguous under {root:GetFullName()} ({hit.ties + 1} of them) -- use a path`)
			end
			for _, key in keys do
				values[key] = if hit then hit.node else nil
			end
		end
	end

	local label = root:GetFullName()
	for key, spec in schema do
		if values[key] == nil and not optional[key] then
			warn(`View: {label} has no "{spec}" (bound as {key})`)
		end
	end
	return guard(values, declared, label)
end

-- One widget by path, for a root that has no schema of its own -- a cloned row, a template. BOTH ways
-- of missing say so: a path that does not resolve, and one that resolves to the wrong class (a state
-- gradient authored beside its widget shares the name). Silence is what let a dead lookup survive a
-- session. Suffix `?` when absence is legitimate.
function View.at(root: Instance, path: string, className: string?): Instance?
	local optional = string.sub(path, -1) == "?"
	local body = if optional then string.sub(path, 1, -2) else path
	local node: Instance? = root
	for segment in string.gmatch(body, "[^/]+") do
		if not node then
			break
		end
		node = (node :: Instance):FindFirstChild(segment)
	end
	if not node then
		if not optional then
			warn(`View: {root:GetFullName()} has no "{body}"`)
		end
		return nil
	end
	if className and not node:IsA(className) then
		warn(`View: {root:GetFullName()}/{body} is a {node.ClassName}, not a {className}`)
		return nil
	end
	return node
end

local classCache: { [Instance]: { [string]: { Instance } } } = {}

-- Bind time only. The class of an authored node does not change; a set that can grow is a ListView.
function View.classes(root: Instance, className: string): { Instance }
	local byClass = classCache[root]
	if not byClass then
		byClass = {}
		classCache[root] = byClass
		Conns.onRelease(root, function()
			classCache[root] = nil
		end)
	end
	local hit = byClass[className]
	if hit then
		return hit
	end
	local found: { Instance } = {}
	for _, node in root:GetDescendants() do
		if node:IsA(className) then
			table.insert(found, node)
		end
	end
	byClass[className] = found
	return found
end

return View
