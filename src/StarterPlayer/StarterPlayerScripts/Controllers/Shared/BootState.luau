--@title: BootState
--@description: One owner of "where is client boot right now", plus a top-level watchdog. The
-- ModuleLoader reports phases (WaitServer/Init/Start) here; a timer started in ClientInit BEFORE
-- the loader runs fires a failure if boot never reaches Ready — so a hang anywhere (server wait,
-- a controller's Init yielding forever) surfaces a Rejoin card instead of a frozen screen, and the
-- log names the stalled phase/module. Built alongside [[BootGate]] (BootGate ungates menus; this
-- drives the loading-screen failure state).

local BootState = {}

export type Phase = "Boot" | "WaitServer" | "Load" | "Init" | "Start" | "JoinReady" | "Ready" | "Failed"

-- Backstop for the whole boot. Must exceed the loader's server-wait timeout + module budgets so
-- normal (even slow) boots reach Ready first and this never fires on a healthy client.
local WATCHDOG_SECONDS = 45

local current: Phase = "Boot"
local detail = ""
local ready = false
local failed = false
local phaseListeners: { (Phase, string) -> () } = {}
local failListeners: { (Phase, string) -> () } = {}

function BootState.set(phase: Phase, why: string?)
	if ready or failed then
		return
	end
	current = phase
	detail = why or ""
	for _, cb in phaseListeners do
		task.spawn(cb, current, detail)
	end
end

function BootState.get(): (Phase, string)
	return current, detail
end

function BootState.isReady(): boolean
	return ready
end

function BootState.hasFailed(): boolean
	return failed
end

-- Boot completed (loading screen dismissed). Disarms the watchdog.
function BootState.markReady()
	if ready or failed then
		return
	end
	ready = true
	current, detail = "Ready", ""
	for _, cb in phaseListeners do
		task.spawn(cb, current, detail)
	end
end

function BootState.onPhase(cb: (Phase, string) -> ())
	table.insert(phaseListeners, cb)
end

-- Fires once if boot fails (watchdog trip). LoadingScreenController registers here to show Rejoin.
function BootState.onFail(cb: (Phase, string) -> ())
	if failed then
		task.defer(cb, current, detail)
		return
	end
	table.insert(failListeners, cb)
end

local function fail()
	if ready or failed then
		return
	end
	failed = true
	warn(string.format("[BootState] boot watchdog tripped — stalled in phase %q %s", current, if detail ~= "" then "(" .. detail .. ")" else ""))
	local phaseAtFail, detailAtFail = current, detail
	current, detail = "Failed", detailAtFail
	for _, cb in failListeners do
		task.spawn(cb, phaseAtFail, detailAtFail)
	end
end

-- Runs on its own task.delay thread, independent of the (possibly frozen) loader main thread.
function BootState.startWatchdog(seconds: number?)
	task.delay(seconds or WATCHDOG_SECONDS, fail)
end

return BootState
