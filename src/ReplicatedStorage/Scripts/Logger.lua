--[[
	Logger — structured, category-prefixed game logger.

	A single logger module shared between server and client. Each subsystem
	creates its own scope so log lines self-identify, errors get stack
	traces, and crashes during boot are captured globally instead of
	silently killing init.

	Quick reference:

	    local Logger = require(ReplicatedStorage.Scripts.Logger)
	    local log    = Logger.scope("Shop")

	    log:debug("rolling shop tier=%d gold=%d", tier, gold)
	    log:info("granted %s to slot %d", id, slot)
	    log:warn("pool empty for cost %d", cost)
	    log:error("expected unit at uid=%s, got nil", uid)

	    -- Protected execution — logs the error WITH stack trace and
	    -- returns false instead of throwing. Use to wrap any boot step
	    -- whose failure shouldn't take down the rest of init.
	    log:guard("BotManager.Init", BotManager.Init, deps)

	    -- Time a block. Returns a stop() function.
	    local stop = log:time("CombatSim.Tick")
	    -- ...work...
	    stop()  -- prints "CombatSim.Tick took 4.2ms"

	Filtering:
	    Logger.SetMinLevel("INFO")     -- hide DEBUG
	    Logger.Mute("Bot")             -- silence one category
	    Logger.Unmute("Bot")

	Output format:
	    [+  0.123s][S][INFO ][Shop] granted naruto to slot 1
	    [+  1.456s][C][WARN ][Camera] tried to LockToBoard before slot was assigned
	    [+  3.789s][S][ERROR][Boot] BotManager.Init crashed: attempt to index nil ...

	The single-char S/C is the side (Server/Client), so when both halves
	of the game log to the Studio output you can tell who said what.
--]]

local RunService = game:GetService("RunService")

local Logger = {}

local START_CLOCK = os.clock()
local IS_SERVER   = RunService:IsServer()
local SIDE_TAG    = IS_SERVER and "S" or "C"

local LEVELS = { DEBUG = 1, INFO = 2, WARN = 3, ERROR = 4 }
local minLevel = LEVELS.DEBUG
local muted    = {}  -- [category] = true

--------------------------------------------------------------------------
-- Internal helpers
--------------------------------------------------------------------------
local function elapsed()
	return string.format("+%6.2fs", os.clock() - START_CLOCK)
end

-- Forgiving format — if string.format fails (bad specifier or wrong arg
-- count) we fall back to space-joining everything so a logging bug never
-- becomes the actual crash.
local function safeFormat(fmt, ...)
	local n = select("#", ...)
	if n == 0 then return tostring(fmt) end
	local ok, result = pcall(string.format, tostring(fmt), ...)
	if ok then return result end
	local parts = { tostring(fmt) }
	for i = 1, n do parts[#parts + 1] = tostring((select(i, ...))) end
	return table.concat(parts, " ")
end

local function emit(level, category, msg)
	if muted[category] then return end
	if (LEVELS[level] or 0) < minLevel then return end
	local line = string.format("[%s][%s][%-5s][%s] %s",
		elapsed(), SIDE_TAG, level, category, msg)
	if level == "ERROR" or level == "WARN" then
		warn(line)
	else
		print(line)
	end
end

--------------------------------------------------------------------------
-- Scope object
--------------------------------------------------------------------------
local Scope = {}
Scope.__index = Scope

function Scope:debug(fmt, ...) emit("DEBUG", self.category, safeFormat(fmt, ...)) end
function Scope:info (fmt, ...) emit("INFO",  self.category, safeFormat(fmt, ...)) end
function Scope:warn (fmt, ...) emit("WARN",  self.category, safeFormat(fmt, ...)) end
function Scope:error(fmt, ...) emit("ERROR", self.category, safeFormat(fmt, ...)) end

-- Protected call with stack-trace logging. Returns (ok, result|err).
-- `label` is included in the error line so you can tell *which* step
-- crashed when many are wrapped in a row.
function Scope:guard(label, fn, ...)
	local ok, errOrResult = xpcall(fn, debug.traceback, ...)
	if not ok then
		self:error("%s crashed:\n%s", label, errOrResult)
		return false, errOrResult
	end
	return true, errOrResult
end

-- Stopwatch helper. `local stop = log:time("Foo"); ...; stop()`.
function Scope:time(label)
	local t0 = os.clock()
	return function()
		local dt = (os.clock() - t0) * 1000
		self:debug("%s took %.1fms", label, dt)
	end
end

-- One-shot lifecycle marker — useful for "X happened" with optional kv data.
-- Example:  log:event("slot_assigned", { slot = 3, podiumX = 12.5 })
function Scope:event(name, data)
	if type(data) ~= "table" then
		self:info("• %s", name)
		return
	end
	local parts = {}
	for k, v in pairs(data) do
		parts[#parts + 1] = string.format("%s=%s", tostring(k), tostring(v))
	end
	self:info("• %s  %s", name, table.concat(parts, " "))
end

--------------------------------------------------------------------------
-- Module API
--------------------------------------------------------------------------
function Logger.scope(category)
	return setmetatable({ category = tostring(category) }, Scope)
end

function Logger.SetMinLevel(level)
	minLevel = LEVELS[string.upper(tostring(level))] or LEVELS.DEBUG
end

function Logger.Mute(category)   muted[category] = true end
function Logger.Unmute(category) muted[category] = nil  end

--------------------------------------------------------------------------
-- Global uncaught-error capture (server side).
-- ScriptContext.Error fires on any uncaught script error. Without this,
-- a single server crash can leave you staring at an unexplained silence.
--------------------------------------------------------------------------
if IS_SERVER then
	local globalLog = Logger.scope("Uncaught")
	game:GetService("ScriptContext").Error:Connect(function(message, trace, scriptInst)
		local where = scriptInst and scriptInst:GetFullName() or "<?>"
		globalLog:error("in %s: %s\n%s", where, message, trace)
	end)
end

return Logger
