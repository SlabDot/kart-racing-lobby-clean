--!nonstrict
-- Mech/AbilityCast: registry of named abilities + per-caster cast lifecycle.
-- Each cast walks: validate -> onCast (cue) -> wait castTime -> onExecute
-- (or onInterrupt if cancelled). Returns a Promise that resolves with the
-- caster/target on execute or rejects with a reason string on interrupt.
-- Cooldowns are tracked via Mech/Cooldown (one shared Cooldown instance per
-- caster, keyed by ability id).
--
-- Cast.register("Fireball", {
--   castTime = 1.2, cooldown = 5, range = 30,
--   validate = function(caster, target) return target ~= nil end,
--   interruptOn = { "Damaged", "Moved" },
--   onCast      = function(caster, target) end,
--   onExecute   = function(caster, target) end,
--   onInterrupt = function(caster, target, reason) end,
-- })
-- Cast.cast(caster, "Fireball", target)
--   :andThen(function(payload) end)
--   :catch(function(reason) end)
-- Cast.interrupt(caster)             -- cancel whatever's casting
-- Cast.isCasting(caster)             -- bool

local Signal = require(script.Parent.Parent.Signal)
local Promise = require(script.Parent.Parent.Promise)
local Cooldown = require(script.Parent.Cooldown)

local AbilityCast = {}
AbilityCast.Started = Signal.new()
AbilityCast.Executed = Signal.new()
AbilityCast.Interrupted = Signal.new()

local registry = {}     -- [id] = ability def
local casting = {}      -- [caster] = { abilityId, target, startTime, resolve, reject }
local cooldowns = {}    -- [caster] = Cooldown

local function cdFor(caster)
	local cd = cooldowns[caster]
	if not cd then
		cd = Cooldown.new()
		cooldowns[caster] = cd
	end
	return cd
end

function AbilityCast.register(id: string, def)
	assert(type(id) == "string" and id ~= "", "[AbilityCast] id required")
	assert(type(def) == "table", "[AbilityCast] def table required")
	registry[id] = {
		castTime = def.castTime or 0,
		cooldown = def.cooldown or 0,
		range = def.range,
		validate = def.validate,
		interruptOn = def.interruptOn,
		onCast = def.onCast,
		onExecute = def.onExecute,
		onInterrupt = def.onInterrupt,
	}
end

function AbilityCast.get(id: string)
	return registry[id]
end

function AbilityCast.isCasting(caster): boolean
	return casting[caster] ~= nil
end

function AbilityCast.currentCast(caster)
	local c = casting[caster]
	if not c then return nil end
	return { abilityId = c.abilityId, target = c.target, startTime = c.startTime }
end

function AbilityCast.ready(caster, id: string): boolean
	local cd = cooldowns[caster]
	if not cd then return true end
	return cd:ready(id)
end

function AbilityCast.remaining(caster, id: string): number
	local cd = cooldowns[caster]
	if not cd then return 0 end
	return cd:remaining(id)
end

function AbilityCast.cast(caster, id: string, target)
	local def = registry[id]
	if not def then
		return Promise.rejected("unknown_ability:" .. tostring(id))
	end
	if casting[caster] then
		return Promise.rejected("already_casting")
	end
	local cd = cdFor(caster)
	if not cd:ready(id) then
		return Promise.rejected("on_cooldown")
	end
	if def.validate and not def.validate(caster, target) then
		return Promise.rejected("invalid_target")
	end

	return Promise.new(function(resolve, reject)
		local state = {
			abilityId = id,
			target = target,
			startTime = os.clock(),
			resolve = resolve,
			reject = reject,
		}
		casting[caster] = state

		if def.onCast then
			local ok, err = pcall(def.onCast, caster, target)
			if not ok then
				casting[caster] = nil
				reject("on_cast_error:" .. tostring(err))
				return
			end
		end
		AbilityCast.Started:Fire(caster, id, target)

		task.delay(def.castTime, function()
			if casting[caster] ~= state then return end
			casting[caster] = nil
			if def.cooldown > 0 then cd:start(id, def.cooldown) end
			if def.onExecute then
				local ok, err = pcall(def.onExecute, caster, target)
				if not ok then
					reject("on_execute_error:" .. tostring(err))
					return
				end
			end
			AbilityCast.Executed:Fire(caster, id, target)
			resolve({ caster = caster, abilityId = id, target = target })
		end)
	end)
end

function AbilityCast.interrupt(caster, reason: string?)
	local state = casting[caster]
	if not state then return false end
	casting[caster] = nil
	reason = reason or "interrupted"
	local def = registry[state.abilityId]
	if def and def.onInterrupt then
		pcall(def.onInterrupt, caster, state.target, reason)
	end
	AbilityCast.Interrupted:Fire(caster, state.abilityId, state.target, reason)
	state.reject(reason)
	return true
end

function AbilityCast.release(caster)
	AbilityCast.interrupt(caster, "released")
	local cd = cooldowns[caster]
	if cd then
		cd:Destroy()
		cooldowns[caster] = nil
	end
end

return AbilityCast
