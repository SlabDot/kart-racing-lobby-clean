--@title: LeakProbe
--[[@description: On-demand server growth diagnostic. mark() records memory (total + per
	DeveloperMemoryTag) and an instance census by class and by container; report() prints what grew
	since. Pure helper (no lifecycle) — driven by /leak. ]]

local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local ServerStorage = game:GetService("ServerStorage")
local SoundService = game:GetService("SoundService")
local Stats = game:GetService("Stats")

local LeakProbe = {}

local ROOTS: { Instance } = {
	workspace, ReplicatedStorage, ServerStorage, ServerScriptService, Lighting, SoundService, Players,
}

-- Deltas below this are session noise (one player's character, a pooled part), and printing them
-- buries the thing that is actually climbing.
local MIN_INSTANCE_DELTA = 8
local MIN_MB_DELTA = 0.5
local TOP_N = 12

type Snapshot = {
	at: number,
	totalMb: number,
	tags: { [string]: number },
	classes: { [string]: number },
	containers: { [string]: number },
	instances: number,
}

local baseline: Snapshot? = nil

-- Counted with an explicit stack rather than GetDescendants(): the whole point is to run this on a
-- server that is already heavy, and one array of every instance in the DataModel is its own spike.
local function countTree(root: Instance, classes: { [string]: number }): number
	local n = 0
	local stack = { root }
	while #stack > 0 do
		local inst = table.remove(stack) :: Instance
		n += 1
		local class = inst.ClassName
		classes[class] = (classes[class] or 0) + 1
		for _, child in inst:GetChildren() do
			table.insert(stack, child)
		end
	end
	return n
end

function LeakProbe.snapshot(): Snapshot
	local tags: { [string]: number } = {}
	for _, tag in Enum.DeveloperMemoryTag:GetEnumItems() do
		local ok, mb = pcall(function()
			return Stats:GetMemoryUsageMbForTag(tag)
		end)
		if ok and typeof(mb) == "number" then
			tags[tag.Name] = mb
		end
	end

	local classes: { [string]: number } = {}
	local containers: { [string]: number } = {}
	local instances = 0
	for _, root in ROOTS do
		for _, child in root:GetChildren() do
			local n = countTree(child, classes)
			local key = `{root.Name}/{child.Name}`
			containers[key] = (containers[key] or 0) + n
			instances += n
		end
	end

	return {
		at = os.clock(),
		totalMb = Stats:GetTotalMemoryUsageMb(),
		tags = tags,
		classes = classes,
		containers = containers,
		instances = instances,
	}
end

local function elapsed(seconds: number): string
	local m = math.floor(seconds / 60)
	return string.format("%dm%02ds", m, math.floor(seconds - m * 60))
end

local function deltas(now: { [string]: number }, before: { [string]: number }, floor: number): { { key: string, delta: number, value: number } }
	local rows = {}
	for key, value in now do
		local d = value - (before[key] or 0)
		if d >= floor then
			table.insert(rows, { key = key, delta = d, value = value })
		end
	end
	for key, value in before do
		if now[key] == nil and value >= floor then
			table.insert(rows, { key = key, delta = -value, value = 0 })
		end
	end
	table.sort(rows, function(a, b)
		return a.delta > b.delta
	end)
	return rows
end

local function printTop(title: string, rows: { { key: string, delta: number, value: number } }, unit: string)
	if #rows == 0 then
		return
	end
	print(`  {title}`)
	for i, row in rows do
		if i > TOP_N then
			print(`    ... {#rows - TOP_N} more`)
			break
		end
		if unit == "MB" then
			print(string.format("    %+8.1f MB   %-28s (now %.1f)", row.delta, row.key, row.value))
		else
			print(string.format("    %+8d      %-28s (now %d)", row.delta, row.key, row.value))
		end
	end
end

-- Take (or retake) the baseline every later report is measured against.
function LeakProbe.mark(): Snapshot
	local snap = LeakProbe.snapshot()
	baseline = snap
	print(string.format("[LeakProbe] baseline — %.1f MB, %d instances", snap.totalMb, snap.instances))
	return snap
end

-- Print growth since the baseline, taking one if there isn't one yet. Returns the snapshot so it can
-- be diffed by hand from the command bar.
function LeakProbe.report(): Snapshot
	local before = baseline
	if not before then
		return LeakProbe.mark()
	end

	local snap = LeakProbe.snapshot()
	print(string.format(
		"[LeakProbe] %s since baseline — %.1f MB (%+.1f), %d instances (%+d)",
		elapsed(snap.at - before.at),
		snap.totalMb, snap.totalMb - before.totalMb,
		snap.instances, snap.instances - before.instances
	))
	printTop("memory by tag", deltas(snap.tags, before.tags, MIN_MB_DELTA), "MB")
	printTop("instances by container", deltas(snap.containers, before.containers, MIN_INSTANCE_DELTA), "")
	printTop("instances by class", deltas(snap.classes, before.classes, MIN_INSTANCE_DELTA), "")
	return snap
end

return LeakProbe
