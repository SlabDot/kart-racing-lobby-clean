--!strict
--@title: CameraShake
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Additive camera shake, sampled by whichever camera owns the frame. Two channels:
	trauma (decaying noise -- the generic "that hurt") and kick (a damped spring punched along a
	world direction, so an impact reads as a shove from where it came from). Both are event-driven:
	nothing here is meant to be held down, so the lens is still unless something hit you.

	Nothing here touches Workspace.CurrentCamera: apply() takes a CFrame and returns it offset, so a
	camera stays the single writer of its own pose.
]]

local Players = game:GetService("Players")

local Haptics = require(script.Parent:WaitForChild("Haptics"))
local InputMode = require(script.Parent:WaitForChild("InputMode"))

local CameraShake = {}

-- One dial over every shake in the game, for when the whole thing needs to come down (or up)
-- without re-balancing each feeder against the others.
local MASTER = 1.0

-- The player's own dial on top of MASTER (Settings > Video). 0 means the lens never moves.
local SHAKE_PREF = "Setting_CameraShake"

-- A touch device never shakes, and there is deliberately no setting that brings it back: a phone
-- renders at around half the rate the noise channel is tuned for, so the same impulse that reads as a
-- hit on a PC reads as the whole screen lurching. The Settings > Video row is hidden there to match.
-- Haptics still fire — this is about what the lens does to your eyes, not about feeling the hit.

-- Trauma: amplitude is a power of trauma, so a small hit is a tap and a big one is a slam rather
-- than the linear middle-ground that reads as constant wobble. The exponent is under 2 on purpose --
-- nothing in the game sends trauma 1, so squaring quartered every real hit.
-- Decay ends a hard hit in ~a third of a second: long enough for a few swings at 16Hz, short enough
-- that the lens is settled again before the player has to steer out of what hit them.
local TRAUMA_DECAY = 1.5
local TRAUMA_EXP = 1.6
local NOISE_FREQ = 16
-- Roll is deliberately the smallest axis: tipping the horizon is what turns shake into nausea, and
-- it's the one players read as "the camera is broken" rather than "I got hit".
local ROT_PITCH = math.rad(2.6)
local ROT_YAW = math.rad(2.0)
local ROT_ROLL = math.rad(2.2)
local POS_LATERAL = 0.45
local POS_VERTICAL = 0.4

-- Kick: deliberately underdamped so the lens swings past centre once on the way back. That single
-- overshoot is what separates "shoved" from "teleported an inch".
local KICK_FREQ = 4.0
local KICK_ZETA = 0.5
local KICK_SPEED = 16 -- studs/s of lens velocity at amount 1
local KICK_MAX = 1.0
local KICK_PITCH_PER_STUD = math.rad(1.8)
local KICK_ROLL_PER_STUD = math.rad(2.0)

local player = Players.LocalPlayer
local reduced = false
local userScale = 1
local touchDevice = false
local watching = false

local trauma = 0
local kick = Vector3.zero
local kickVel = Vector3.zero
local t = 0

local function ensureWatch()
	if watching or not player then return end
	watching = true
	local function read()
		reduced = player:GetAttribute("Setting_ReducedMotion") == true
		userScale = math.clamp(tonumber(player:GetAttribute(SHAKE_PREF)) or 1, 0, 2)
		touchDevice = InputMode.isTouchDevice()
	end
	read()
	InputMode.changed(read) -- also covers the Studio force-touch attribute
	player:GetAttributeChangedSignal("Setting_ReducedMotion"):Connect(read)
	player:GetAttributeChangedSignal(SHAKE_PREF):Connect(function()
		read()
		if userScale <= 0 then -- drop what is already swinging, or the lens keeps moving after the switch
			trauma, kick, kickVel = 0, Vector3.zero, Vector3.zero
		end
	end)
end

-- amount is 0..1 trauma. worldDir (optional, need not be unit) also punches the lens along that
-- direction -- pass the direction the hit pushed you, not the direction it came from.
function CameraShake.impulse(amount: number, worldDir: Vector3?)
	ensureWatch()
	if amount ~= amount or amount <= 0 then return end
	-- Rumble rides the same call every impact already makes, so a feeder never has to remember to buzz
	-- as well as shake. Sent BEFORE the ReducedMotion gate on purpose: that setting is about what the
	-- CAMERA does to your eyes — a player who turns it off to stop the lens moving has not asked to
	-- stop feeling hits, and Haptics has its own switch (Setting_Vibration).
	Haptics.impulse(amount)
	if touchDevice or reduced or userScale <= 0 then return end
	amount = math.min(amount * MASTER * userScale, 1)
	trauma = math.min(1, trauma + amount)
	if worldDir and worldDir.Magnitude > 1e-3 then
		kickVel += worldDir.Unit * (KICK_SPEED * amount)
	end
end

function CameraShake.reset()
	trauma = 0
	kick = Vector3.zero
	kickVel = Vector3.zero
	-- Whoever resets the shake is tearing down the thing that caused it (a kart despawn, a zone
	-- change), and rumble is hardware state that outlives the script unless it is told otherwise.
	Haptics.stop()
end

function CameraShake.apply(cf: CFrame, dt: number): CFrame
	ensureWatch()
	if touchDevice then
		return cf -- impulse() never fed the channels either, so there is nothing left swinging
	end
	dt = math.clamp(dt, 0, 1 / 15)
	t += dt

	trauma = math.max(0, trauma - TRAUMA_DECAY * dt)

	-- Semi-implicit Euler (velocity first) so a hard impulse can't overshoot the step.
	local w = KICK_FREQ * 2 * math.pi
	kickVel -= (kick * (w * w) + kickVel * (2 * KICK_ZETA * w)) * dt
	kick += kickVel * dt
	if kick.Magnitude > KICK_MAX then
		kick = kick.Unit * KICK_MAX
	end

	local amp = trauma ^ TRAUMA_EXP
	if reduced or userScale <= 0 or (amp < 1e-4 and kick.Magnitude < 1e-3) then
		return cf
	end

	-- Perlin over a shared clock with per-axis seeds: continuous, so the shake sweeps rather than
	-- strobing the way per-frame random offsets do.
	local nx = math.noise(t * NOISE_FREQ, 0.0) * 2
	local ny = math.noise(t * NOISE_FREQ, 3.7) * 2
	local nz = math.noise(t * NOISE_FREQ, 8.1) * 2

	local pitch = nx * ROT_PITCH * amp
	local yaw = ny * ROT_YAW * amp
	local roll = nz * ROT_ROLL * amp
	local offset = Vector3.new(ny * POS_LATERAL * amp, nz * POS_VERTICAL * amp, 0)

	-- Couple the kick into rotation: a lens shoved sideways also rolls, one shoved down also
	-- pitches, so a hit tips the horizon instead of sliding the frame flatly across.
	local kl = cf:VectorToObjectSpace(kick)
	pitch += kl.Y * KICK_PITCH_PER_STUD
	roll += -kl.X * KICK_ROLL_PER_STUD

	return (cf + kick) * CFrame.new(offset) * CFrame.Angles(pitch, yaw, roll)
end

return CameraShake
