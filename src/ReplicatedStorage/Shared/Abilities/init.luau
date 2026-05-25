--!strict
--@title: AbilityConfigs
--[[@description:
	Catalog of equippable kart abilities. Each entry defines cooldown +
	an Apply function that mutates the kart's state when the ability
	fires. Apply runs on the driver's client (driver-authoritative
	simulation); the server only validates ownership + cooldown.

	To add a new ability:
	  1. Add an entry below.
	  2. Add its id to a player's OwnedAbilities (DataService or via
	     /grantability admin command).
	  3. Optionally set their EquippedAbility to the new id.
	  4. The AbilityClient + AbilityService pipelines pick it up
	     automatically -- no codegen step required.
]]

local Types = require(script.Parent.Kart:WaitForChild("Types"))

export type Ability = {
	Cooldown: number,
	Apply: (state: Types.KartState) -> (),
}

local AbilityConfigs = {}

local Catalog: { [string]: Ability } = {
	Jump = {
		Cooldown = 3.0,
		Apply = function(state)
			-- Small vertical hop. Setting verticalVel > 0 + clearing onGround
			-- makes the airborne branch take over next tick; the existing
			-- ramp-launch / gravity loop handles the arc.
			state.verticalVel = 40
			state.onGround = false
			state.justLeftGround = true
			local fwd = Vector3.new(-math.cos(state.yaw), 0, math.sin(state.yaw))
			state.airHorizontalVel = Vector3.new(fwd.X * state.velocity, 0, fwd.Z * state.velocity)
		end,
	},
	Boost = {
		Cooldown = 5.0,
		Apply = function(state)
			-- Forward speed surge via the existing panel-boost channel.
			-- Stacks max-rule with any concurrent panel boost.
			if 30 > state.boostMagnitude then state.boostMagnitude = 30 end
			if 1.5 > state.boostTimer then state.boostTimer = 1.5 end
		end,
	},
}

function AbilityConfigs.get(id: string): Ability?
	return Catalog[id]
end

function AbilityConfigs.exists(id: string): boolean
	return Catalog[id] ~= nil
end

function AbilityConfigs.allIds(): { string }
	local ids: { string } = {}
	for id in Catalog do table.insert(ids, id) end
	table.sort(ids)
	return ids
end

return AbilityConfigs
