--!strict
local RunService = game:GetService("RunService")

local ActionFeed = require(script.Parent.Parent.Parent:WaitForChild("ActionFeed"))
local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local Karts = require(script.Parent:WaitForChild("Karts"))
local Assets = require(script.Parent:WaitForChild("Assets"))
local Scope = require(script.Parent:WaitForChild("Scope"))
local Effects = require(script.Parent:WaitForChild("Effects"))
local Targeting = require(script.Parent:WaitForChild("Targeting"))
local Traps = require(script.Parent:WaitForChild("Traps"))

-- Tag welded prop parts so other karts' wall-sweeps treat them as part of the kart.
local tagAsProbe = Traps.tagAsKartProbe

-- Collect every currently-ENABLED emitter/beam/trail under `root` into `into`.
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

-- Like collectEnabled but grabs every toggle-class emitter regardless of Enabled state.
-- For VFX authored OFF that the code switches on (Magnetic Ray / Sparkle).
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
	PullMinStuds = 5,
	PullMaxStuds = 40,
	-- Proximity at which the welded magnet VFX engages a target; beyond it the rig is off.
	EngageRange = 40,
	-- Allies skip the wall check (avoids the raycast grazing the track on banked turns).
	RequireLineOfSightAlly = false,
	RequireLineOfSightEnemy = true,

	-- Keep <= Cooldown so two casts can't overlap into duplicate props.
	MagnetDuration = 5,

	-- Ally branch: mutual top-speed buff (drafting), +AllyBoostMag on both karts.
	AllyDurSec = 6,
	AllyBoostMag = 20,

	-- Enemy branch: a speed CAP at this fraction of the victim's own top speed, NOT Effects.slow --
	-- that one re-multiplies velocity every tick, so it compounds against the integrator and parks
	-- the victim near a standstill however gentle the number looks. This is undodgeable (no
	-- projectile to swerve, no trap to read), so it should cost a place, not the race: you stay in
	-- the pack, you just can't pull away.
	EnemyDurSec = 4,
	EnemySpeedCapFactor = 0.8,

	-- FALLBACK placement studs for karts without a mount attachment (Karts.getMount wins).
	MagnetForwardStuds = 4.0,
	MagnetHeightStuds = 1.5,
	MagnetSideStuds = 0,

	-- Applied on TOP of the mount's orientation; corrects an asset authored wrong.
	MagnetPitchRadians = math.rad(90),
	MagnetYawRadians = math.rad(180),
	MagnetRollRadians = 0,

	-- Offset along the FrontMount attachment's local axes.
	MountOffsetForwardStuds = 2.0,
	MountOffsetUpStuds = 0,
	MountOffsetRightStuds = 0,

	MagnetColor = Color3.fromRGB(255, 200, 45),
	ArcColorAlly = Color3.fromRGB(120, 240, 140),
	ArcColorEnemy = Color3.fromRGB(140, 230, 255),

	-- EndBeam endpoint in the target's local frame (front -X, up +Y) so it rides them.
	EndBeamAheadStuds = 3.0,
	EndBeamDownStuds = 1.5,
	EndBeamSideStuds = 0,

	-- Kept >= MagnetDuration so a recast can't overlap into duplicate props.
	Cooldown = 24.0,
}

local MagnetRig = {}
MagnetRig.CONFIG = CONFIG

-- World CFrame to weld the magnet onto the kart. FrontMount wins, body-local is fallback.
-- Mount axes: forward +X, up +Y, right +Z.
-- Placement read off the magnet model itself, so a skin whose art is authored on different axes
-- carries its own correction rather than this module learning skin ids (same idea as BalloonRig's
-- propPlacement). Missing = CONFIG, which is tuned for the DEFAULT magnet mesh — that one needs
-- pitch 90 / yaw 180 and sits 4 studs out front as a held prop. Art that reads as a FIELD around the
-- kart wants none of that: no correction, centred on the body.
local function magnetPlacement(clone: Instance?)
	local function num(name: string, fallback: number): number
		local v = clone and clone:GetAttribute(name)
		return if typeof(v) == "number" then v else fallback
	end
	return {
		pitch = math.rad(num("MountPitch", math.deg(CONFIG.MagnetPitchRadians))),
		yaw = math.rad(num("MountYaw", math.deg(CONFIG.MagnetYawRadians))),
		roll = math.rad(num("MountRoll", math.deg(CONFIG.MagnetRollRadians))),
		-- Fallback-branch placement (kart has no mount attachment).
		forward = num("MountForward", CONFIG.MagnetForwardStuds),
		height = num("MountHeight", CONFIG.MagnetHeightStuds),
		side = num("MountSide", CONFIG.MagnetSideStuds),
		-- Mount-branch placement, along the ATTACHMENT's own axes. Every kart ships a FrontMount, so
		-- this is the branch that actually runs -- the trio above almost never does. Both are exposed
		-- or a skin can only steer the path it never takes.
		offForward = num("MountOffsetForward", CONFIG.MountOffsetForwardStuds),
		offUp = num("MountOffsetUp", CONFIG.MountOffsetUpStuds),
		offRight = num("MountOffsetRight", CONFIG.MountOffsetRightStuds),
	}
end

-- A skin whose art is sized and posed against the real karts can skip the attribute-steered path
-- entirely: an attachment named `SkinMount_<SkinId>` on the kart Body IS the prop's pivot, and its
-- `MountScale` attribute the prop's size. Nothing is applied on top -- no axis correction, no
-- offsets -- because the pose was authored per kart. Voidpull needs this: it's a 35-stud field, not
-- a bolt-on prop, so it wants a different size and centre on every kart. Absent = the CONFIG path,
-- which the default magnet keeps. Deliberately NOT the generic `AbilityMount_Magnetizer`, which
-- would capture the base magnet too and re-aim `Targeting.resolveForward`.
local function skinMountFor(kart: Model, skinId: string?): Attachment?
	if not skinId or skinId == "" then return nil end
	local found = kart:FindFirstChild("SkinMount_" .. skinId, true)
	return if found and found:IsA("Attachment") then found :: Attachment else nil
end

local function magnetMountCFrame(kart: Model, body: BasePart, o, skinMount: Attachment?): CFrame
	if skinMount then
		return skinMount.WorldCFrame
	end
	local rot = CFrame.Angles(o.pitch, o.yaw, o.roll)
	local mount = Karts.getMount(kart, "Magnetizer")
	local baseCF, fwd, up, right
	if mount then
		local mcf = mount.WorldCFrame
		baseCF = mcf * rot
		fwd, up, right = mcf.RightVector, mcf.UpVector, mcf.ZVector
	else
		local cf = Karts.getCFrame(kart) or body.CFrame
		baseCF = cf * CFrame.new(o.side, o.height, -o.forward) * rot
		fwd, up, right = -cf.RightVector, cf.UpVector, cf.LookVector
	end
	return baseCF
		+ fwd * o.offForward
		+ up * o.offUp
		+ right * o.offRight
end

function MagnetRig.canActivate(ownerId: number): (boolean, string?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return false, "no-kart" end

		-- ally = any direction (drafting); enemy = front/left/right only. Closest wins, ally
		-- beats enemy on ties.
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
			-- Drop any stale lock so a previous cast's target isn't re-applied.
			Targeting.clearLockedTarget(activator, "Magnetizer")
		end
		return true
end

-- ctx.forcedVictimId names the victim outright (AbilityService.forceActivate: the admin "apply to X"
-- path, and the tutorial's magnet lesson). It has to be honoured HERE rather than left to the lock,
-- because forceActivate deliberately SKIPS CanActivate when a victim is given — and CanActivate is the
-- only thing that stamps the lock. Without this the cast fired its VFX and applied nothing at all,
-- which is the worst shape a forced cast can take: it looks like it worked.
function MagnetRig.onServerActivated(ownerId: number, ctx: any?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local forcedId = if type(ctx) == "table" then ctx.forcedVictimId else nil
		local target = if typeof(forcedId) == "number"
			then Karts.findByOwner(forcedId)
			else Targeting.getLockedTarget(activator, "Magnetizer")
		if not target then return end

		-- Re-classify against the current world (CanActivate's pick may have lagged).
		local cls = Targeting.classify(activator, target, "Magnetizer")
		if not cls then return end

		if cls.ally then
			-- Mutual draft: both karts get a top-speed boost. NoCollide so overlap is clean.
			Effects.boost(activator, CONFIG.AllyBoostMag, CONFIG.AllyDurSec)
			Effects.boost(target, CONFIG.AllyBoostMag, CONFIG.AllyDurSec)
			Effects.noCollide(activator, CONFIG.AllyDurSec)
			Effects.noCollide(target, CONFIG.AllyDurSec)
		else
			-- Enemy front/left/right (CanActivate filtered out behind). A FORCED victim skips that
			-- filter with the rest of CanActivate, so a forced magnet can drag from any angle.
			Effects.speedCap(target, CONFIG.EnemySpeedCapFactor, CONFIG.EnemyDurSec)
			Effects.noCollide(activator, CONFIG.EnemyDurSec)
			Effects.noCollide(target, CONFIG.EnemyDurSec)
			-- The magnet applies its debuff straight through Effects rather than Runtime.applyEffect,
			-- which is where every other ability's hit reaches the feed — so this was the one offensive
			-- ability in the game that slowed you ANONYMOUSLY. ActionFeed already had its verb
			-- ("reeled in"); nothing ever called it. Unconditional, as Runtime's own report is: a
			-- shielded victim still gets the line, and the bubble's own flash tells the block story.
			ActionFeed.report(ownerId, target:GetAttribute("OwnerUserId"), "Magnetizer")
		end
		-- Don't clear the lock here — each client's OnActivated reads the stamp to
		-- build VFX. The next CanActivate cycle overwrites it.
end

-- One magnet rig per owner. The cooldown already outlasts MagnetDuration and prevents overlap, but
-- this makes "replace, don't stack" hold by construction too — so a cooldown change or force-cast
-- can never leave two welded props + two proximity loops on one kart.
local activeByOwner: { [number]: () -> () } = {}

function MagnetRig.onActivated(ownerId: number, _abilityId: string, _kartModel: Model?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local body = Karts.getBody(activator)
		if not body then return end

		-- Skin overlay: authored Skins/<skinId>/Models/Magnet, VFX/*, Sounds/Chime
		-- win over the default rig. Spawn stamps Skin_Magnetizer from the profile.
		local skin = Karts.getSkin(activator, "Magnetizer")

		local scope = Scope.new()

		-- Supersede any prior rig for this owner before building a new one.
		local teardown
		teardown = function()
			if activeByOwner[ownerId] == teardown then activeByOwner[ownerId] = nil end
			scope:Clean()
		end
		local prev = activeByOwner[ownerId]
		if prev then prev() end
		activeByOwner[ownerId] = teardown

		-- The magnet always equips for MagnetDuration; no locked target required. The
		-- one-time ally-boost / enemy-slow is server-side. Here the device spawns and
		-- the proximity loop engages whoever comes near.
		local duration = CONFIG.MagnetDuration

		local function nonCollidable(p: BasePart)
			p.Anchored = false
			p.CanCollide = false
			p.CanQuery = false
			p.CanTouch = false
			p.Massless = true
		end

		-- Weld (JointInstance), NOT WeldConstraint: Model:ScaleTo rescales a Weld's C0 but not a
		-- WeldConstraint's captured offset, so MiniMode/GiantMode would snap the prop back to the
		-- full-size offset while its parts shrink.
		local function weldTo(parent: BasePart, child: BasePart)
			local w = Instance.new("Weld")
			w.Part0 = parent
			w.Part1 = child
			w.C0 = parent.CFrame:Inverse() * child.CFrame
			w.Parent = child
		end

		-- Magnet prop welded onto the activator. Asset model if authored (carries
		-- Beam1/Beam2 + EndBeam + Beams/VFX), else a procedural crossbar. The beam
		-- look lives entirely in the authored model.
		local magnetHolder: Instance? = nil
		local magnetPrim: BasePart? = nil
		-- EndBeam rides the target, not the activator. Found before welding so it
		-- (and its descendants) can be skipped.
		local endBeamInst: Instance? = nil

		local assetMagnet = Assets.get("Magnetizer", "Models/Magnet", skin)
		-- Resolved from the asset so a skin can override the default prop's axis correction + offset.
		local place = magnetPlacement(assetMagnet)
		local skinMount = skinMountFor(activator, skin)
		if assetMagnet then
			endBeamInst = assetMagnet:FindFirstChild("EndBeam", true)
			if assetMagnet:IsA("BasePart") then
				nonCollidable(assetMagnet)
				assetMagnet.CFrame = magnetMountCFrame(activator, body, place, skinMount)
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
					-- Scale BEFORE the pivot: ScaleTo scales about the pivot, and the welds below
					-- capture their C0 from the final part CFrames.
					local mountScale = skinMount and skinMount:GetAttribute("MountScale")
					if typeof(mountScale) == "number" and mountScale > 0 then
						assetMagnet:ScaleTo(mountScale)
					end
					assetMagnet:PivotTo(magnetMountCFrame(activator, body, place, skinMount))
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
			-- Procedural fallback: a red glowing crossbar with two prongs.
			local magnet = Instance.new("Part")
			magnet.Name = "MagnetProp"
			magnet.Size = Vector3.new(1.6, 1.4, 0.8)
			magnet.Material = Enum.Material.Neon
			magnet.Color = CONFIG.MagnetColor
			nonCollidable(magnet)
			magnet.CFrame = magnetMountCFrame(activator, body, place)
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

		-- EndBeam drives the far end of the authored beam/VFX. Detached so it follows
		-- the target (authored Beams reference its attachment by instance). Part ->
		-- anchored + CFrame-driven each frame; Attachment -> reparented onto the target.
		-- Offset in the target's local frame (front -X, down -Y, side +Z).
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
			p.Parent = MatchScene.localVfxParent()
			scope:Add(p)
			endBeamPart = p
		elseif endBeamInst and endBeamInst:IsA("Attachment") then
			local a = endBeamInst :: Attachment
			savedEndCF = a.WorldCFrame
			scope:Add(a)
			endBeamAtt = a -- (re)parented onto the engaged kart in the loop
		end

		-- Effect attachments authored under the EndBeam that ride the engaged enemy's
		-- body (enemy-side counterpart to the player's Magnetic Ray / Sparkle).
		-- Reparented in bindToTarget; emitters folded into engagedFx. Scope-tracked
		-- so they don't leak onto the enemy after the magnet ends.
		local endBeamRiders: { Attachment } = {}
		if endBeamInst then
			for _, d in endBeamInst:GetDescendants() do
				if d:IsA("Attachment") then
					table.insert(endBeamRiders, d :: Attachment)
					scope:Add(d)
				end
			end
		end

		-- Fallback endpoint with no live target: 2 studs ahead of the Beam1/Beam2
		-- midpoint, else the saved spawn pose. Resolve the anchor INSTANCES once (the recursive
		-- FindFirstChild ran every frame while disengaged); their live WorldCFrame is read per frame.
		local beam1Inst = magnetHolder and magnetHolder:FindFirstChild("Beam1", true)
		local beam2Inst = magnetHolder and magnetHolder:FindFirstChild("Beam2", true)
		local function anchorCF(inst: Instance?): CFrame?
			if inst and inst:IsA("Attachment") then return inst.WorldCFrame end
			if inst and inst:IsA("BasePart") then return inst.CFrame end
			return nil
		end
		local function fallbackEndCF(): CFrame?
			local c1, c2 = anchorCF(beam1Inst), anchorCF(beam2Inst)
			if c1 and c2 then
				local mid = c1.Position:Lerp(c2.Position, 0.5)
				return CFrame.new(mid + (-body.CFrame.RightVector) * 2)
			end
			return savedEndCF
		end

		-- The default pack's ray and sparkle are authored as "Vfx Magnetic Ray" / "Vfx Magnetic
		-- Sparkle" while Voidpull's are plain "Magnetic Ray" -- so a lookup for one name silently
		-- found nothing on the other pack, and the base magnet has been casting with no ray and no
		-- sparkle at all. Try each spelling rather than renaming art a skin already matches.
		local function magnetAsset(name: string): Instance?
			return Assets.get("Magnetizer", "VFX/" .. name, skin)
				or Assets.get("Magnetizer", "VFX/Vfx " .. name, skin)
				or Assets.get("Magnetizer", "VFX/Vfx Magnetic " .. name, skin)
				or Assets.get("Magnetizer", name, skin)
		end

		-- Clone the authored particle emitters; (re)bound onto whichever kart the
		-- magnet is engaging.
		local particleClones: { Instance } = {}
		local function loadParticle(name: string)
			local fx = magnetAsset(name)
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

		-- The whole magnet VFX rig, toggled as one. Capture the authored-ON effects
		-- across OnEffects + Beam1/Beam2 + EndBeam + the target crackle; engage/
		-- disengage only flips those. (Instance refs survive reparenting.)
		local engagedFx: { Instance } = {}
		collectEnabled(magnetHolder and magnetHolder:FindFirstChild("OnEffects", true), engagedFx)
		collectEnabled(magnetHolder and magnetHolder:FindFirstChild("Beam1", true), engagedFx)
		collectEnabled(magnetHolder and magnetHolder:FindFirstChild("Beam2", true), engagedFx)
		-- collectAll, not collectEnabled: the EndBeam rig is authored OFF and meant
		-- to switch on while the magnet is on the enemy.
		collectAll(endBeamInst, engagedFx)
		for _, fx in particleClones do collectEnabled(fx, engagedFx) end

		-- Authored VFX that ride the activator's own body ("Magnetic Ray", "Sparkle":
		-- Attachments with emitters, authored OFF). Parent onto the body and fold all
		-- their emitters into the engage toggle.
		local function loadBodyVFX(name: string)
			local fx = magnetAsset(name)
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
		-- Same asset, but riding the kart being DRAGGED instead of the caster. Nothing is parented
		-- here: bindToTarget reparents every particleClones entry onto the engaged kart, and re-does
		-- it whenever the target changes — so the effect follows whoever is currently caught.
		local function loadTargetVFX(name: string)
			local fx = magnetAsset(name)
			if not fx then return end
			if fx:IsA("BasePart") then
				nonCollidable(fx)
				tagAsProbe(fx)
			end
			table.insert(particleClones, fx)
			scope:Add(fx)
			collectAll(fx, engagedFx)
		end

		-- A prop declares where its ray belongs. The default magnet's reads on the caster; a skin
		-- whose pull effect should appear on the VICTIM sets NoCasterRay on its model.
		if assetMagnet and assetMagnet:GetAttribute("NoCasterRay") == true then
			loadTargetVFX("Magnetic Ray")
		else
			loadBodyVFX("Magnetic Ray")
		end
		loadBodyVFX("Sparkle")

		local lastEngaged: boolean? = nil
		local function setEngaged(on: boolean)
			if on == lastEngaged then return end -- only flip on change
			lastEngaged = on
			for _, e in engagedFx do (e :: any).Enabled = on end
		end

		-- Bind the EndBeam endpoint + target crackle onto the engaged kart. Only
		-- reparents when the engaged kart changes.
		local boundBody: BasePart? = nil
		local function bindToTarget(b: BasePart)
			if b == boundBody then return end
			boundBody = b
			if endBeamAtt then
				endBeamAtt.Parent = b
				endBeamAtt.CFrame = endBeamOffset
			end
			-- Keep each rider's authored local CFrame (artist places it relative
			-- to the kart).
			for _, att in endBeamRiders do
				att.Parent = b
			end
			for _, fx in particleClones do
				if fx:IsA("BasePart") then
					for _, w in fx:GetChildren() do
						if (w:IsA("WeldConstraint") or w:IsA("Weld")) and w.Name == "MagFxWeld" then w:Destroy() end
					end
					fx.CFrame = b.CFrame
					local w = Instance.new("Weld")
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

		-- Start disengaged so authored "on" emitters don't flash before the first
		-- proximity check.
		setEngaged(false)

		-- Whoever the rig is currently grabbing. The LOCKED target wins: it is the kart the server
		-- actually slowed (or drafted), stamped on the activator by CanActivate and replicated, so
		-- every viewer -- and above all the victim -- sees the beam land on the kart that was hit
		-- instead of on whichever kart each client independently decided was nearest. An ally draft
		-- was never engaged at all before this: findNearestOpponent skips teammates by design.
		-- Proximity stays as the fallback, so the prop still reacts for its remaining life once the
		-- lock is gone (and for a force-cast, which stamps none).
		local function engagedBody(): BasePart?
			local locked = Targeting.getLockedTarget(activator, "Magnetizer")
			if locked and locked ~= activator then
				local lb = Karts.getBody(locked)
				local lp = Karts.getPos(locked)
				local ap = Karts.getPos(activator)
				if lb and lp and ap and (lp - ap).Magnitude <= CONFIG.EngageRange then
					return lb
				end
			end
			local near = Karts.findNearestOpponent(activator, ownerId, CONFIG.EngageRange)
			return if near then near.body else nil
		end

		-- The magnet runs on proximity: engages when a target is within EngageRange. Each frame,
		-- point the rig at it; with none, the rig switches off and EndBeam falls back. Aborts if our
		-- body dies.
		scope:Connect(RunService.Heartbeat, function()
			if not body.Parent or not activator.Parent then
				teardown()
				return
			end
			local nearBody = engagedBody()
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

		task.delay(duration, teardown)
end

return MagnetRig
