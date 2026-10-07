--!strict
--@title: Loop
--@description: Use this instead of `while true do`. It sleeps while it has nothing useful to do, keeps
-- going if the body errors, and can be stopped.

local ERROR_REPORT_INTERVAL = 30
local DEFAULT_IDLE = 1

export type Handle = { stop: () -> () }

export type Options = {
	active: (() -> boolean)?,
	idle: number?,
}

type Meter = { calls: number, seconds: number }

local alive: { [string]: number } = {}
local meters: { [string]: Meter } = {}

local Loop = {}

local function labelFor(source: string): string
	-- The profiler cuts labels off at 63 characters, so only keep the module name.
	return `Loop {string.match(source, "[^.]+$") or source}`
end

local function meterFor(label: string): Meter
	local meter = meters[label] or { calls = 0, seconds = 0 }
	meters[label] = meter
	alive[label] = (alive[label] or 0) + 1
	return meter
end

-- A broken loop errors every tick, so warn once and then only every so often.
local function errorReporter(label: string): (err: any) -> ()
	local errors, nextReport = 0, 0
	return function(err: any)
		errors += 1
		local now = os.clock()
		if errors == 1 or now >= nextReport then
			nextReport = now + ERROR_REPORT_INTERVAL
			warn(`[Loop] {label} tick errored ({errors}x), loop continues: {err}`)
		end
	end
end

local function alwaysActive(): boolean
	return true
end

function Loop.every(interval: number, fn: () -> (), options: Options?): Handle
	local active = options and options.active or alwaysActive
	local idle = options and options.idle or DEFAULT_IDLE
	local label = labelFor(debug.info(2, "s"))
	local meter = meterFor(label)
	local onError = errorReporter(label)
	local running = true

	task.spawn(function()
		while running do
			if not active() then
				task.wait(idle)
				continue
			end
			local began = os.clock()
			debug.profilebegin(label)
			xpcall(fn, onError)
			debug.profileend()
			meter.calls += 1
			meter.seconds += os.clock() - began
			task.wait(interval)
		end
	end)

	return {
		stop = function()
			if running then
				running = false
				alive[label] = math.max(alive[label] - 1, 0)
			end
		end,
	}
end

-- Returns how much each loop has cost since the last time you called this.
function Loop.census(): { [string]: { alive: number, calls: number, ms: number } }
	local out = {}
	for label, count in alive do
		local meter = meters[label]
		out[label] = { alive = count, calls = meter.calls, ms = meter.seconds * 1000 }
		meter.calls, meter.seconds = 0, 0
	end
	return out
end

return Loop
