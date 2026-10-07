--!strict
--@title: TankSlam
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 02/08/26
--[[@description:
	Ground-smash when a heavy kart lands from a real fall. Reuses DiveStomp's authored impact
	(RocksEffect + Stomp) rather than shipping a second set of the same art, and scales it with how
	far the kart actually fell so a kerb hop is silent and a ramp landing is not.

	Cosmetic only -- no AoE, no fling on anyone else. DiveStomp is the ability that hurts people;
	this is the tank being heavy.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local KartController = script:FindFirstAncestor("KartController")

local Types = require(Kart:WaitForChild("Types"))
local ModuleUtils = require(Shared:WaitForChild("Utilities"):WaitForChild("ModuleUtils"))
local Assets = require(Shared:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Assets"))
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local VfxGate = require(KartController.Effects.VfxGate)
local ChassisTilt = require(KartController.Animation.Kart.ChassisTilt)

local TankSlam = {}

-- Opt-in by MODEL name, like KartFumes/KartFace: a slam on every kart would turn each ramp in the
-- game into a dust storm.
local SLAMMERS: { [string]: boolean } = {
	Tank = true,
}

-- Below this the landing is a kerb or a crest, not a fall, and firing on it makes the effect
-- meaningless. Full strength at FULL_FALL.
local MIN_FALL = 7
local FULL_FALL = 34
local SOURCE_ABILITY = "DiveStomp"
-- Both of DiveStomp's impact pieces, the way the ability itself plays them: the rocks are the hit,
-- the dust is what makes it read as weight rather than debris.
local VFX_NAMES = { "RocksEffect", "DustPlump" }
local SOUND_NAME = "Stomp"
-- Rate limit independent of MIN_FALL: a kart skipping along a bumpy descent can clear the fall
-- threshold repeatedly, and the burst rigs are not cheap.
local MIN_GAP = 0.35
local JOLT_MAX = 0.7

-- The authored rig ships Enabled=false emitters (it is a burst, not a loop), so parenting it is not
-- enough -- each one has to be kicked once.
local function burst(root: Instance?, scale: number)
	if not root then return end
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			local count = d:GetAttribute("EmitCount")
			d:Emit(math.max(1, math.floor((if typeof(count) == "number" then count else 18) * scale)))
		end
	end
	if root:IsA("ParticleEmitter") then
		local count = root:GetAttribute("EmitCount")
		root:Emit(math.max(1, math.floor((if typeof(count) == "number" then count else 18) * scale)))
	end
end

export type Handle = {
	detach: () -> (),
}

function TankSlam.attach(kartModel: Model, state: Types.KartState): Handle
	local noop: Handle = { detach = function() end }
	if not SLAMMERS[kartModel.Name] then
		return noop
	end

	local wasGrounded = state.onGround ~= false
	local peakY = state.position.Y
	local lastSlamAt = 0

	local trove = ModuleUtils.Trove.new()
	trove:Connect(game:GetService("RunService").Heartbeat, function()
		local grounded = state.onGround ~= false
		local y = state.position.Y

		if not grounded then
			-- Peak, not takeoff height: a kart launched UP off a ramp falls from the apex, and
			-- measuring from the lip would under-read every jump.
			if y > peakY then
				peakY = y
			end
			wasGrounded = false
			return
		end

		if not wasGrounded then
			wasGrounded = true
			local fall = peakY - y
			peakY = y
			local now = os.clock()
			if fall < MIN_FALL or now - lastSlamAt < MIN_GAP then
				return
			end
			lastSlamAt = now

			local body = kartModel:FindFirstChild("Body")
			if not (body and body:IsA("BasePart")) then
				return
			end
			local power = math.clamp((fall - MIN_FALL) / (FULL_FALL - MIN_FALL), 0, 1)

			-- Straight down: the shove is the kart's own weight arriving, not a direction it was hit
			-- from. ChassisTilt clamps it, so a huge drop can't fold the chassis.
			ChassisTilt.jolt(kartModel, Vector3.new(0, -1, 0), JOLT_MAX * (0.4 + 0.6 * power))

			if VfxGate.suppressed(kartModel) then
				return
			end
			local at = CFrame.new(Vector3.new(state.position.X, y, state.position.Z))
			local parent = MatchScene.localVfxParent()
			for _, name in VFX_NAMES do
				burst(Assets.spawnVFX(SOURCE_ABILITY, name, parent, at, 2.5), 0.5 + power)
			end
			Assets.playSound(SOURCE_ABILITY, SOUND_NAME, body, 0.55 + 0.45 * power)
		end
		peakY = y
	end)

	return {
		detach = function()
			trove:Clean()
		end,
	}
end

return TankSlam
