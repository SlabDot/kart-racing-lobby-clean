--!strict
--@title: Loop
--[[@description:
	A repeating client task that parks itself when its work cannot matter, and can be stopped.
	Controllers otherwise each spawn a bare `while true` at boot: 29 of them today, every one still
	ticking in the lobby, in training and behind a menu for the life of the session, with no way to
	stop one and no report if its body throws.
]]

local Loop = {}

-- Per-label bookkeeping for _FrameProbe: how many of each loop are alive, and what their bodies cost.
-- Seconds between repeat reports from one loop whose body keeps throwing.
local ERROR_QUIET = 30

local live: { [string]: number } = {}
local cost: { [string]: { calls: number, seconds: number } } = {}

export type Handle = { stop: () -> () }

-- Runs `fn` every `interval` seconds while `active()` is true; while it is false the thread sleeps at
-- `idle` (default 1s) instead, so a parked loop costs one wakeup a second rather than the work. With
-- no `active` this is a plain forever-loop that you can still stop().
--
-- The body is pcall'd: a bare `while true` that throws is dead for the rest of the session, silently.
function Loop.every(interval: number, fn: () -> (), opts: { active: (() -> boolean)?, idle: number? }?): Handle
	local active = if opts then opts.active else nil
	local idle = (if opts then opts.idle else nil) or 1
	local alive = true
	-- Caller's module name, read here because the spawned thread below has no caller stack. Only the
	-- last component: the profiler truncates a label at 63 chars and the full path is 46 chars of
	-- `Players.<name>.PlayerScripts.Controllers.` before the part that identifies the loop.
	local source = debug.info(2, "s")
	local label = `Loop {string.match(source, "[^.]+$") or source}`

	live[label] = (live[label] or 0) + 1
	local meter = cost[label]
	if not meter then
		meter = { calls = 0, seconds = 0 }
		cost[label] = meter
	end

	local errors, nextErrorReport = 0, 0
	task.spawn(function()
		while alive do
			if active ~= nil and not active() then
				task.wait(idle)
				continue
			end
			local began = os.clock()
			debug.profilebegin(label)
			-- xpcall, not pcall: `fn` returns nothing, and `local ok, err = pcall(fn)` is a type error
			-- because the checker sees one return value where two are asked for.
			xpcall(fn, function(err)
				-- ONCE, THEN COUNTED. A body that throws throws every tick, so an unlatched warn here is
				-- the loudest thing a client can do: a 0.25s loop is four lines a second for the rest of
				-- the session, and it buries the one line that named the bug. The tally rides the next
				-- report, so a loop failing steadily still says how much.
				errors += 1
				if errors == 1 or os.clock() >= nextErrorReport then
					nextErrorReport = os.clock() + ERROR_QUIET
					warn(`[Loop] {label} tick errored ({errors}x), loop continues: {err}`)
				end
			end)
			debug.profileend()
			meter.calls += 1
			meter.seconds += os.clock() - began
			task.wait(interval)
		end
	end)

	return {
		stop = function()
			if alive then
				live[label] = math.max((live[label] or 1) - 1, 0)
			end
			alive = false
		end,
	}
end

-- {label -> alive, calls, ms} since the last call; the cost half is reset so each read is a window.
function Loop.census(): { [string]: { alive: number, calls: number, ms: number } }
	local out = {}
	for label, n in live do
		local meter = cost[label]
		out[label] = { alive = n, calls = meter and meter.calls or 0, ms = (meter and meter.seconds or 0) * 1000 }
		if meter then
			meter.calls, meter.seconds = 0, 0
		end
	end
	return out
end

return Loop
