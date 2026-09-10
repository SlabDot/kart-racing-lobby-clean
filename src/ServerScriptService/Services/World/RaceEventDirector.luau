--!strict
--@title: RaceEventDirector
--[[@description:
	Runs a hard race's events as a CURVE. Each act in RaceEventConfig.Plan is an envelope over one
	event's intensity -- rise, hold, fall -- and the acts overlap: the raid thins out as the rocks
	arrive, the rocks thin out as the raid comes back. The crossing is the point. Switching one off,
	waiting, then switching the other on gave a race two loud stretches with a hole between them, and
	the hole is the part a driver notices as nothing happening.

	The plan is written in FRACTIONS of the race, so a five-minute hard race and a ten-minute one both
	get the same shape rather than the short one being cut off by the flag.

	The sky stays alive at zero: the raid's session is held open for the whole race with its ships
	patrolling and taking nobody, so a lull is a breath and not an empty map.

	Match starts and stops this; nothing else needs to know the order.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage.Config.RaceEventConfig)
local Log = require(ReplicatedStorage.Scripts.Log)
local Import = require(script:FindFirstAncestor("Services").Import)

local RaceEventDirector = {}

local SERVICE: { [string]: string } = {
	ozn = "OznInvasionService",
	boulder = "BoulderRunService",
}

type Show = {
	layer: string,
	root: Instance?,
	map: string?,
	started: number,
	length: number, -- the race's own seconds, which every fraction in the plan is measured against
	live: boolean,
	open: { [string]: boolean }, -- which services have a session right now
	heat: { [string]: number }, -- ...and what each was last told
	retryAt: { [string]: number }, -- ...and when a service that REFUSED may be asked again
}

-- A refusal is nearly always permanent for the whole race -- the map is not a hard one, it ships no
-- road nodes, the arena is somewhere else -- and every one of them prints a line saying so. Asked
-- again every TickSeconds, that is two lines a second for the length of the race. Backed off rather
-- than latched, so a dev lifting the gate mid-race (/boulder anymap) still gets their event.
local REFUSAL_BACKOFF = 15

local shows: { [string]: Show } = {}
local conn: RBXScriptConnection? = nil
local since = 0

-- One act's contribution at time `t` (seconds into the race): 0 before it, rising, held at 1, falling,
-- 0 after. Smoothstepped on both edges, because a linear ramp reads as a dial being turned and this is
-- meant to read as weather arriving.
local function envelope(act: any, t: number, length: number): number
	local at = act.at * length
	local rise, hold, fall = act.rise * length, act.hold * length, act.fall * length
	if t <= at or t >= at + rise + hold + fall then
		return 0
	end
	local x: number
	if t < at + rise then
		x = (t - at) / math.max(rise, 1e-3)
	elseif t < at + rise + hold then
		return 1
	else
		x = 1 - (t - at - rise - hold) / math.max(fall, 1e-3)
	end
	x = math.clamp(x, 0, 1)
	return x * x * (3 - 2 * x)
end

local function heatFor(event: string, t: number, length: number): number
	local best = 0
	for _, act in Config.Plan do
		if act.event == event then
			best = math.max(best, envelope(act, t, length))
		end
	end
	return best
end

local function openService(show: Show, event: string, now: number): boolean
	if show.open[event] then
		return true
	end
	local waitUntil = show.retryAt[event]
	if waitUntil and now < waitUntil then
		return false
	end
	local name = SERVICE[event]
	if not name or not Import(name).start(show.root, show.layer, show.map, 0) then
		show.retryAt[event] = now + REFUSAL_BACKOFF
		return false
	end
	show.retryAt[event] = nil
	show.open[event] = true
	return true
end

local function closeService(show: Show, event: string)
	if not show.open[event] then
		return
	end
	show.open[event] = false
	Import(SERVICE[event]).stop(show.layer)
end

local function stepShow(show: Show, now: number)
	local t = now - show.started
	for event, name in SERVICE do
		local heat = heatFor(event, t, show.length)
		-- The raid is held open at zero (ships patrolling, nobody hunted); the rock is not, because
		-- there is no gentle version of being run over -- at zero it is simply gone.
		local wantOpen = heat > 0 or (event == "ozn" and Config.KeepSkyAlive)
		if wantOpen then
			if openService(show, event, now) and show.heat[event] ~= heat then
				show.heat[event] = heat
				Import(name).setIntensity(show.layer, heat)
			end
		else
			closeService(show, event)
			show.heat[event] = nil
		end
	end
end

local function tick(dt: number)
	since += dt
	if since < Config.TickSeconds then
		return
	end
	since = 0
	local now = os.clock()
	local any = false
	for _, show in shows do
		if show.live then
			any = true
			stepShow(show, now)
		end
	end
	if not any and conn then
		conn:Disconnect()
		conn = nil
	end
end

--- `length` is the race's own clock in seconds; every fraction in the plan is read against it.
function RaceEventDirector.start(mapRoot: Instance?, layer: string, mapName: string?, length: number?)
	if shows[layer] or not Config.Enabled then
		return
	end
	local show: Show = {
		layer = layer,
		root = mapRoot,
		map = mapName,
		started = os.clock(),
		length = math.max(length or 0, 60),
		live = true,
		open = {},
		heat = {},
		retryAt = {},
	}
	shows[layer] = show
	if not conn then
		conn = RunService.Heartbeat:Connect(tick)
	end
	Log.printf("[Events] %s: plan running over %.0fs", layer, show.length)
end

function RaceEventDirector.stop(layer: string)
	local show = shows[layer]
	shows[layer] = nil
	if show then
		show.live = false
	end
	for _, name in SERVICE do
		Import(name).stop(layer)
	end
	if next(shows) == nil and conn then
		conn:Disconnect()
		conn = nil
	end
end

--- What each race's events are doing right now, for /events and the console.
function RaceEventDirector.status(): string
	local out = {}
	for layer, show in shows do
		local t = os.clock() - show.started
		table.insert(out, string.format("%s %.0fs: ozn %.2f rocks %.2f", layer, t,
			heatFor("ozn", t, show.length), heatFor("boulder", t, show.length)))
	end
	return if #out > 0 then table.concat(out, " | ") else "no race running the plan"
end

function RaceEventDirector:Init() end

function RaceEventDirector:Start() end

return RaceEventDirector
