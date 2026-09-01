--!strict
--@title: PropAnimator
--[[@description:
	One driver for the map decoration animators (NatureSway / SeaLife / Windmill): finds the folders
	they opt in by, and steps only the props the player can actually be looking at.

	An animator registers a folder name and a `pose` function of the clock, and gets discovery, the
	arena gate, the distance cull and the frame loop for free.

	TWO gates, and the coarse one is an event rather than a poll. A prop belongs to the arena it was
	loaded into, so the whole set switches ON when the player enters that arena and OFF when they
	leave -- a map nobody is on is not walked at all, however many are live. Inside the arena they
	are on, distance decides, re-checked a few times a second. Props that fall out either way hold
	the pose the artist placed them in.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MatchLayer = Import("Scripts/MatchLayer")
local PerfMode = Import("PerfMode")
local Conns = Import("Conns")

local PropAnimator = {}

local player = Players.LocalPlayer

-- Distances are re-checked at this rate, not per frame: these props are anchored scenery and the
-- camera cannot cross a fade band in a quarter second.
local CULL_INTERVAL = 0.25

-- The group that is live whatever arena the player is in: lobby scenery, and any shared arena, which
-- carries no match stamp because it has no single owner.
local FREE_ROAM = ""

export type Kind = {
	folder: string, -- authored opt-in folder; props may sit at any depth under it (Forest's trees do)
	class: string, -- "BasePart" or "Model"
	radius: number, -- stops stepping past this
	fade: number, -- width of the ramp inside `radius`
	match: ((Instance) -> boolean)?, -- extra test (Windmill wants only the parts named Fans)
	adopt: (Instance) -> (any?, CFrame?), -- per-prop state + its authored pose; nil state skips it
	pose: (any, number) -> CFrame, -- state, clock -> where it should be now
}

type Entry = {
	inst: Instance,
	kind: Kind,
	state: any,
	base: CFrame,
	origin: Vector3,
	parts: { BasePart }?, -- model kinds only: cached so nothing re-walks the model per frame
	offsets: { CFrame }?,
	layer: string,
	alpha: number,
}

local kinds: { [string]: Kind } = {}
local groups: { [string]: { [Instance]: Entry } } = {} -- layer -> its props
local folderEntries: { [Instance]: { Entry } } = {} -- so an arena's props leave with its folder
local live: { Entry } = {} -- the groups the player is in; only these are ever culled
local active: { Entry } = {} -- of those, the ones in range right now
local boundFolders: { [Instance]: true } = {}
local myLayer: string? = nil
local clock = 0
local cullIn = 0
local booted = false
local scheduled = false

local function groupFor(layer: string): { [Instance]: Entry }
	local g = groups[layer]
	if not g then
		g = {}
		groups[layer] = g
	end
	return g
end

local function park(entry: Entry)
	local parts, offsets = entry.parts, entry.offsets
	if parts and offsets then
		for i, part in parts do
			part.CFrame = entry.base * offsets[i]
		end
	else
		(entry.inst :: BasePart).CFrame = entry.base
	end
end

local function write(entry: Entry, target: CFrame)
	local at = if entry.alpha >= 1 then target else entry.base:Lerp(target, entry.alpha)
	local parts, offsets = entry.parts, entry.offsets
	if parts and offsets then
		for i, part in parts do
			part.CFrame = at * offsets[i]
		end
	else
		(entry.inst :: BasePart).CFrame = at
	end
end

-- Which match's arena a prop sits in. MapInstance stamps an exclusive arena with its match id before
-- parenting it, so the walk always finds one; a shared arena (MatchShareArenas) carries no stamp
-- because it has no single owner, and FREE_ROAM is right for it -- and for lobby scenery.
local function arenaLayer(inst: Instance): string
	local node: Instance? = inst
	while node and node ~= Workspace do
		local v = node:GetAttribute(MatchLayer.KART_ATTR)
		if typeof(v) == "string" and v ~= "" then
			return v
		end
		node = node.Parent
	end
	return FREE_ROAM
end

-- The arena the player is in, or the one they are watching.
local function perceivedLayer(): string
	local own = player:GetAttribute(MatchLayer.KART_ATTR)
	if typeof(own) == "string" and own ~= "" then
		return own
	end
	return MatchLayer.viewLayer(player)
end

local function addLive(entry: Entry)
	entry.alpha = 0
	table.insert(live, entry)
end

-- Rebuild the live set. Called when the player's layer changes, so the cost of an arena the player
-- is not in is paid once on the way out rather than a few times a second forever.
local function relayer()
	local mine = perceivedLayer()
	if mine == myLayer then
		return
	end
	myLayer = mine
	for _, entry in live do
		if entry.alpha > 0 then
			entry.alpha = 0
			park(entry)
		end
	end
	table.clear(live)
	table.clear(active)
	-- FREE_ROAM is always live; `mine` is only a second group when the player is actually in a match.
	local wake: { string } = if mine == FREE_ROAM then { FREE_ROAM } else { FREE_ROAM, mine }
	for _, layer in wake do
		local g = groups[layer]
		if not g then
			continue
		end
		for inst, entry in g do
			if inst.Parent then
				addLive(entry)
			else
				g[inst] = nil -- destroyed, or streamed out while this arena was off
			end
		end
	end
end

local function adopt(kind: Kind, inst: Instance): Entry?
	if not inst:IsA(kind.class) then
		return nil
	end
	if kind.match and not kind.match(inst) then
		return nil
	end
	local layer = arenaLayer(inst)
	local g = groupFor(layer)
	if g[inst] then
		return nil
	end
	local state, base = kind.adopt(inst)
	if state == nil or base == nil then
		return nil
	end
	local entry: Entry = {
		inst = inst,
		kind = kind,
		state = state,
		base = base,
		origin = base.Position,
		layer = layer,
		alpha = 0,
	}
	if kind.class == "Model" then
		-- The whole reason a model kind exists. Model:PivotTo re-walks the model's descendants on
		-- every call; three jellyfish parts times ten jellyfish times sixty frames is a lot of
		-- traversal for a rigid body whose shape never changes. Cache the parts and their offsets
		-- once and the per-frame cost is the writes themselves.
		local parts, offsets = {}, {}
		local inverse = base:Inverse()
		for _, d in (inst :: Model):GetDescendants() do
			if d:IsA("BasePart") then
				table.insert(parts, d)
				table.insert(offsets, inverse * d.CFrame)
			end
		end
		if #parts == 0 then
			return nil
		end
		entry.parts = parts
		entry.offsets = offsets
	end
	g[inst] = entry
	if layer == FREE_ROAM or layer == myLayer then
		addLive(entry)
	end
	return entry
end

local function bindFolder(folder: Instance, kind: Kind)
	if boundFolders[folder] then
		return
	end
	boundFolders[folder] = true
	local mine: { Entry } = {}
	folderEntries[folder] = mine
	local function take(d: Instance)
		local entry = adopt(kind, d)
		if entry then
			table.insert(mine, entry)
		end
	end
	for _, d in folder:GetDescendants() do
		take(d)
	end
	-- Scoped to this folder rather than to the whole Workspace: under StreamingEnabled a map's parts
	-- arrive long after the folder does, and the alternative is testing the ancestry of every
	-- instance that ever enters the world.
	Conns.instance(folder, folder.DescendantAdded:Connect(take))
	-- An arena leaving takes its props with it, rather than leaving dead entries in a group that only
	-- gets pruned the next time somebody races there. Conns, not Destroying: a server-side removal and
	-- a stream-out both reach this client as Parent = nil.
	Conns.onRelease(folder, function()
		boundFolders[folder] = nil
		folderEntries[folder] = nil
		for _, entry in mine do
			local g = groups[entry.layer]
			if g then
				g[entry.inst] = nil
				if next(g) == nil then
					groups[entry.layer] = nil
				end
			end
		end
		table.clear(mine)
		if myLayer ~= nil then
			myLayer = nil -- force the next relayer() to rebuild live without them
			relayer()
		end
	end)
end

local function scan(root: Instance)
	local kind = kinds[root.Name]
	if kind then
		bindFolder(root, kind)
	end
	for _, d in root:GetDescendants() do
		local k = kinds[d.Name]
		if k then
			bindFolder(d, k)
		end
	end
end

local function recull()
	local camera = Workspace.CurrentCamera
	local eye = if camera then camera.CFrame.Position else Vector3.zero
	table.clear(active)
	for i = #live, 1, -1 do
		local entry = live[i]
		if not entry.inst.Parent then
			local g = groups[entry.layer]
			if g then
				g[entry.inst] = nil
			end
			table.remove(live, i) -- destroyed, or streamed out from under us
			continue
		end
		local kind = entry.kind
		local d = (entry.origin - eye).Magnitude
		local alpha = math.clamp((kind.radius - d) / math.max(kind.fade, 1e-3), 0, 1)
		if alpha > 0 then
			entry.alpha = alpha
			table.insert(active, entry)
		elseif entry.alpha > 0 then
			entry.alpha = 0
			park(entry) -- back to the pose the artist placed it in, and out of the loop
		end
	end
end

-- Heartbeat, not RenderStepped: this is world-anchored scenery, so it has no business on the
-- render-critical path.
local function frame(dt: number)
	if PerfMode.on() then
		return
	end
	clock += dt
	if #live == 0 then
		return
	end
	cullIn -= dt
	if cullIn <= 0 then
		cullIn = CULL_INTERVAL
		recull()
	end
	for _, entry in active do
		write(entry, entry.kind.pose(entry.state, clock))
	end
end

-- Registered from each animator's Start. The sweep is deferred so three animators registering in the
-- same frame walk the Workspace once between them rather than once each.
function PropAnimator.register(kind: Kind)
	kinds[kind.folder] = kind
	if booted then
		scan(Workspace) -- registered late; catch up on folders that are already here
		return
	end
	if scheduled then
		return
	end
	scheduled = true
	task.defer(function()
		booted = true
		relayer()
		scan(Workspace)
		Workspace.DescendantAdded:Connect(function(inst)
			-- One name lookup for every instance that enters the world, and nothing else: the per-prop
			-- work all happens inside the folders bound above.
			local k = kinds[inst.Name]
			if k then
				bindFolder(inst, k)
			end
		end)
		player:GetAttributeChangedSignal(MatchLayer.KART_ATTR):Connect(relayer)
		player:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(relayer)
		RunService.Heartbeat:Connect(frame)
	end)
end

return PropAnimator
