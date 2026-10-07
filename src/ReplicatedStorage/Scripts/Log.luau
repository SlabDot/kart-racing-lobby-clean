--!strict
--@title: Log
--[[@description:
	Gated console output for operational chatter — the lines that are useful while building and pure
	noise in a live server. Silent in production, on in Studio; flip either way mid-session with the
	workspace attribute "LogVerbose" (set it on the server and it reaches every client).

	Real failures keep using plain `warn`: this is not a severity system, it is a mute switch.
]]

local RunService = game:GetService("RunService")

local ATTR = "LogVerbose"

local Log = {}

-- Cached off the changed signal, not read per call: DebugFlags asks this on every kart's every
-- frame, and an attribute read there is the cost the render path is audited for.
local verbose: boolean
local function refresh()
	local a = workspace:GetAttribute(ATTR)
	verbose = if type(a) == "boolean" then a else RunService:IsStudio()
end
refresh()
workspace:GetAttributeChangedSignal(ATTR):Connect(refresh)

function Log.isVerbose(): boolean
	return verbose
end

function Log.print(...: any)
	if Log.isVerbose() then
		print(...)
	end
end

function Log.printf(fmt: string, ...: any)
	if Log.isVerbose() then
		print(string.format(fmt, ...))
	end
end

-- Makes a logger that only prints while `enabled()` returns true, checked on every call.
function Log.channel(tag: string, enabled: () -> boolean): (fmt: string, ...any) -> ()
	local prefix = `[{tag}] `
	return function(fmt: string, ...: any)
		if verbose and enabled() then
			print(prefix .. string.format(fmt, ...))
		end
	end
end

return Log
