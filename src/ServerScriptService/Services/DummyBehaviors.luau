--!strict
--@title: DummyBehaviors
--@author: wharkk
--@date: 05/23/26
--[[@description:
	AI input callbacks for KartDebug dummies. Each behavior is a function
	matching the (state, tick) -> input signature consumed by
	KartService.SpawnDummy. Kept separate from KartDebug.luau so that file
	stays focused on its command surface.

	Resolve(behavior) accepts:
	  - a function: returned as-is (caller-supplied custom behavior)
	  - a string:   looked up by name ("idle"/"straight"/"circle")
	  - nil/other:  defaults to idle
]]

local DummyBehaviors = {}

local function idleInput(_state, _tick)
	return { tick = 0, steer = 0, throttle = false, brake = false, drift = false, slow = false }
end

local function straightInput(_state, _tick)
	return { tick = 0, steer = 0, throttle = true, brake = false, drift = false, slow = false }
end

local function circleInput(_state, _tick)
	return { tick = 0, steer = 0.6, throttle = true, brake = false, drift = false, slow = false }
end

local Behaviors: { [string]: any } = {
	idle = idleInput,
	straight = straightInput,
	circle = circleInput,
}

DummyBehaviors.idle = idleInput
DummyBehaviors.straight = straightInput
DummyBehaviors.circle = circleInput

function DummyBehaviors.Resolve(behavior: any): any?
	if type(behavior) == "function" then return behavior end
	if type(behavior) == "string" then return Behaviors[behavior] end
	return Behaviors.idle
end

return DummyBehaviors
