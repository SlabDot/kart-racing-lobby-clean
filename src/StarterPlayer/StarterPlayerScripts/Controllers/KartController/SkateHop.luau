--!strict
--@title: SkateHop
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Space hops the skateboard, and once more in mid-air. A quirk of the skin, not an ability: no
	slot, no cooldown, no remote -- it writes the same sim fields Jump's Apply does, on the local
	kart this client already simulates.

	Space is the handbrake on every other kart, so while this is attached InputGather suppresses
	`slow`. A skateboard has no handbrake and S still brakes, so nothing is lost.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local ModuleUtils = require(Shared:WaitForChild("Utilities"):WaitForChild("ModuleUtils"))
local Karts = require(Shared:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Karts"))
local Keybinds = require(script:FindFirstAncestor("Controllers"):WaitForChild("Shared"):WaitForChild("Keybinds"))
local InputGather = require(script.Parent.Input.InputGather)

local SkateHop = {}

-- Opt-in by MODEL name, like TankSlam/KartFumes.
local HOPPERS: { [string]: boolean } = {
	Skate = true,
	-- Neither has a handbrake to lose, which is the whole cost of taking Space.
	ShoppingKart = true,
}

-- Deliberately well under the Jump ability's 110: this is an ollie over a kerb, not a launch, and
-- it costs nothing to use. The air hop is weaker again so the second beat reads as a save rather
-- than a way to climb.
local GROUND_IMPULSE = 55
local AIR_IMPULSE = 45
-- Hops available once airborne. 1 = the double jump.
local AIR_HOPS = 1
-- Same coyote window Jump uses, so a kerb or crest that drops onGround for a tick doesn't eat the
-- ground hop and silently spend an air one.
local COYOTE = 0.15
-- One press must not fire twice while the key is still settling.
local REHOP_LOCKOUT = 0.12
-- Small, because the lift only has to register airborne; the impulse does the work.
local LIFT = 2

export type Handle = { detach: () -> () }

function SkateHop.attach(kartModel: Model, state: Types.KartState): Handle
	local noop: Handle = { detach = function() end }
	if not HOPPERS[kartModel.Name] then
		return noop
	end

	local trove = ModuleUtils.Trove.new()
	local alive = true
	local airHopsLeft = AIR_HOPS
	local lastHopAt = 0

	-- The kart itself is the token, not a bare true: attach and detach across a kart swap are not
	-- guaranteed to interleave detach-first, and a plain boolean lets the outgoing kart's detach
	-- clear the incoming one's claim -- which reads as the hop key silently doing nothing.
	InputGather.slowIsHop = kartModel

	local function hop()
		if not alive or not kartModel.Parent or not InputGather.driveEnabled then
			return
		end
		local now = os.clock()
		if now - lastHopAt < REHOP_LOCKOUT then
			return
		end
		local grounded = state.onGround or (now - (state.lastGroundedAt or 0) <= COYOTE)
		if grounded then
			airHopsLeft = AIR_HOPS
		elseif airHopsLeft <= 0 then
			return
		else
			airHopsLeft -= 1
		end
		lastHopAt = now

		-- Clamped so the lift can't punch the board through a low ceiling: it bypasses the sweep.
		state.position += Vector3.new(0, Karts.ceilingClampedLift(state.position, LIFT), 0)
		state.onGround = false
		state.justLeftGround = true
		-- The hop owns its arc; a stale ramp-launch true would halve gravity under it.
		state.jumpArc = false
		-- Assigned, not max()'d: a double jump that only adds to a falling velocity feels dead.
		state.verticalVel = if grounded then GROUND_IMPULSE else AIR_IMPULSE

		-- Carry the momentum. Setting onGround ourselves skips the Integrator's takeoff block, which
		-- is what normally seeds airHorizontalVel from the ground velocity -- without this the board
		-- stops dead in the air. groundVel3D is that same along-surface velocity, so the hop changes
		-- only the vertical: an ollie mid-run keeps running. An AIR hop leaves it alone entirely, so
		-- the second beat is pure lift and never trims the flight.
		if grounded then
			local gv = state.groundVel3D
			state.airHorizontalVel = if gv
				then Vector3.new(gv.X, 0, gv.Z)
				else (state.airHorizontalVel or Vector3.zero)
		end
		-- Deliberately NOT setting cameraFollowAirUntil. That flag is the Jump ability's big-arc
		-- camera and costs +8 studs of distance and +4 of height the moment it's set -- on a kerb
		-- ollie that reads as the camera lurching every time you press the key.
	end

	trove:Add(UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return
		end
		if Keybinds.matches("slow", input) then
			hop()
		end
	end))

	trove:Connect(RunService.Heartbeat, function()
		if state.onGround then
			airHopsLeft = AIR_HOPS
		end
	end)

	return {
		detach = function()
			if not alive then
				return
			end
			alive = false
			if InputGather.slowIsHop == kartModel then
				InputGather.slowIsHop = nil
			end
			trove:Clean()
		end,
	}
end

return SkateHop
