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

local CameraShake = {}

-- Trauma: amplitude is a power of trauma, so a small hit is a tap and a big one is a slam rather
-- than the linear middle-ground that reads as constant wobble. The exponent is under 2 on purpose --
-- nothing in the game sends trauma 1, so squaring quartered every real hit.
-- Decay is slow enough that a hard hit gets ~half a second of swing: the noise runs at 19Hz, and a
-- faster decay cut it off after two or three cycles, which read as a tick rather than a shake.
local TRAUMA_DECAY = 1.15
local TRAUMA_EXP = 1.6
local NOISE_FREQ = 19
local ROT_PITCH = math.rad(4.5)
local ROT_YAW = math.rad(3.6)
local ROT_ROLL = math.rad(5.8)
local POS_LATERAL = 0.9
local POS_VERTICAL = 0.75

-- Kick: deliberately underdamped so the lens swings past centre once on the way back. That single
-- overshoot is what separates "shoved" from "teleported an inch".
local KICK_FREQ = 4.0
local KICK_ZETA = 0.42
local KICK_SPEED = 26 -- studs/s of lens velocity at amount 1
local KICK_MAX = 1.6
local KICK_PITCH_PER_STUD = math.rad(2.4)
local KICK_ROLL_PER_STUD = math.rad(3.0)

local player = Players.LocalPlayer
local reduced = false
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
	end
	read()
	player:GetAttributeChangedSignal("Setting_ReducedMotion"):Connect(read)
end

-- amount is 0..1 trauma. worldDir (optional, need not be unit) also punches the lens along that
-- direction -- pass the direction the hit pushed you, not the direction it came from.
function CameraShake.impulse(amount: number, worldDir: Vector3?)
	ensureWatch()
	if reduced or amount ~= amount or amount <= 0 then return end
	amount = math.min(amount, 1)
	trauma = math.min(1, trauma + amount)
	if worldDir and worldDir.Magnitude > 1e-3 then
		kickVel += worldDir.Unit * (KICK_SPEED * amount)
	end
end

function CameraShake.reset()
	trauma = 0
	kick = Vector3.zero
	kickVel = Vector3.zero
end

function CameraShake.apply(cf: CFrame, dt: number): CFrame
	ensureWatch()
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
	if reduced or (amp < 1e-4 and kick.Magnitude < 1e-3) then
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
