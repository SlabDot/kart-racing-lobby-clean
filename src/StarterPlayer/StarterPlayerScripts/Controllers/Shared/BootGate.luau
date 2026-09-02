--@title: BootGate
--@description: Is the boot loading screen still covering the screen? Voting/selection skip opening
-- while isActive(), so a phase broadcast during boot can't leave a menu open under the overlay.

local Players = game:GetService("Players")

-- Stamped by ReplicatedFirst/LoadingScreen once the overlay has faded AND been destroyed.
local DONE_ATTR = "BootScreenDone"
-- ...and this one as that fade STARTS. Half a second earlier, and it is the honest answer to this
-- module's question: what opens now is dressed and running by the time the fade reveals it, instead of
-- opening a beat after the player is already looking at the world behind it. On a match server that
-- beat is the difference between arriving onto the map vote and arriving onto the lobby.
local LIFTING_ATTR = "BootScreenLifting"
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
	while player:GetAttribute(LIFTING_ATTR) ~= true and player:GetAttribute(DONE_ATTR) ~= true do
		task.wait(0.1)
	end
	BootGate.release()
end)

return BootGate
