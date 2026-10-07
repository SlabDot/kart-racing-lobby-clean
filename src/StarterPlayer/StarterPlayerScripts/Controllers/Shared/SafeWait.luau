--!strict
--@title: SafeWait
--@description: WaitForChild that gives up instead of waiting forever. It warns with exactly what was
-- missing and returns nil, so always handle nil.

local DEFAULT_TIMEOUT = 10

local SafeWait = {}

function SafeWait.child(parent: Instance?, name: string, timeout: number?): Instance?
	if not parent then
		warn(`[SafeWait] nil parent while waiting for "{name}"`)
		return nil
	end
	local seconds = timeout or DEFAULT_TIMEOUT
	local child = parent:WaitForChild(name, seconds)
	if not child then
		warn(`[SafeWait] "{name}" not found under {parent:GetFullName()} after {seconds}s`)
	end
	return child
end

function SafeWait.path(root: Instance?, names: { string }, timeout: number?): Instance?
	local current = root
	for _, name in names do
		if not current then
			return nil
		end
		current = SafeWait.child(current, name, timeout)
	end
	return current
end

return SafeWait
