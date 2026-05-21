--!nonstrict
-- Infra/Lifecycle: tagged-instance Init/Destroy hooks. Wraps CollectionService so
-- consumers stop hand-rolling :GetTagged + GetInstanceAddedSignal + cleanup-on-
-- removed boilerplate. Idempotent: existing tagged instances are processed
-- synchronously when you bind.
--
-- local Lifecycle = require(Packages.Infra.Lifecycle)
-- local handle = Lifecycle.bind("InteractivePart", {
--   added   = function(inst) ... end,
--   removed = function(inst) ... end,
-- })
-- handle:Destroy()    -- unbinds; fires `removed` for each currently-tagged inst.
--
-- Multiple binds on the same tag are independent; one Destroy doesn't disturb
-- the others.

local CollectionService = game:GetService("CollectionService")

local Maid = require(script.Parent.Parent.Maid)

local Lifecycle = {}

function Lifecycle.bind(tag: string, hooks)
	assert(type(tag) == "string" and tag ~= "", "[Lifecycle.bind] tag required")
	hooks = hooks or {}
	local added   = hooks.added
	local removed = hooks.removed

	local maid = Maid.new()
	local seen = {}    -- [inst] = true; tracks which instances this binding has surfaced

	local function fireAdded(inst)
		if seen[inst] then return end
		seen[inst] = true
		if added then
			local ok, err = pcall(added, inst)
			if not ok then warn(string.format("[Lifecycle:%s] added threw: %s", tag, tostring(err))) end
		end
	end

	local function fireRemoved(inst)
		if not seen[inst] then return end
		seen[inst] = nil
		if removed then
			local ok, err = pcall(removed, inst)
			if not ok then warn(string.format("[Lifecycle:%s] removed threw: %s", tag, tostring(err))) end
		end
	end

	maid.addedConn = CollectionService:GetInstanceAddedSignal(tag):Connect(fireAdded)
	maid.removedConn = CollectionService:GetInstanceRemovedSignal(tag):Connect(fireRemoved)

	-- Process existing instances synchronously.
	for _, inst in ipairs(CollectionService:GetTagged(tag)) do
		task.spawn(fireAdded, inst)
	end

	local handle = {}
	handle._tag = tag
	handle._seen = seen
	function handle:Destroy()
		-- Fire `removed` for everything we've surfaced so consumers can dispose state.
		local snapshot = {}
		for inst in pairs(seen) do table.insert(snapshot, inst) end
		for _, inst in ipairs(snapshot) do fireRemoved(inst) end
		maid:Destroy()
	end
	handle.destroy = handle.Destroy
	return handle
end

-- Convenience: bind several tags at once. Returns a handle whose :Destroy
-- tears down each individual binding.
function Lifecycle.bindMany(map)
	local handles = {}
	for tag, hooks in pairs(map) do
		table.insert(handles, Lifecycle.bind(tag, hooks))
	end
	return {
		Destroy = function()
			for _, h in ipairs(handles) do h:Destroy() end
		end,
	}
end

return Lifecycle
