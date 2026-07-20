--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartAnim
--[[@description:
	Cross-client one-shot ability animations (jump flip / drift spin / balloon tilt),
	driven by os.clock()-deadline fields on KartState. Since os.clock() is per-process
	and can't be replicated, this bridges driver/server/spectator:
	  stage        DRIVER: animate locally + stash descriptor for relay.
	  sanitize     SERVER: clamp an untrusted relayed descriptor.
	  applyToState SPECTATOR: re-derive deadlines against the local clock.
	state is typed `any` to avoid a dependency cycle with Types.
]]

local KartAnim = {}

export type Anim = {
	name: string,
	duration: number, -- seconds the deadline window stays live
	turns: number?,   -- DriftSpin / JumpFlip: whole rotations
	dir: number?,     -- DriftSpin: yaw sign; JumpFlip: axis sign (+/-1)
	axis: string?,    -- JumpFlip: "pitch" (somersault) | "roll" (barrel)
	-- JumpFlip only: seconds the ROTATION takes, which is not the window. The window has to outlast
	-- the spin (it gates "still tricking"), so a Jump skin that flips slower needs both widened.
	-- DriftSpin has no equivalent: its rotation always fills its window.
	time: number?,
}

-- Whitelisted animation names. Also gates the server relay (unknown -> dropped).
local NAMES: { [string]: boolean } = {
	DriftSpin = true,
	JumpFlip = true,
	BalloonTilt = true,
}
local MAX_DURATION = 4
local MAX_TURNS = 16

-- Write the os.clock()-deadline fields ChassisTilt reads. The one place the
-- descriptor -> state-field mapping lives (used by driver and spectators).
function KartAnim.applyToState(state: any, anim: Anim)
	-- Defensive: this also runs on raw relayed network data (RemoteKartView).
	if type(anim) ~= "table" or type(anim.duration) ~= "number" then return end
	local deadline = os.clock() + anim.duration
	if anim.name == "DriftSpin" then
		state.driftSpinUntil = deadline
		state.driftSpinTurns = anim.turns
		state.driftSpinDir = anim.dir
	elseif anim.name == "JumpFlip" then
		state.jumpTrickUntil = deadline
		-- Exactly one axis non-zero so the flip is a clean single-axis spin.
		state.jumpFlipPitchDir = if anim.axis == "pitch" then anim.dir else 0
		state.jumpFlipRollDir = if anim.axis == "roll" then anim.dir else 0
		-- nil = ChassisTilt's stock single flip; a Jump skin sets these to re-style the trick.
		state.jumpFlipTurns = anim.turns
		state.jumpFlipTime = anim.time
	elseif anim.name == "BalloonTilt" then
		state.balloonTiltUntil = deadline
	end
end

-- Driver-side: animate locally now AND stage the descriptor for the relay.
function KartAnim.stage(state: any, anim: Anim)
	KartAnim.applyToState(state, anim)
	state.pendingAnim = anim
end

-- Server-side: clamp an untrusted client descriptor before rebroadcast.
function KartAnim.sanitize(anim: any): Anim?
	if type(anim) ~= "table" then return nil end
	local name = anim.name
	if type(name) ~= "string" or not NAMES[name] then return nil end
	local duration = anim.duration
	if type(duration) ~= "number" or duration ~= duration then return nil end
	duration = math.clamp(duration, 0, MAX_DURATION)
	if duration <= 0 then return nil end
	local out: Anim = { name = name, duration = duration }
	if name == "DriftSpin" then
		local turns = if type(anim.turns) == "number" and anim.turns == anim.turns then anim.turns else 2
		out.turns = math.clamp(math.floor(turns + 0.5), 1, MAX_TURNS)
		out.dir = if type(anim.dir) == "number" and anim.dir < 0 then -1 else 1
	elseif name == "JumpFlip" then
		out.axis = if anim.axis == "roll" then "roll" else "pitch"
		out.dir = if type(anim.dir) == "number" and anim.dir < 0 then -1 else 1
		if type(anim.turns) == "number" and anim.turns == anim.turns then
			out.turns = math.clamp(math.floor(anim.turns + 0.5), 1, MAX_TURNS)
		end
		if type(anim.time) == "number" and anim.time == anim.time then
			out.time = math.clamp(anim.time, 0.15, MAX_DURATION)
		end
	end
	return out
end

return KartAnim
