--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

return {
	Id = "Jump",
	Name = "Jump",
	Icon = "⤴️",
	Description = "Small vertical hop — clear bumps and short walls.",
	Cooldown = 3.0,
	Apply = function(state: Types.KartState)
		-- Lift the kart a few studs FIRST so the next integrator
		-- tick's surface raycast registers airborne. Without this,
		-- surface.onGround = true on the same tick → the grounded
		-- branch zeroes verticalVel (Integrator line ~804) and the
		-- jump never happens.
		state.position = state.position + Vector3.new(0, 4, 0)
		state.verticalVel = 55
		state.onGround = false
		state.justLeftGround = true
		local fwd = Vector3.new(-math.cos(state.yaw), 0, math.sin(state.yaw))
		state.airHorizontalVel = Vector3.new(fwd.X * state.velocity, 0, fwd.Z * state.velocity)
	end,
}
