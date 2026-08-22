--@title: Transitions
--[[@description:
	Runs every client subsystem's zone enter/exit as one ordered pass: an owner declares the zones
	it is ACTIVE in, this derives the calls, and `audit` reports what an inactive owner still holds.
	Usage + rationale in docs/zones-and-transitions.md.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Zones = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Zones"))
local PlayerState = require(script.Parent:WaitForChild("PlayerState"))

local Transitions = {}

Transitions.Zone = Zones.Zone

-- Automatic post-transition leak sweep: pcalls every owner's audit a second after each transition.
--
-- It was Studio-only, which meant it had never once fired on a real player. Every leak it exists to
-- catch is a leak about a ROUTE -- training -> match -> spectate -> leave by hand -- and play-solo
-- walks none of them, so the detector was blind exactly where the bugs are. Now: Studio, plus a
-- sampled slice of real sessions, and forceable either way from the workspace attribute.
-- Transitions.report() runs the same sweep on demand regardless.
local AUDIT_ATTR = "Kart_TransitionAudit"
local AUDIT_SAMPLE = 0.05
local sampled = math.random() < AUDIT_SAMPLE

local function auditing(): boolean
	local flag = workspace:GetAttribute(AUDIT_ATTR)
	if typeof(flag) == "boolean" then
		return flag
	end
	return RunService:IsStudio() or sampled
end

export type Owner = {
	zones: { string }?,
	enter: ((zone: string, prev: string) -> ())?,
	exit: ((zone: string, next: string) -> ())?,
	audit: (() -> string?)?,
}

type Entry = {
	name: string,
	spec: Owner,
	active: boolean,
}

local entries: { Entry } = {}
local byName: { [string]: Entry } = {}

local function activeIn(spec: Owner, zone: string): boolean
	local zones = spec.zones
	if not zones then
		return true
	end
	return table.find(zones, zone) ~= nil
end

local function call(entry: Entry, kind: string, fn: (any, any) -> (), a: string, b: string)
	local ok, err = pcall(fn, a, b)
	if not ok then
		warn(`[Transitions] {entry.name}.{kind} errored ({a} -> {b}): {err}`)
	end
end

-- Ask every inactive owner whether it is still holding something. Returns a list of
-- "<owner>: <what>" strings; empty when clean.
function Transitions.report(): { string }
	local zone = PlayerState.get()
	local leaks: { string } = {}
	for _, entry in entries do
		local audit = entry.spec.audit
		if audit and not activeIn(entry.spec, zone) then
			local ok, held = pcall(audit)
			if not ok then
				table.insert(leaks, `{entry.name}: audit errored ({held})`)
			elseif held then
				table.insert(leaks, `{entry.name}: {held}`)
			end
		end
	end
	return leaks
end

local function auditAfter(zone: string)
	if not auditing() then
		return
	end
	-- Deferred: an exit may finish asynchronously (a fade, a tween-out), and auditing in the same
	-- frame would flag work that is legitimately still unwinding.
	task.delay(1, function()
		if PlayerState.get() ~= zone then
			return
		end
		for _, leak in Transitions.report() do
			warn(`[Transitions] leak after entering {zone} -- {leak}`)
		end
	end)
end

local function dispatch(newZone: string, oldZone: string)
	-- Snapshot: a handler is allowed to register or unregister owners (the garage's exit can tear down
	-- a controller that owns one), and mutating `entries` mid-iteration would skip a neighbour.
	local snapshot = table.clone(entries)
	for _, entry in snapshot do
		if entry.active and not activeIn(entry.spec, newZone) then
			entry.active = false
			local exit = entry.spec.exit
			if exit then
				call(entry, "exit", exit, oldZone, newZone)
			end
		end
	end

	for _, entry in snapshot do
		if not entry.active and activeIn(entry.spec, newZone) then
			entry.active = true
			local enter = entry.spec.enter
			if enter then
				call(entry, "enter", enter, newZone, oldZone)
			end
		end
	end

	auditAfter(newZone)
end

-- Register a zone-scoped owner. Registration order is teardown order, so register foundational
-- owners (camera, kart) before the ones layered on them. Returns an unregister fn.
function Transitions.register(name: string, spec: Owner): () -> ()
	if byName[name] then
		warn(`[Transitions] owner {name} registered twice; replacing`)
		Transitions.unregister(name)
	end
	local entry: Entry = { name = name, spec = spec, active = false }
	byName[name] = entry
	table.insert(entries, entry)

	-- Adopt the live zone: an owner registered while its zone is already current still needs its
	-- enter to have run, or its exit will fire against state it never set up.
	local zone = PlayerState.get()
	if activeIn(spec, zone) then
		entry.active = true
		local enter = spec.enter
		if enter then
			call(entry, "enter", enter, zone, zone)
		end
	end

	return function()
		Transitions.unregister(name)
	end
end

function Transitions.unregister(name: string)
	local entry = byName[name]
	if not entry then
		return
	end
	byName[name] = nil
	local i = table.find(entries, entry)
	if i then
		table.remove(entries, i)
	end
end

-- Full teardown: exit every active owner as if leaving for `reason`, without waiting for a zone
-- change. For hard resets (a boot recovery, a failed transition) where the zone may not move but
-- everything holding a resource must let go.
function Transitions.exitAll(reason: string?)
	local zone = PlayerState.get()
	local target = reason or zone
	for _, entry in table.clone(entries) do
		if entry.active then
			entry.active = false
			local exit = entry.spec.exit
			if exit then
				call(entry, "exit", exit, zone, target)
			end
		end
	end
end

-- Coalesced, like ZoneService does on the server, and for the same reason: a zone can flick through
-- an intermediate value on its way somewhere (closing and reopening the garage inside one server
-- round-trip reads as Garage -> Lobby -> Garage). Dispatching against the settled zone collapses that
-- to nothing instead of making each owner recognise its own stale exit -- and it keeps the whole pass
-- moving together, which is what makes "every exit runs before any enter" true.
local dispatchedZone = PlayerState.get()
local queued = false

PlayerState.Changed:Connect(function()
	if queued then
		return
	end
	queued = true
	task.defer(function()
		queued = false
		local zone = PlayerState.get()
		if zone ~= dispatchedZone then
			local previous = dispatchedZone
			dispatchedZone = zone
			dispatch(zone, previous)
		end
	end)
end)

return Transitions
