--!strict
--@title: AbilityCameraFX
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	What an ability does to the CAMERA, as one data row per ability: shake, a FOV punch, a dolly,
	and a tinted screen pulse. The caster gets the full dose; everyone else gets it scaled by the
	row's `world` factor and faded by distance, so a bang across the track is felt, not just seen.

	Fed from AbilityFX's AbilityActivated listener -- no ability module has to know the camera exists.
]]

local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local CameraShake = Import("CameraShake")
local CameraPunch = Import("CameraPunch")
local ChassisTilt = Import("ChassisTilt")
local HitVignette = Import("HitVignette")

local AbilityCameraFX = {}

-- One row per ability, and the tuning dial for how a cast FEELS.
--   shake  0..1 trauma          fov  degrees (+ widens, - punches in)
--   dolly  studs the rig backs off      flash 0..1 screen pulse      blur  peak blur size
--   world  0..1 of the whole row that nearby players get; 0 = the caster's business only.
--   recoil 0..1 lurch of the CASTING kart itself, which every viewer sees (it's the kart's own
--          animation, not a camera effect) -- a cast should cost the chassis something.
-- Abilities whose bang lands LATER than the cast (drops, mines, thrown things) keep world = 0 on
-- purpose: a shake at cast time would fire in the wrong place at the wrong moment.
type Recipe = {
	shake: number,
	fov: number?,
	dolly: number?,
	flash: number?,
	blur: number?,
	world: number?,
	recoil: number?,
}

local RECIPES: { [string]: Recipe } = {
	-- The two speed abilities carry no shake at all: going fast is sold by FOV and the rig backing
	-- off, and trauma on top of that just reads as a crash you asked for.
	NitroBoost = { shake = 0, fov = 12, dolly = 2.5, flash = 0.2, recoil = 0.5 },
	Jump = { shake = 0, fov = 5, dolly = 1.2, recoil = 0.2 }, -- takeoff/landing shake already carries the hop
	Shield = { shake = 0, fov = -3, flash = 0.25, recoil = 0.2 },
	Shockwave = { shake = 0.4, fov = 16, dolly = 3.5, flash = 0.5, blur = 8, world = 0.8, recoil = 0.9 },
	BlackHole = { shake = 0.34, fov = 14, dolly = 4, flash = 0.45, blur = 10, world = 0.7, recoil = 0.7 },
	Invisibility = { shake = 0, fov = -4, flash = 0.3, blur = 5, recoil = 0.15 },
	BalloonBoost = { shake = 0, fov = 8, dolly = 2, recoil = 0.35 },
	MiniMode = { shake = 0, fov = -8, flash = 0.2, recoil = 0.2 }, -- lens closes in as the kart shrinks
	TNTDrop = { shake = 0.1, fov = 5, flash = 0.15, recoil = 0.3 },
	TripMine = { shake = 0, fov = 4, recoil = 0.25 },
	OilSpill = { shake = 0, fov = 3, recoil = 0.2 },
	SpikeStrip = { shake = 0, fov = 3, recoil = 0.2 },
	SmokeScreen = { shake = 0, fov = 4, blur = 4, recoil = 0.2 },
	Magnetizer = { shake = 0.2, fov = 9, flash = 0.3, world = 0.35, recoil = 0.4 },
	BEWARE = { shake = 0.2, fov = 10, flash = 0.35, world = 0.4, recoil = 0.5 },
	CutTheBrakes = { shake = 0, fov = 6, flash = 0.3, recoil = 0.3 },
	SlimeThrow = { shake = 0.1, fov = 6, flash = 0.2, recoil = 0.45 },
	CloneCar = { shake = 0.14, fov = 8, dolly = 2, flash = 0.25, world = 0.2, recoil = 0.4 },
	FreakyFriday = { shake = 0.26, fov = 14, dolly = 3, flash = 0.5, blur = 8, world = 0.3, recoil = 0.6 },
	Rocket = { shake = 0.24, fov = 10, dolly = 2, flash = 0.25, world = 0.2, recoil = 0.65 }, -- the launch, not the hit
	GiantMode = { shake = 0.42, fov = 18, dolly = 6, flash = 0.4, world = 0.7, recoil = 0.8 },
	DiveStomp = { shake = 0.3, fov = 12, dolly = 3, flash = 0.3, world = 0.3, recoil = 0.7 },
	DiscoFever = { shake = 0.18, fov = 10, flash = 0.5, world = 0.4, recoil = 0.5 },
	FrostBlast = { shake = 0.26, fov = 10, flash = 0.4, blur = 5, world = 0.45, recoil = 0.55 },
	FrostNova = { shake = 0.34, fov = 14, dolly = 3, flash = 0.5, blur = 7, world = 0.6, recoil = 0.8 },
	IceLance = { shake = 0.16, fov = 8, flash = 0.25, world = 0.2, recoil = 0.5 },
	Shatterwave = { shake = 0.4, fov = 16, dolly = 3.5, flash = 0.5, blur = 8, world = 0.75, recoil = 0.9 },
	UFO = { shake = 0.2, fov = 10, dolly = 3, flash = 0.3, world = 0.35, recoil = 0.5 },
}

-- shake = 0 on a row is a decision, not a gap: an ability you cast on yourself (shield, mini, oil,
-- smoke) is sold by the FOV move and the chassis recoil. Trauma is reserved for things that BANG, so
-- that when the lens does shake it still means something.
local DEFAULT: Recipe = { shake = 0.08, fov = 5, flash = 0.15, recoil = 0.3 }

-- Being on the receiving end of a targeted ability: the lens snaps in and the screen goes red for
-- a beat, so a hit you didn't see coming still registers as something that happened TO you.
local VICTIM: Recipe = { shake = 0.3, fov = -6, flash = 0.45 }
local VICTIM_TINT = Color3.fromRGB(255, 70, 70)

local NEAR = 30 -- full strength inside this radius
local FAR = 200

-- Screen pulse envelope. Attack is a couple of frames so a cast lands on the same beat as its
-- sound; the long decay is what stops it reading as a strobe.
local FLASH_ATTACK_TAU = 0.05
local FLASH_DECAY_TAU = 0.45
local FLASH_TINT_MIX = 0.35 -- how far toward the ability colour a full-strength flash pulls
local FLASH_BRIGHTNESS = 0.1
local FLASH_CONTRAST = 0.14
local FLASH_SATURATION = 0.25

local player = Players.LocalPlayer

local cc: ColorCorrectionEffect? = nil
local blurFx: BlurEffect? = nil
local flashLevel = 0
local flashPending = 0
local flashColor = Color3.new(1, 1, 1)
local blurLevel = 0
local blurPending = 0
local pulseConn: RBXScriptConnection? = nil

local function reducedMotion(): boolean
	return player ~= nil and player:GetAttribute("Setting_ReducedMotion") == true
end

-- Created on demand and left parented to Lighting: LightingController only parks the effects it
-- captured as the baseline at boot, so a late arrival like this rides through every preset swap.
-- Disabled at rest, so an idle race pays nothing for it.
local function effects(): (ColorCorrectionEffect, BlurEffect)
	local c = cc
	if not c or not c.Parent then
		c = Instance.new("ColorCorrectionEffect")
		c.Name = "_AbilityPulseCC"
		c.Enabled = false
		c.Parent = Lighting
		cc = c
	end
	local b = blurFx
	if not b or not b.Parent then
		b = Instance.new("BlurEffect")
		b.Name = "_AbilityPulseBlur"
		b.Size = 0
		b.Enabled = false
		b.Parent = Lighting
		blurFx = b
	end
	return c, b
end

local function stepPulse(dt: number)
	dt = math.clamp(dt, 0, 1 / 15)
	local attack = 1 - math.exp(-dt / FLASH_ATTACK_TAU)
	local decay = 1 - math.exp(-dt / FLASH_DECAY_TAU)
	flashLevel += (flashPending - flashLevel) * attack
	blurLevel += (blurPending - blurLevel) * attack
	flashPending -= flashPending * decay
	blurPending -= blurPending * decay

	local c, b = effects()
	if flashLevel < 1e-3 and flashPending < 1e-3 and blurLevel < 1e-3 and blurPending < 1e-3 then
		flashLevel, flashPending, blurLevel, blurPending = 0, 0, 0, 0
		c.Enabled = false
		b.Enabled = false
		if pulseConn then
			pulseConn:Disconnect()
			pulseConn = nil
		end
		return
	end

	c.Enabled = true
	c.TintColor = Color3.new(1, 1, 1):Lerp(flashColor, flashLevel * FLASH_TINT_MIX)
	c.Brightness = flashLevel * FLASH_BRIGHTNESS
	c.Contrast = flashLevel * FLASH_CONTRAST
	c.Saturation = flashLevel * FLASH_SATURATION
	b.Enabled = blurLevel > 0.05
	b.Size = blurLevel
end

local function pulse(strength: number, blurSize: number, tint: Color3)
	if strength <= 0 and blurSize <= 0 then return end
	-- Strongest live pulse wins rather than accumulating: a scrap in a pack shouldn't white out.
	if strength > flashPending then
		flashPending = math.min(strength, 1)
		flashColor = tint
	end
	blurPending = math.max(blurPending, blurSize)
	if not pulseConn then
		pulseConn = RunService.RenderStepped:Connect(stepPulse)
	end
end

local function apply(recipe: Recipe, dose: number, tint: Color3, dir: Vector3?)
	if dose <= 0 then return end
	CameraShake.impulse(recipe.shake * dose, dir)
	if recipe.fov then CameraPunch.fov(recipe.fov * dose) end
	if recipe.dolly then CameraPunch.dolly(recipe.dolly * dose) end
	pulse((recipe.flash or 0) * dose, (recipe.blur or 0) * dose, tint)
end

-- ownerId cast abilityId from kart (may be nil if it hasn't replicated); tint is the ability's
-- colour, victimId whoever it was aimed at, if anyone.
-- `victimId` is still taken so callers need not change, and is deliberately unused: see the note in
-- the body about why being AIMED AT is not the same as being hit.
function AbilityCameraFX.play(ownerId: number, abilityId: string, kart: Model?, tint: Color3, _victimId: number?)
	local recipe = RECIPES[abilityId] or DEFAULT

	-- The casting kart lurches for everyone watching, reduced-motion included: it's the kart's own
	-- animation, not a camera effect, and it's what makes a cast look like it cost something.
	if recipe.recoil and kart and kart.Parent then
		-- Visual forward is local -X (the Body convention), so the pivot's -RightVector is the nose.
		local nose = -kart:GetPivot().RightVector
		ChassisTilt.jolt(kart, -nose, recipe.recoil)
	end

	if reducedMotion() or not player then return end

	if ownerId == player.UserId then
		apply(recipe, 1, tint)
		return
	end
	-- NO VICTIM BRANCH HERE ANY MORE. Being named as the target of a CAST is not the same as having
	-- been hit: this broadcast reaches every client the moment the ability goes off, so a thrown slime
	-- washed the victim's screen while the ball was still in the air, and any cast that later missed
	-- or was blocked washed it for nothing. The victim reaction now rides HitVignette.onHit, which
	-- fires when a hostile effect window actually OPENS on your own kart — server-stamped, so it can
	-- neither be early nor land on the wrong person. See the subscription at the foot of this file.

	local world = recipe.world or 0
	if world <= 0 or not kart or not kart.Parent then return end
	local cam = Workspace.CurrentCamera
	if not cam then return end
	local from = kart:GetPivot().Position
	local to = cam.CFrame.Position
	local d = (to - from).Magnitude
	local fade = 1 - math.clamp((d - NEAR) / (FAR - NEAR), 0, 1)
	if fade <= 0 then return end
	-- Squared, so a blast across the track is a tremor rather than a scaled-down copy of standing in it.
	apply(recipe, world * fade * fade, tint, if d > 1e-3 then (to - from).Unit else nil)
end

-- THE VICTIM REACTION, driven by what actually landed on you rather than by what someone cast at you.
-- Weight rides through as the dose, so a stun hits the lens harder than a slow — the vignette already
-- scales its own tint the same way, and the two now agree because they read one signal.
HitVignette.onHit(function(_color: Color3, weight: number)
	if reducedMotion() or not player then
		return
	end
	apply(VICTIM, math.clamp(weight, 0.35, 1), VICTIM_TINT)
end)

return AbilityCameraFX
