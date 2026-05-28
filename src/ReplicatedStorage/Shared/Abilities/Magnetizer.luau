--!strict
local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Targeting = require(script.Parent.Util:WaitForChild("Targeting"))

-- Tag every welded prop part so other karts' wall-sweeps treat them as
-- part of the kart, not a wall. Same convention as the Body itself.
local KART_PROBE_TAG = "KartProbe"
local function tagAsProbe(inst: Instance)
	if inst:IsA("BasePart") then
		CollectionService:AddTag(inst, KART_PROBE_TAG)
	end
	for _, d in inst:GetDescendants() do
		if d:IsA("BasePart") then
			CollectionService:AddTag(d, KART_PROBE_TAG)
		end
	end
end

local CONFIG = {
	-- Targeting range
	PullMinStuds = 5,
	PullMaxStuds = 50,
	-- LoS per relationship. Allies skip the wall check by default —
	-- helping a teammate is forgiving and avoids the false-rejection
	-- where the LoS raycast grazes the track on banked turns. Enemies
	-- still require a clear shot so you can't reach through walls to
	-- slow someone you can't actually see.
	RequireLineOfSightAlly = false,
	RequireLineOfSightEnemy = true,

	-- Ally branch: mutual top-speed buff (drafting). +AllyBoostMag to
	-- the cap on both karts for AllyDurSec so they naturally stay close.
	AllyDurSec = 15,
	AllyBoostMag = 35,

	-- Enemy branch: slowdown to EnemySlowFactor of normal top speed.
	EnemyDurSec = 8,
	EnemySlowFactor = 0.5,

	-- Magnet prop placement. Per-kart mount attachment (Karts.getMount)
	-- wins; these are FALLBACK studs for karts without a mount.
	MagnetForwardStuds = 4.0,
	MagnetHeightStuds = 1.5,
	MagnetSideStuds = 0,

	-- Applied on TOP of the mount's orientation; one global knob to
	-- correct an asset authored in the wrong orientation.
	MagnetPitchRadians = math.rad(90),
	MagnetYawRadians = 0,
	MagnetRollRadians = 0,

	-- Translational offset along the FrontMount attachment's local axes
	-- (artist controls "forward" by rotating the attachment in Studio).
	MountOffsetForwardStuds = 2.0,
	MountOffsetUpStuds = 0,
	MountOffsetRightStuds = 0,

	MagnetColor = Color3.fromRGB(255, 70, 70),
	ArcColorAlly = Color3.fromRGB(120, 240, 140),
	ArcColorEnemy = Color3.fromRGB(140, 230, 255),

	Cooldown = 22.0,
}

-- World CFrame at which the magnet should weld onto the activator's
-- kart. Per-kart FrontMount attachment wins; body-local offset is the
-- legacy fallback. Mount axes: forward = +X, up = +Y, right = +Z.
local function magnetMountCFrame(kart: Model, body: BasePart): CFrame
	local rot = CFrame.Angles(CONFIG.MagnetPitchRadians, CONFIG.MagnetYawRadians, CONFIG.MagnetRollRadians)
	local mount = Karts.getMount(kart, "Magnetizer")
	local baseCF, fwd, up, right
	if mount then
		local mcf = mount.WorldCFrame
		baseCF = mcf * rot
		fwd, up, right = mcf.RightVector, mcf.UpVector, mcf.ZVector
	else
		baseCF = body.CFrame
			* CFrame.new(CONFIG.MagnetSideStuds, CONFIG.MagnetHeightStuds, -CONFIG.MagnetForwardStuds)
			* rot
		fwd, up, right = -body.CFrame.RightVector, body.CFrame.UpVector, body.CFrame.LookVector
	end
	return baseCF
		+ fwd * CONFIG.MountOffsetForwardStuds
		+ up * CONFIG.MountOffsetUpStuds
		+ right * CONFIG.MountOffsetRightStuds
end

return {
	Id = "Magnetizer",
	Name = "Magnetizer",
	Icon = "🧲",
	Description = "Magnet locks the closest kart in front. Ally → mutual top-speed boost. Enemy → slowdown.",
	Cooldown = CONFIG.Cooldown,
	Config = CONFIG,

	CanActivate = function(ownerId: number): (boolean, string?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return false, "no-kart" end

		-- Targeting policy:
		--   * Ally  → any direction (drafting works no matter where they
		--             are relative to me)
		--   * Enemy → front/left/right only (a magnet can't "reach back"
		--             to slow someone you've already passed)
		-- Closest qualifying kart wins; ally beats enemy on ties.
		local function search(allyFilter, directions, los): Targeting.Target?
			return Targeting.find(activator, {
				abilityId = "Magnetizer",
				minStuds = CONFIG.PullMinStuds,
				maxStuds = CONFIG.PullMaxStuds,
				requireLineOfSight = los,
				allyFilter = allyFilter,
				directions = directions,
			})
		end
		local ally = search("ally", nil, CONFIG.RequireLineOfSightAlly)
		local enemy = search("enemy", { "front", "left", "right" }, CONFIG.RequireLineOfSightEnemy)

		local target: Targeting.Target?
		if ally and enemy then
			target = if ally.classification.distance <= enemy.classification.distance then ally else enemy
		else
			target = ally or enemy
		end

		if not target then return false, "no-target" end
		Targeting.stampLockedTarget(activator, "Magnetizer", target.kart)
		return true
	end,

	OnServerActivated = function(ownerId: number)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local target = Targeting.getLockedTarget(activator, "Magnetizer")
		if not target then return end

		-- Re-classify against the current world (CanActivate's pick may
		-- have lagged behind by a few frames).
		local cls = Targeting.classify(activator, target, "Magnetizer")
		if not cls then return end

		if cls.ally then
			-- Mutual draft: both karts get a top-speed boost for the
			-- window. They naturally stay close by matching speeds.
			-- NoCollide so an accidental overlap drives through cleanly.
			Effects.boost(activator, CONFIG.AllyBoostMag, CONFIG.AllyDurSec)
			Effects.boost(target, CONFIG.AllyBoostMag, CONFIG.AllyDurSec)
			Effects.noCollide(activator, CONFIG.AllyDurSec)
			Effects.noCollide(target, CONFIG.AllyDurSec)
		else
			-- Enemy front/left/right (CanActivate filtered out behind).
			Effects.slow(target, CONFIG.EnemySlowFactor, CONFIG.EnemyDurSec)
			Effects.noCollide(activator, CONFIG.EnemyDurSec)
			Effects.noCollide(target, CONFIG.EnemyDurSec)
		end
		-- Don't clear the lock here — OnActivated runs on each client in
		-- parallel and reads the stamp to build VFX. The next CanActivate
		-- cycle overwrites it cleanly.
	end,

	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local body = Karts.getBody(activator)
		if not body then return end

		local scope = Scope.new()

		-- Read the server-stamped target BEFORE the lock is cleared.
		local target = Targeting.getLockedTarget(activator, "Magnetizer")
		if not target then
			scope:Clean()
			return
		end
		local lockedBody = Karts.getBody(target)
		if not lockedBody then
			scope:Clean()
			return
		end
		local lockedAlly = Karts.areAllies(activator, target)
		local duration = if lockedAlly then CONFIG.AllyDurSec else CONFIG.EnemyDurSec
		local arcColor = if lockedAlly then CONFIG.ArcColorAlly else CONFIG.ArcColorEnemy

		-- Magnet attachment sitting on top of the kart body. Asset model
		-- if authored, else a glowing horseshoe-style procedural prop:
		-- two red prongs joined by a dark crossbar.
		local magnetHolder: Instance? = nil
		local magnetAttach: Attachment? = nil  -- arc endpoint

		local function nonCollidable(p: BasePart)
			p.Anchored = false
			p.CanCollide = false
			p.CanQuery = false
			p.CanTouch = false
			p.Massless = true
		end

		local function weldTo(parent: BasePart, child: BasePart)
			local w = Instance.new("WeldConstraint")
			w.Part0 = parent
			w.Part1 = child
			w.Parent = child
		end

		local assetMagnet = Assets.get("Magnetizer", "Models/Magnet")
		if assetMagnet then
			if assetMagnet:IsA("BasePart") then
				nonCollidable(assetMagnet)
				assetMagnet.CFrame = magnetMountCFrame(activator, body)
				weldTo(body, assetMagnet)
				assetMagnet.Parent = activator
				tagAsProbe(assetMagnet)
				scope:Add(assetMagnet)
				magnetHolder = assetMagnet
				magnetAttach = Instance.new("Attachment")
				magnetAttach.Parent = assetMagnet
			elseif assetMagnet:IsA("Model") then
				-- Auto-resolve PrimaryPart if the artist didn't set one.
				local prim = assetMagnet.PrimaryPart
				if not prim then
					prim = assetMagnet:FindFirstChildWhichIsA("BasePart", true)
					if prim then assetMagnet.PrimaryPart = prim end
				end
				if prim then
					assetMagnet:PivotTo(magnetMountCFrame(activator, body))
					for _, d in assetMagnet:GetDescendants() do
						if d:IsA("BasePart") then
							nonCollidable(d)
							if d ~= prim then weldTo(prim, d) end
						end
					end
					weldTo(body, prim)
					magnetAttach = Instance.new("Attachment")
					magnetAttach.Parent = prim
				end
				assetMagnet.Parent = activator
				tagAsProbe(assetMagnet)
				scope:Add(assetMagnet)
				magnetHolder = assetMagnet
			elseif assetMagnet:IsA("Attachment") then
				assetMagnet.Parent = body
				scope:Add(assetMagnet)
				magnetAttach = assetMagnet
			end
		end

		if not magnetAttach then
			-- Procedural fallback: a red glowing crossbar with two prongs
			-- and a tip attachment for the arc endpoint.
			local magnet = Instance.new("Part")
			magnet.Name = "MagnetProp"
			magnet.Size = Vector3.new(1.6, 1.4, 0.8)
			magnet.Material = Enum.Material.Neon
			magnet.Color = CONFIG.MagnetColor
			nonCollidable(magnet)
			magnet.CFrame = magnetMountCFrame(activator, body)
			weldTo(body, magnet)
			magnet.Parent = activator
			tagAsProbe(magnet)
			scope:Add(magnet)
			magnetHolder = magnet

			for _, dx in { -0.6, 0.6 } do
				local prong = Instance.new("Part")
				prong.Size = Vector3.new(0.4, 1.2, 0.8)
				prong.Material = Enum.Material.Neon
				prong.Color = CONFIG.MagnetColor
				nonCollidable(prong)
				prong.CFrame = magnet.CFrame * CFrame.new(dx, 1.0, 0)
				weldTo(magnet, prong)
				prong.Parent = activator
				tagAsProbe(prong)
				scope:Add(prong)
			end

			local light = Instance.new("PointLight")
			light.Color = CONFIG.MagnetColor
			light.Range = 12
			light.Brightness = 2
			light.Parent = magnet

			local att = Instance.new("Attachment")
			att.Name = "MagnetTip"
			att.Position = Vector3.new(0, 1.8, 0)
			att.Parent = magnet
			magnetAttach = att
		end

		-- Activation chime if the artist authored Sounds/Chime under
		-- AbilityAssets/Magnetizer.
		if magnetHolder and magnetHolder:IsA("BasePart") then
			Assets.playSound("Magnetizer", "Chime", magnetHolder, 0.8)
		end

		-- Single arc to the locked target. Built once, jittered each
		-- frame, destroyed on scope end.
		local endAtt = Instance.new("Attachment")
		endAtt.Name = "MagnetArcEnd"
		endAtt.Parent = lockedBody
		scope:Add(endAtt)
		local beam = Instance.new("Beam")
		beam.Attachment0 = magnetAttach
		beam.Attachment1 = endAtt
		beam.FaceCamera = true
		beam.LightEmission = 1
		beam.LightInfluence = 0
		beam.Width0 = 0.6
		beam.Width1 = 0.2
		beam.Color = ColorSequence.new(arcColor)
		beam.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.1),
			NumberSequenceKeypoint.new(0.5, 0.4),
			NumberSequenceKeypoint.new(1, 0.1),
		})
		beam.Texture = "rbxasset://textures/particles/sparkles_main.dds"
		beam.TextureLength = 4
		beam.TextureSpeed = 6
		beam.Segments = 8
		beam.Parent = magnetAttach
		scope:Add(beam)

		scope:Connect(RunService.Heartbeat, function()
			-- Activator OR target can disappear mid-effect — abort visuals.
			if not body.Parent or not magnetAttach or not magnetAttach.Parent then
				scope:Clean()
				return
			end
			if not lockedBody.Parent then
				scope:Clean()
				return
			end

			-- Per-frame curve jitter so the arc squirms like a live wire.
			beam.CurveSize0 = (math.random() - 0.5) * 4
			beam.CurveSize1 = (math.random() - 0.5) * 4

			-- Crackle spark on the target body.
			local spark = Instance.new("Part")
			spark.Shape = Enum.PartType.Ball
			spark.Material = Enum.Material.Neon
			spark.Color = arcColor
			spark.Size = Vector3.new(0.6, 0.6, 0.6)
			spark.Anchored = true
			spark.CanCollide = false
			spark.CanQuery = false
			spark.CanTouch = false
			spark.Massless = true
			spark.CFrame = lockedBody.CFrame * CFrame.new(
				math.random(-15, 15) / 10,
				math.random(-5, 15) / 10,
				math.random(-15, 15) / 10
			)
			spark.Parent = workspace
			Debris:AddItem(spark, 0.1)
		end)

		task.delay(duration, function() scope:Clean() end)
	end,
}
