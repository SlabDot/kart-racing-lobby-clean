--!strict
local RunService = game:GetService("RunService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Targeting = require(script.Parent.Util:WaitForChild("Targeting"))
local Traps = require(script.Parent.Util:WaitForChild("Traps"))

-- Tag every welded prop part so other karts' wall-sweeps treat them as
-- part of the kart, not a wall. Same convention as the Body itself.
-- Reuses the shared probe-tagger (was a byte-identical local copy).
local tagAsProbe = Traps.tagAsKartProbe

-- Collect every emitter/beam/trail under `root` (and root itself) that is
-- currently ENABLED, into `into`. We only ever toggle these, so effects the
-- artist authored OFF stay off -- the engage/disengage just flips the ones
-- that were "on".
local TOGGLE_CLASSES = { ParticleEmitter = true, Beam = true, Trail = true }
local function collectEnabled(root: Instance?, into: { Instance })
	if not root then return end
	local function consider(x: Instance)
		if TOGGLE_CLASSES[x.ClassName] and (x :: any).Enabled then
			table.insert(into, x)
		end
	end
	consider(root)
	for _, d in root:GetDescendants() do
		consider(d)
	end
end

-- Like collectEnabled but grabs EVERY toggle-class emitter regardless of
-- its authored Enabled state. Used for VFX authored OFF that the code is
-- meant to switch on (the body-mounted Magnetic Ray / Sparkle rigs).
local function collectAll(root: Instance?, into: { Instance })
	if not root then return end
	local function consider(x: Instance)
		if TOGGLE_CLASSES[x.ClassName] then
			table.insert(into, x)
		end
	end
	consider(root)
	for _, d in root:GetDescendants() do
		consider(d)
	end
end

local CONFIG = {
	-- Targeting range
	PullMinStuds = 5,
	PullMaxStuds = 50,
	-- Proximity at which the welded magnet VFX ENGAGES. While a target is
	-- within this many studs the rig (OnEffects emitters + Beam1/Beam2 +
	-- EndBeam) switches on and the beam tracks them; beyond it the whole rig
	-- switches off so the magnet only "fires" when something's actually near.
	EngageRange = 50,
	-- LoS per relationship. Allies skip the wall check by default —
	-- helping a teammate is forgiving and avoids the false-rejection
	-- where the LoS raycast grazes the track on banked turns. Enemies
	-- still require a clear shot so you can't reach through walls to
	-- slow someone you can't actually see.
	RequireLineOfSightAlly = false,
	RequireLineOfSightEnemy = true,

	-- How long the magnet DEVICE stays equipped + scanning (the prop, the
	-- proximity engage/disengage, the VFX rig). This is the "magnet time".
	-- Keep it <= Cooldown so two casts can't overlap into duplicate props.
	MagnetDuration = 20,

	-- Ally branch: mutual top-speed buff (drafting). +AllyBoostMag to
	-- the cap on both karts for AllyDurSec so they naturally stay close.
	AllyDurSec = 18,
	AllyBoostMag = 35,

	-- Enemy branch: slowdown to EnemySlowFactor of normal top speed.
	EnemyDurSec = 12,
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

	-- EndBeam endpoint placement on the TARGET, in the target's LOCAL frame so
	-- it stays parallel to them as they turn (offset rides + rotates with the
	-- kart). The kart's visual FRONT is local -X and up is +Y, so these knobs
	-- read naturally: + Ahead = toward the target's nose, + Down = lower,
	-- + Side = toward the target's left/right. Sitting it on the bare pivot
	-- looked wrong, so nudge it ahead/down to taste.
	EndBeamAheadStuds = 3.0,
	EndBeamDownStuds = 1.5,
	EndBeamSideStuds = 0,

	-- Cooldown (the "delay" before you can re-equip the magnet). Kept >=
	-- MagnetDuration (20) so a recast can't overlap into duplicate props.
	Cooldown = 35.0,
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
	Description = "Equip the magnet: it pulses on whenever a kart comes near. Ally → mutual top-speed boost. Enemy → slowdown.",
	Cooldown = CONFIG.Cooldown,
	Config = CONFIG,

	-- ALWAYS activatable: the magnet is a device you switch on, not a shot
	-- that needs a lock. We still look for a kart in range to drive the
	-- one-time ally-boost / enemy-slow, and stamp it for the server; if
	-- there's nobody, we clear any stale lock and activate anyway (the
	-- proximity rig in OnActivated engages whoever shows up).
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

		if target then
			Targeting.stampLockedTarget(activator, "Magnetizer", target.kart)
		else
			-- No one in range: drop any stale lock so OnServerActivated
			-- doesn't re-apply an effect to a kart from a previous cast.
			Targeting.clearLockedTarget(activator, "Magnetizer")
		end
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

		-- Skin overlay slot: authored Skins/<skinId>/Models/Magnet,
		-- VFX/*, Sounds/Chime win over the default rig (procedural fallback
		-- if neither). Spawn stamps Skin_Magnetizer from the profile.
		local skin = Karts.getSkin(activator, "Magnetizer")

		local scope = Scope.new()

		-- The magnet always equips for MagnetDuration -- no locked target
		-- required. The one-time ally-boost / enemy-slow (if anyone was in
		-- range at cast) is handled server-side; here the device just spawns
		-- and the proximity loop engages whoever comes near.
		local duration = CONFIG.MagnetDuration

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

		-- Magnet prop welded onto the activator. Asset model if authored
		-- (carries Beam1/Beam2 anchors + EndBeam + any authored Beams/VFX);
		-- else a simple procedural crossbar prop. No laser is drawn in code
		-- anymore -- the beam look lives entirely in the authored model.
		local magnetHolder: Instance? = nil
		local magnetPrim: BasePart? = nil
		-- EndBeam must NOT weld to the activator -- it rides the target. We
		-- find it before welding so we can skip it (and its descendants).
		local endBeamInst: Instance? = nil

		local assetMagnet = Assets.get("Magnetizer", "Models/Magnet", skin)
		if assetMagnet then
			endBeamInst = assetMagnet:FindFirstChild("EndBeam", true)
			if assetMagnet:IsA("BasePart") then
				nonCollidable(assetMagnet)
				assetMagnet.CFrame = magnetMountCFrame(activator, body)
				weldTo(body, assetMagnet)
				assetMagnet.Parent = activator
				tagAsProbe(assetMagnet)
				scope:Add(assetMagnet)
				magnetHolder = assetMagnet
				magnetPrim = assetMagnet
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
							-- Skip welding the EndBeam (and anything under it):
							-- it gets detached below to follow the target.
							local isEndBeam = endBeamInst ~= nil
								and (d == endBeamInst or d:IsDescendantOf(endBeamInst :: Instance))
							if d ~= prim and not isEndBeam then weldTo(prim, d) end
						end
					end
					weldTo(body, prim)
					magnetPrim = prim
				end
				assetMagnet.Parent = activator
				tagAsProbe(assetMagnet)
				scope:Add(assetMagnet)
				magnetHolder = assetMagnet
			else
				assetMagnet.Parent = activator
				scope:Add(assetMagnet)
				magnetHolder = assetMagnet
			end
		end

		if not magnetHolder then
			-- Procedural fallback prop (no authored beams): a red glowing
			-- crossbar with two prongs. Targets still get the particles below.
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
			magnetPrim = magnet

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
		end

		-- Activation chime if the artist authored Sounds/Chime.
		if magnetPrim then
			Assets.playSound("Magnetizer", "Chime", magnetPrim, 0.8, skin)
		end

		-- EndBeam drives the far end of whatever beam/VFX the model authors.
		-- Detach it from the welded magnet so it can follow the TARGET (your
		-- authored Beams reference its attachment by instance, so they stretch
		-- to wherever it goes). Part -> anchored + driven by CFrame each frame
		-- (with fallbacks). Attachment -> reparented onto the target body so
		-- it simply rides along.
		-- Offset in the target's LOCAL frame (front = -X, down = -Y, side = +Z),
		-- so the endpoint rides + rotates with the target and stays parallel.
		local endBeamOffset = CFrame.new(
			-CONFIG.EndBeamAheadStuds,
			-CONFIG.EndBeamDownStuds,
			CONFIG.EndBeamSideStuds
		)
		local endBeamPart: BasePart? = nil
		local endBeamAtt: Attachment? = nil
		local savedEndCF: CFrame? = nil
		if endBeamInst and endBeamInst:IsA("BasePart") then
			for _, w in endBeamInst:GetChildren() do
				if w:IsA("WeldConstraint") or w:IsA("Weld") then w:Destroy() end
			end
			local p = endBeamInst :: BasePart
			p.Anchored = true
			p.CanCollide = false
			p.CanQuery = false
			p.CanTouch = false
			savedEndCF = p.CFrame
			p.Parent = workspace
			scope:Add(p)
			endBeamPart = p
		elseif endBeamInst and endBeamInst:IsA("Attachment") then
			local a = endBeamInst :: Attachment
			savedEndCF = a.WorldCFrame
			scope:Add(a)
			endBeamAtt = a -- (re)parented onto the engaged kart in the loop
		end

		-- Effect attachments authored UNDER the EndBeam (a "main" rig etc.)
		-- that should ride the ENGAGED ENEMY's body directly -- the
		-- enemy-side counterpart to the player's Magnetic Ray / Sparkle.
		-- Reparented onto the target in bindToTarget; their emitters are
		-- folded into engagedFx (via collectAll above) so they light up
		-- while the magnet is on the enemy. Scope-tracked so they don't leak
		-- onto the enemy kart after the magnet ends.
		local endBeamRiders: { Attachment } = {}
		if endBeamInst then
			for _, d in endBeamInst:GetDescendants() do
				if d:IsA("Attachment") then
					table.insert(endBeamRiders, d :: Attachment)
					scope:Add(d)
				end
			end
		end

		-- Fallback endpoint when there's no live target: 2 studs ahead of the
		-- Beam1/Beam2 midpoint on the activator's magnet, else the saved spawn pose.
		local function fallbackEndCF(): CFrame?
			local function anchorCF(name: string): CFrame?
				local inst = magnetHolder and magnetHolder:FindFirstChild(name, true)
				if inst and inst:IsA("Attachment") then return inst.WorldCFrame end
				if inst and inst:IsA("BasePart") then return inst.CFrame end
				return nil
			end
			local c1, c2 = anchorCF("Beam1"), anchorCF("Beam2")
			if c1 and c2 then
				local mid = c1.Position:Lerp(c2.Position, 0.5)
				return CFrame.new(mid + (-body.CFrame.RightVector) * 2)
			end
			return savedEndCF
		end

		-- Clone the authored particle emitters. They aren't parented yet --
		-- they get (re)bound onto whichever kart the magnet is engaging.
		-- Path is forgiving: VFX/<name> then <name>.
		local particleClones: { Instance } = {}
		local function loadParticle(name: string)
			local fx = Assets.get("Magnetizer", "VFX/" .. name, skin) or Assets.get("Magnetizer", name, skin)
			if not fx then return end
			if fx:IsA("BasePart") then
				nonCollidable(fx)
				tagAsProbe(fx)
			end
			table.insert(particleClones, fx)
			scope:Add(fx)
		end
		loadParticle("Breaking Apart Dark")
		loadParticle("Different Lightning")

		-- The whole magnet VFX rig, toggled as one. Capture the authored-ON
		-- effects across OnEffects folder + Beam1/Beam2 + EndBeam (found at any
		-- depth) + the target crackle; engage/disengage only flips those.
		-- (Instance refs stay valid no matter where they're later reparented.)
		local engagedFx: { Instance } = {}
		collectEnabled(magnetHolder and magnetHolder:FindFirstChild("OnEffects", true), engagedFx)
		collectEnabled(magnetHolder and magnetHolder:FindFirstChild("Beam1", true), engagedFx)
		collectEnabled(magnetHolder and magnetHolder:FindFirstChild("Beam2", true), engagedFx)
		-- collectAll (not collectEnabled): the EndBeam's "main" rig is
		-- authored OFF and meant to switch on while the magnet is on the
		-- enemy, so grab its emitters regardless of authored state.
		collectAll(endBeamInst, engagedFx)
		for _, fx in particleClones do collectEnabled(fx, engagedFx) end

		-- Authored VFX that ride the ACTIVATOR's OWN body: "Magnetic Ray"
		-- and "Sparkle" are Attachments with emitters inside, authored OFF.
		-- Parent them onto the body and fold ALL their emitters (regardless
		-- of authored Enabled state) into the engage toggle, so they switch
		-- on with the magnet and off when it disengages.
		local function loadBodyVFX(name: string)
			local fx = Assets.get("Magnetizer", "VFX/" .. name, skin) or Assets.get("Magnetizer", name, skin)
			if not fx then return end
			if fx:IsA("BasePart") then
				nonCollidable(fx)
				fx.CFrame = body.CFrame
				weldTo(body, fx)
				fx.Parent = activator
				tagAsProbe(fx)
			else
				-- Attachment (or a bare emitter): ride the body directly.
				fx.Parent = body
			end
			scope:Add(fx)
			collectAll(fx, engagedFx)
		end
		loadBodyVFX("Magnetic Ray")
		loadBodyVFX("Sparkle")

		local lastEngaged: boolean? = nil
		local function setEngaged(on: boolean)
			if on == lastEngaged then return end -- only flip on change
			lastEngaged = on
			for _, e in engagedFx do (e :: any).Enabled = on end
		end

		-- Bind the EndBeam endpoint + target crackle onto the kart currently
		-- being engaged. Only reparents when the engaged kart CHANGES.
		local boundBody: BasePart? = nil
		local function bindToTarget(b: BasePart)
			if b == boundBody then return end
			boundBody = b
			if endBeamAtt then
				endBeamAtt.Parent = b
				endBeamAtt.CFrame = endBeamOffset
			end
			-- The EndBeam's "main" rig rides the enemy directly. Keep its
			-- authored local CFrame (artist places it relative to the kart).
			for _, att in endBeamRiders do
				att.Parent = b
			end
			for _, fx in particleClones do
				if fx:IsA("BasePart") then
					for _, w in fx:GetChildren() do
						if w:IsA("WeldConstraint") and w.Name == "MagFxWeld" then w:Destroy() end
					end
					fx.CFrame = b.CFrame
					local w = Instance.new("WeldConstraint")
					w.Name = "MagFxWeld"
					w.Part0 = b
					w.Part1 = fx
					w.Parent = fx
					fx.Parent = b.Parent
				else
					fx.Parent = b -- emitters/attachments ride the body
				end
			end
		end

		-- Start disengaged so authored "on" emitters don't flash before the
		-- first proximity check this frame.
		setEngaged(false)

		-- The magnet runs on PROXIMITY: it starts when any opponent is within
		-- EngageRange and stops when none are. Each frame we grab the nearest
		-- in-range opponent and point the rig at them; if there's no one, the
		-- whole rig switches off and EndBeam falls back. Aborts if our body dies.
		scope:Connect(RunService.Heartbeat, function()
			if not body.Parent or not activator.Parent then
				scope:Clean()
				return
			end
			local near = Karts.findNearestOpponent(activator, ownerId, CONFIG.EngageRange)
			local nearBody = if near then near.body else nil
			setEngaged(nearBody ~= nil)
			if nearBody then
				bindToTarget(nearBody)
				if endBeamPart then
					endBeamPart.CFrame = nearBody.CFrame * endBeamOffset
				end
			elseif endBeamPart then
				local fb = fallbackEndCF()
				if fb then endBeamPart.CFrame = fb end
			end
		end)

		task.delay(duration, function() scope:Clean() end)
	end,
}
