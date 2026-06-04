--!strict
--@title: Abilities.Util.Mockups
--[[
	Reusable PROCEDURAL placeholder art ("mockups") shared across abilities. Each
	builder returns code-built stand-in geometry used as the FALLBACK when an
	authored AbilityAssets/* model is not present yet. Centralised so the throwaway
	art lives in ONE place (delete a builder here when the real asset ships) and so
	rigs like the R6 gunner can be reused by any ability. Pure art only: no
	gameplay, no Effects/Targeting. Builders return UNPARENTED instances; the caller
	positions/welds/parents them (identical contract to the old inline builders).
]]

local Mockups = {}

export type MissileOpts = { scale: number?, color: Color3?, tipColor: Color3?, exhaustColor: Color3? }

-- ───────────────────────── R6 gunner rig (reusable) ─────────────────────────
-- Build one blocky body part in the rig's LOCAL space (placeCFrame is the
-- seat; localCF is relative to it). Non-colliding cosmetic part.
local function rigPart(container: Model, placeCFrame: CFrame, name: string, size: Vector3, color: Color3, localCF: CFrame): BasePart
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.Color = color
	p.Material = Enum.Material.SmoothPlastic
	p.Anchored = false
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.CFrame = placeCFrame * localCF
	p.Parent = container
	return p
end

-- Stand-in gunner: a classic-noob R6 blocky figure shouldering an RPG, used
-- until the authored Shared/Rigs/RocketRig is added. Parts are UNanchored;
-- mountRig welds them to the kart Body (no joints → it welds every part). The
-- figure faces the seat's forward (-Z), so orient NpcMountSit rearward and the
-- RPG points behind the kart. PrimaryPart is a transparent HumanoidRootPart
-- anchor; a "Muzzle" attachment marks the barrel tip (the real rig uses
-- RocketAmmoSpawn instead). No Humanoid — purely cosmetic.
function Mockups.r6Gunner(placeCFrame: CFrame): (Model, BasePart)
	local container = Instance.new("Model")
	container.Name = "RocketGunner"

	-- Classic noob palette.
	local YELLOW = Color3.fromRGB(245, 205, 48)
	local BLUE = Color3.fromRGB(13, 105, 172)
	local GREEN = Color3.fromRGB(75, 151, 75)
	local GUNMETAL = Color3.fromRGB(55, 60, 65)

	-- Invisible anchor at torso height; everything welds back to the Body
	-- anyway, this is just the PrimaryPart for pivoting.
	local hrp = rigPart(container, placeCFrame, "HumanoidRootPart", Vector3.new(2, 2, 1), BLUE, CFrame.new(0, 3, 0))
	hrp.Transparency = 1
	container.PrimaryPart = hrp

	rigPart(container, placeCFrame, "Torso", Vector3.new(2, 2, 1), BLUE, CFrame.new(0, 3, 0))
	rigPart(container, placeCFrame, "Head", Vector3.new(1.3, 1.3, 1.3), YELLOW, CFrame.new(0, 4.5, 0))
	rigPart(container, placeCFrame, "LeftLeg", Vector3.new(1, 2, 1), GREEN, CFrame.new(-0.5, 1, 0))
	rigPart(container, placeCFrame, "RightLeg", Vector3.new(1, 2, 1), GREEN, CFrame.new(0.5, 1, 0))
	-- Arms raised forward to hold the RPG across the chest.
	rigPart(container, placeCFrame, "RightArm", Vector3.new(1, 2, 1), YELLOW, CFrame.new(1.3, 3.1, -0.6) * CFrame.Angles(math.rad(-75), 0, 0))
	rigPart(container, placeCFrame, "LeftArm", Vector3.new(1, 2, 1), YELLOW, CFrame.new(-1.0, 3.1, -1.2) * CFrame.Angles(math.rad(-80), 0, 0))

	-- RPG: a tube + flared muzzle + rear grip, pointing forward (-Z).
	local tube = rigPart(container, placeCFrame, "RPGTube", Vector3.new(0.7, 0.7, 3.6), GUNMETAL, CFrame.new(0.3, 3.4, -1.4))
	tube.Material = Enum.Material.Metal
	local flare = rigPart(container, placeCFrame, "RPGMuzzle", Vector3.new(1.1, 1.1, 0.6), Color3.fromRGB(35, 38, 42), CFrame.new(0.3, 3.4, -3.2))
	flare.Material = Enum.Material.Metal
	local warhead = rigPart(container, placeCFrame, "RPGWarhead", Vector3.new(0.95, 0.95, 1), Color3.fromRGB(180, 60, 50), CFrame.new(0.3, 3.4, -3.7))
	warhead.Material = Enum.Material.Metal
	warhead.Shape = Enum.PartType.Ball

	-- Muzzle attachment at the barrel tip (front of the warhead, -Z). Tube is
	-- axis-aligned to placeCFrame, so a local -Z offset points out the barrel.
	local muzzle = Instance.new("Attachment")
	muzzle.Name = "Muzzle"
	muzzle.Position = Vector3.new(0, 0, -2.8)
	muzzle.Parent = tube

	return container, hrp
end

-- ───────────────────────── dart missile / exhaust (reusable) ─────────────────────────
-- Single part so it follows the anchored CFrame-driven flight cleanly (child
-- Parts wouldn't track; Attachments do). Oriented along -Z to match
-- CFrame.lookAt's forward axis: nose at -Z, exhaust at +Z.
function Mockups.dartMissile(opts: MissileOpts): BasePart
	local s = opts.scale or 1
	local proj = Instance.new("Part")
	proj.Name = "Missile"
	proj.Size = Vector3.new(0.45, 0.45, 1.6) * s -- scaled darty rocket
	proj.Anchored = true
	proj.CanCollide = false
	proj.CanQuery = false
	proj.CanTouch = false
	proj.Material = Enum.Material.Metal
	proj.Color = opts.color

	-- Glowing nose at the front (-Z).
	local nose = Instance.new("Attachment")
	nose.Position = Vector3.new(0, 0, -0.8 * s)
	nose.Parent = proj
	local glow = Instance.new("PointLight")
	glow.Color = opts.tipColor
	glow.Range = 6
	glow.Brightness = 2
	glow.Parent = nose

	-- Exhaust trail off the back (+Z).
	local att = Instance.new("Attachment")
	att.Name = "Exhaust"
	att.Position = Vector3.new(0, 0, 0.8 * s)
	att.Parent = proj

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/fire_main.dds"
	pe.Color = ColorSequence.new(opts.exhaustColor)
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.2, 0.4)
	pe.Rate = 120
	pe.Size = NumberSequence.new(1.2, 0.1)
	pe.Speed = NumberRange.new(2, 6)
	pe.SpreadAngle = Vector2.new(12, 12)
	pe.LightEmission = 1
	pe.Acceleration = Vector3.new(0, 0, 0)
	pe.Parent = att

	local light = Instance.new("PointLight")
	light.Color = opts.exhaustColor
	light.Range = 10
	light.Brightness = 2
	light.Parent = proj

	return proj
end

-- Spawn the code's procedural exhaust (fire emitter + glow) on `host`. Used as
-- the fallback when the authored Ammo has no launch VFX of its own. Parents to
-- `host` if it's an Attachment, else makes one on the part.
function Mockups.exhaustVfx(host: Instance, color: Color3)
	local att: Attachment
	if host:IsA("Attachment") then
		att = host
	elseif host:IsA("BasePart") then
		att = Instance.new("Attachment")
		att.Parent = host
	else
		return
	end

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/fire_main.dds"
	pe.Color = ColorSequence.new(color)
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.2, 0.4)
	pe.Rate = 120
	pe.Size = NumberSequence.new(1.0, 0.1)
	pe.Speed = NumberRange.new(2, 6)
	pe.SpreadAngle = Vector2.new(12, 12)
	pe.LightEmission = 1
	pe.Parent = att

	local light = Instance.new("PointLight")
	light.Color = color
	light.Range = 8
	light.Brightness = 2
	light.Parent = att
end

-- ───────────────────────── ghost-echo trail (reusable) ─────────────────────────
-- Build a procedural "echo" attachment that rides the clone body so it
-- visibly leaves a trail of warm sparks. Returned so the despawn pass
-- can disable + clean it.
function Mockups.cloneEcho(cloneBody: BasePart, color: Color3): Instance
	local att = Instance.new("Attachment")
	att.Name = "CloneCar_Echo"
	att.Parent = cloneBody

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
	pe.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, color),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(120, 60, 20)),
	})
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.45),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.5, 1.0)
	pe.Rate = 18
	pe.Size = NumberSequence.new(0.6, 2.4)
	pe.Speed = NumberRange.new(0.5, 2)
	pe.SpreadAngle = Vector2.new(90, 90)
	pe.LightEmission = 0.35
	pe.Parent = att

	local spark = Instance.new("ParticleEmitter")
	spark.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	spark.Color = ColorSequence.new(color)
	spark.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.3),
		NumberSequenceKeypoint.new(1, 1),
	})
	spark.Lifetime = NumberRange.new(0.3, 0.6)
	spark.Rate = 12
	spark.Size = NumberSequence.new(0.25, 0.05)
	spark.Speed = NumberRange.new(0.2, 1.0)
	spark.SpreadAngle = Vector2.new(160, 160)
	spark.LightEmission = 0.7
	spark.Parent = att

	return att
end

-- ───────────────────────── balloon bunch (reusable) ─────────────────────────
-- Procedural fallback bunch when no authored Balloon asset exists. Built
-- AROUND the tie point `tieCF` (balloons clustered above it, a string
-- from the tie up to each), returned UNWELDED as (parts, root). The
-- caller welds them into a rigid assembly and joints that to the body so
-- the bunch sways with the same animator as the asset path. Offsets are
-- in tie-local space: X=right, Y=up the rope, Z=depth.
function Mockups.balloonBunch(tieCF: CFrame): ({ BasePart }, BasePart)
	local parts: { BasePart } = {}
	-- A fuller bunch so the balloons can pop one at a time, more often, instead
	-- of a few chunky pops. Clustered above the tie point with varied colors.
	local layout = {
		{ color = Color3.fromRGB(220, 60, 60),  offset = Vector3.new(-1.5, 4.2, 0.5) },
		{ color = Color3.fromRGB(240, 215, 70), offset = Vector3.new(-0.6, 5.0, -0.5) },
		{ color = Color3.fromRGB(70, 130, 230), offset = Vector3.new( 0.6, 5.0, 0.6) },
		{ color = Color3.fromRGB(90, 200, 110), offset = Vector3.new( 1.5, 4.2, -0.3) },
		{ color = Color3.fromRGB(235, 120, 220), offset = Vector3.new( 0.0, 5.7, 0.1) },
		{ color = Color3.fromRGB(255, 150, 70),  offset = Vector3.new(-0.2, 3.9, -0.6) },
	}
	-- Root = the top-center balloon (a stable, central pivot for the Motor6D).
	local ROOT_INDEX = 5
	local root: BasePart? = nil

	for i, info in layout do
		local balloon = Instance.new("Part")
		balloon.Name = "BalloonBoostVisual"
		balloon.Shape = Enum.PartType.Ball
		balloon.Size = Vector3.new(2.0, 2.4, 2.0)
		balloon.Material = Enum.Material.SmoothPlastic
		balloon.Color = info.color
		balloon.CanCollide = false
		balloon.CanQuery = false
		balloon.CanTouch = false
		balloon.Massless = true
		balloon.Anchored = false
		balloon.CFrame = tieCF * CFrame.new(info.offset)
		table.insert(parts, balloon)
		if i == ROOT_INDEX then root = balloon end

		-- String from the tie origin up to this balloon.
		local stringLen = math.max(info.offset.Magnitude - 0.2, 0.5)
		local str = Instance.new("Part")
		str.Name = "BalloonBoostString"
		str.Shape = Enum.PartType.Cylinder
		str.Size = Vector3.new(stringLen, 0.08, 0.08)
		str.Material = Enum.Material.SmoothPlastic
		str.Color = Color3.fromRGB(30, 30, 30)
		str.CanCollide = false
		str.CanQuery = false
		str.CanTouch = false
		str.Massless = true
		str.Anchored = false
		local midLocal = info.offset * 0.5
		local dir = info.offset.Unit
		local up = math.abs(dir.Y) < 0.99 and Vector3.yAxis or Vector3.xAxis
		local right = dir
		local fwdAxis = right:Cross(up).Unit
		local upAxis = fwdAxis:Cross(right).Unit
		str.CFrame = tieCF * CFrame.fromMatrix(midLocal, right, upAxis, fwdAxis)
		table.insert(parts, str)
	end

	return parts, (root or parts[1])
end

return Mockups
