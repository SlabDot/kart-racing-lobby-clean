--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: KartAnim
--[[@description:
	Cross-client one-shot ability animations.

	The chassis cosmetics (ChassisTilt) drive the jump trick-flip, the
	drift-nitro spin and the balloon float-tilt from os.clock()-deadline fields
	on the kart's KartState (jumpTrickUntil, driftSpinUntil, balloonTiltUntil,
	plus their axis/turns/dir companions). Those deadlines are written by the
	driver's ability Apply and live only on the driver's predicted state. A
	spectator's RemoteKartView builds a SEPARATE synthetic state from replicated
	attributes and never sees them, so spectators never play the animation. The
	deadline can't simply be replicated either: os.clock() is per-process, so the
	driver's number is meaningless on another machine's clock.

	This module is the bridge. One descriptor, one field mapping, every client
	agrees:

	  stage(state, anim)        -- DRIVER: write the deadline fields locally now
	                               (owner animates immediately) AND stash the
	                               descriptor on state.pendingAnim for relay.
	  sanitize(anim) -> Anim?   -- SERVER: clamp an untrusted relayed descriptor;
	                               nil drops a malformed / illegal one.
	  applyToState(state, anim) -- SPECTATOR: re-derive the SAME deadline fields
	                               against the local clock so the already-attached
	                               ChassisTilt plays the identical animation.

	Flow: driver Apply -> KartAnim.stage -> AbilityClient relays state.pendingAnim
	over the KartAnimRelay remote -> AbilityService.sanitize + rebroadcast to
	everyone else -> each spectator's RemoteKartView calls applyToState. Network
	latency only phase-shifts the spectator's start, which reads as natural lag.

	applyToState/stage take `state: any` (not Types.KartState) so this module has
	no dependency cycle with Types; the fields it writes are declared on KartState.
]]

local KartAnim = {}

export type Anim = {
	name: string,
	duration: number, -- seconds the deadline window stays live
	turns: number?,   -- DriftSpin: whole yaw turns
	dir: number?,     -- DriftSpin: yaw sign; JumpFlip: axis sign (+/-1)
	axis: string?,    -- JumpFlip: "pitch" (somersault) | "roll" (barrel)
}

-- Whitelisted animation names. Also gates the server relay (unknown -> dropped).
local NAMES: { [string]: boolean } = {
	DriftSpin = true,
	JumpFlip = true,
	BalloonTilt = true,
}
local MAX_DURATION = 4
local MAX_TURNS = 16

-- Write the os.clock()-deadline fields ChassisTilt reads. Shared by the driver
-- (stage, immediate) and every spectator (relay receipt) so the descriptor ->
-- state-field mapping lives in exactly one place.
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
	end
	return out
end

return KartAnim
