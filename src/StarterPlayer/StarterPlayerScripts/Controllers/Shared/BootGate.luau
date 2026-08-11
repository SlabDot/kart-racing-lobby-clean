--@title: BootGate
--@description: Is the boot loading screen still covering the screen? Voting/selection skip opening
-- while isActive(), so a phase broadcast during boot can't leave a menu open under the overlay.

local Players = game:GetService("Players")

-- Stamped by ReplicatedFirst/LoadingScreen once the overlay has faded AND been destroyed, which is
-- the only moment that actually answers this module's question.
local DONE_ATTR = "BootScreenDone"
-- Backstop so a broken loading screen can never trap the menus shut. Longer than that screen's own
-- 30s failsafe so normal completion drives the release.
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

-- Polled rather than signalled: the attribute is set by a ReplicatedFirst script that can finish
-- before this module is ever required, and a connect made after the fact never fires.
task.spawn(function()
	local player = Players.LocalPlayer
	while player:GetAttribute(DONE_ATTR) ~= true do
		task.wait(0.1)
	end
	BootGate.release()
end)

return BootGate
