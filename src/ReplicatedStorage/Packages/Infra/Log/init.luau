--!nonstrict
-- Infra/Log: scoped leveled logger. Per-module tag, runtime level threshold.
--
-- local log = Log.scope("PlotLifecycle")
-- log:info("attached to plot", plotId)
-- log:warn("slow assignment")
-- log:error("missing folder")
-- Log.setLevel("warn")    -- silence info+debug

local LEVELS = { debug = 1, info = 2, warn = 3, error = 4 }
local Log = {}
local threshold = LEVELS.info

local Scope = {}
Scope.__index = Scope

local function fmt(level, scope, parts)
	local pieces = { string.format("[%s] [%s]", scope, level:upper()) }
	for _, p in ipairs(parts) do table.insert(pieces, tostring(p)) end
	return table.concat(pieces, " ")
end

function Scope:debug(...) if LEVELS.debug >= threshold then print(fmt("debug", self._name, table.pack(...))) end end
function Scope:info(...)  if LEVELS.info  >= threshold then print(fmt("info",  self._name, table.pack(...))) end end
function Scope:warn(...)  if LEVELS.warn  >= threshold then warn(fmt("warn",  self._name, table.pack(...))) end end
function Scope:error(...) if LEVELS.error >= threshold then warn(fmt("error", self._name, table.pack(...))) end end

function Log.scope(name: string)
	return setmetatable({ _name = name }, Scope)
end

function Log.setLevel(name: string)
	threshold = LEVELS[name:lower()] or LEVELS.info
end

return Log
