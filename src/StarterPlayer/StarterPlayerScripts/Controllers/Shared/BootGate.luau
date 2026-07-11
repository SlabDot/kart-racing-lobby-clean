--@title: BootGate
--@description: Is the join loading screen still covering the screen? LoadingScreenController
-- is the sole writer (release on join done); voting/selection skip opening while isActive().

-- Backstop so a broken loading screen can never trap the menus shut. Longer than the
-- loading screen's own 30s join failsafe so normal completion drives the release.
local FAILSAFE_SECONDS = 40

local BootGate = {}

local released = false
local waiters: { () -> () } = {}

function BootGate.isActive(): boolean
	return not released
end

-- Runs `cb` once on release; if already released, defers to next frame so callers needn't
-- branch on current state.
function BootGate.onRelease(cb: () -> ())
	if released then
		task.defer(cb)
		return
	end
	table.insert(waiters, cb)
end

function BootGate.release()
	if released then
		return
	end
	released = true
	local pending = waiters
	waiters = {}
	for _, cb in pending do
		task.spawn(cb)
	end
end

task.delay(FAILSAFE_SECONDS, BootGate.release)

return BootGate
