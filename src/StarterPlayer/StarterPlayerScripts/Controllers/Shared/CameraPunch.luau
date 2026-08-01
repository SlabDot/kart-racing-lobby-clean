--!strict
--@title: CameraPunch
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Two additive framing pulses the owning camera folds into its own stack: a FOV punch (degrees)
	and a dolly (studs of trail distance). Both swell fast and ease back, so a cast or a hit
	momentarily reframes the shot without the camera ever leaving its normal rules.

	Separate from CameraShake on purpose: shake perturbs the finished pose, these two change what
	the camera is framing, so they have to be read BEFORE the pose is built.
]]

local CameraPunch = {}

-- Envelope, not a spring: the peak rides in on ATTACK and bleeds out on DECAY, so a punch can
-- never oscillate. FOV that wobbles reads as a bug rather than an impact.
local ATTACK_TAU = 0.05
local DECAY_TAU = 0.3
-- The level chases a target that is already decaying under it, so it only ever reaches ~72% of the
-- request. Scaled up here so a caller asking for 12 degrees actually SEES 12 (peak lands ~0.10s in,
-- gone by ~0.75s) and the recipe tables mean what they say.
local PEAK_COMPENSATION = 1.39
local FOV_LIMIT = 30
local DOLLY_LIMIT = 12

local fovPending = 0
local fovLevel = 0
local dollyPending = 0
local dollyLevel = 0

-- Peaks don't stack into a pile-up: the strongest live pulse wins, so three casts in a second read
-- as the biggest of the three rather than a lens that keeps widening.
local function stronger(current: number, add: number): number
	return if math.abs(add) > math.abs(current) then add else current
end

-- Positive widens the lens, negative pushes in.
function CameraPunch.fov(deg: number)
	if deg ~= deg or deg == 0 then return end
	fovPending = stronger(fovPending, math.clamp(deg, -FOV_LIMIT, FOV_LIMIT) * PEAK_COMPENSATION)
end

-- Positive pulls the rig back, negative shoves it toward the kart.
function CameraPunch.dolly(studs: number)
	if studs ~= studs or studs == 0 then return end
	dollyPending = stronger(dollyPending, math.clamp(studs, -DOLLY_LIMIT, DOLLY_LIMIT) * PEAK_COMPENSATION)
end

function CameraPunch.reset()
	fovPending, fovLevel, dollyPending, dollyLevel = 0, 0, 0, 0
end

-- Advance one frame and hand back both offsets. The owning camera calls this once, before it
-- builds its pose.
function CameraPunch.step(dt: number): (number, number)
	dt = math.clamp(dt, 0, 1 / 15)
	local attack = 1 - math.exp(-dt / ATTACK_TAU)
	local decay = 1 - math.exp(-dt / DECAY_TAU)

	fovLevel += (fovPending - fovLevel) * attack
	dollyLevel += (dollyPending - dollyLevel) * attack
	fovPending -= fovPending * decay
	dollyPending -= dollyPending * decay

	if math.abs(fovLevel) < 1e-3 and math.abs(fovPending) < 1e-3 then
		fovLevel, fovPending = 0, 0
	end
	if math.abs(dollyLevel) < 1e-3 and math.abs(dollyPending) < 1e-3 then
		dollyLevel, dollyPending = 0, 0
	end
	return fovLevel, dollyLevel
end

return CameraPunch
