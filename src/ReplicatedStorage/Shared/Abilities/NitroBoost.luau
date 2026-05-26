--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

return {
	Id = "NitroBoost",
	Name = "Nitro Boost",
	Icon = "🚀",
	Description = "Instant acceleration + top speed for a few seconds.",
	Cooldown = 5.0,
	Apply = function(state: Types.KartState)
		-- Reuse the existing panel-boost channel; max-rule so it
		-- stacks fairly with road boost panels.
		if 30 > state.boostMagnitude then state.boostMagnitude = 30 end
		if 1.5 > state.boostTimer then state.boostTimer = 1.5 end
	end,
}
