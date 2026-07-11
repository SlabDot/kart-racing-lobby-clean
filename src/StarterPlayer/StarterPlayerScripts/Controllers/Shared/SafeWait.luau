--@title: SafeWait
--@description: Bounded WaitForChild — never yields forever. On timeout it warns naming the exact
-- missing child (and, for paths, the exact link) and returns nil, turning a silent boot hang into
-- a logged, recoverable miss. Callers MUST handle nil.

local SafeWait = {}

local DEFAULT_TIMEOUT = 10

function SafeWait.child(parent: Instance?, name: string, timeout: number?): Instance?
	if not parent then
		warn(string.format("[SafeWait] nil parent while waiting for %q", name))
		return nil
	end
	local child = parent:WaitForChild(name, timeout or DEFAULT_TIMEOUT)
	if not child then
		warn(string.format("[SafeWait] %q not found under %s after %ds", name, parent:GetFullName(), timeout or DEFAULT_TIMEOUT))
	end
	return child
end

-- Walk a chain of names; warns at the exact link that fails, returns nil rather than hanging.
function SafeWait.path(root: Instance?, names: { string }, timeout: number?): Instance?
	local cur = root
	for _, n in names do
		if not cur then
			return nil
		end
		cur = SafeWait.child(cur, n, timeout)
	end
	return cur
end

return SafeWait
