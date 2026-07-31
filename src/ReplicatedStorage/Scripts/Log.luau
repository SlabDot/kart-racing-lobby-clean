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

function Log.isVerbose(): boolean
	local a = workspace:GetAttribute(ATTR)
	if type(a) == "boolean" then
		return a
	end
	return RunService:IsStudio()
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

return Log
