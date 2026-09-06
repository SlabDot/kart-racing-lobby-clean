--!nonstrict
--@title: AbilityPreviews
--[[@description:
	Garage ability-preview runner. Every ability owns a co-located `Preview(kart, kit, ctx)` in its
	own module; `play(id, kart, ctx)` highlights the kart, optionally freezes the turntable to face
	the camera (HOLD_FACING), then runs that Preview with a kit bound to the kart (buildKit). The kit
	plays the ability's REAL authored AbilityAssets VFX/Sounds/Models at the kart's real mounts, plus
	choreography (PreviewKit). ctx = { color, shape, setOffset, hold, preview }.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local SoundService = game:GetService("SoundService")
local k = require(script.Parent:WaitForChild("PreviewKit"))
local Blackout = require(script.Parent:WaitForChild("PreviewBlackout"))
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
-- Ability descriptors, for a co-located PreviewInfo (see specOf). Acyclic: abilities never require
-- this module.
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local Assets = require(ReplicatedStorage.Scripts.Abilities.Util.Assets)
local Mockups = require(ReplicatedStorage.Scripts.Abilities.Util.Mockups)

local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")

-- Tag every spawned model/VFX (shared tag with PreviewKit) so the next preview wipes it instantly.
local function perish(inst: Instance, after: number)
	CollectionService:AddTag(inst, k.TAG)
	task.delay(after, function()
		if inst.Parent then
			inst:Destroy()
		end
	end)
end

local AbilityPreviews = {}

-- Before parenting: the watcher fires a frame late, by which time a one-shot burst has already flashed.
local function shade(inst: Instance?): Instance?
	if inst and Blackout.active() then
		Blackout.paintTree(inst)
	end
	return inst
end

local function anchorCF(kart: Model, name: string?, yoff: number?): CFrame
	local cf, size = kart:GetBoundingBox()
	local pos = cf.Position + Vector3.new(0, yoff or 0, 0)
	local toCam = k.camDir(kart) -- horizontal unit vector toward the camera
	if name == "above" then
		return CFrame.new(pos + Vector3.new(0, size.Y * 0.9, 0))
	elseif name == "rear" then
		return CFrame.new(pos - toCam * (size.X * 0.55) + Vector3.new(0, -size.Y * 0.12, 0))
	elseif name == "behind" then
		return CFrame.new(pos - toCam * (size.X * 1.3) + Vector3.new(0, -size.Y * 0.35, 0))
	elseif name == "front" then
		return CFrame.new(pos + toCam * (size.X * 0.9))
	elseif name == "ground" then
		return CFrame.new(pos + Vector3.new(0, -size.Y * 0.42, 0))
	end
	return CFrame.new(pos)
end

-- Places a cloned VFX, sustains its continuous emitters for `life`, fires the one-shots, then Debris-cleans.
-- Returns the holder, so a caller that owns the lifetime can hand it back to clearShowpiece.
local function emitClone(clone: Instance, cf: CFrame, parentTo: Instance, life: number?, scale: number?, id: string?): Instance?
	local label = clone.Name
	shade(clone)
	if parentTo == workspace then
		parentTo = k.fxParent(id)
	end
	local holder: Instance? = nil
	if clone:IsA("Attachment") then
		local host = Instance.new("Part")
		host.Name = label
		host.Transparency = 1
		host.Size = Vector3.one * 0.2
		host.Anchored = true
		host.CanCollide = false
		host.CanQuery = false
		host.CanTouch = false
		host.CFrame = cf
		clone.Parent = host
		host.Parent = parentTo
		holder = host
	elseif clone:IsA("BasePart") then
		-- An anchored child does not follow its parent's CFrame, so shift every descendant by the same delta.
		local before = clone.CFrame
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
		clone.CFrame = cf
		local delta = cf * before:Inverse()
		for _, d in clone:GetDescendants() do
			if d:IsA("BasePart") then
				d.CFrame = delta * d.CFrame
			end
		end
		clone.Parent = parentTo
		holder = clone
	elseif clone:IsA("Model") then
		if clone.PrimaryPart then
			clone:PivotTo(cf)
		end
		clone.Parent = parentTo
		holder = clone
	else
		clone:Destroy()
		return false
	end
	local maxLife = 0
	local emitters = {}
	-- Trails/Beams/Lights that ship disabled (like the emitters below) are enabled for `life` too.
	local renderables = {}

	-- Choreography declared on the ART: `Sustain` runs emitters for `life` instead of firing EmitCount once,
	-- `PlayAt = <sec>` starts a group that far in. Walks UP, so a correcting parent can't strip it.
	local function attrUp(d: Instance, name: string): any
		local cur: Instance? = d
		while cur and cur ~= holder.Parent do
			local v = cur:GetAttribute(name)
			if v ~= nil then
				return v
			end
			cur = cur.Parent
		end
		return nil
	end
	local function playAtOf(d: Instance): number
		local v = attrUp(d, "PlayAt")
		return if typeof(v) == "number" then math.max(0, v) else 0
	end
	local function startEmitter(d: ParticleEmitter)
		local n = d:GetAttribute("EmitCount")
		if attrUp(d, "Sustain") ~= true and typeof(n) == "number" and n > 0 then
			d:Emit(n) -- one-shot burst; leave Enabled as authored
		else
			-- Continuous emitters ship DISABLED (e.g. every BlackHole emitter); the in-game path
			-- toggles them on via setRenderables, so mirror that here or the effect is invisible.
			d.Enabled = true
		end
	end

	for _, d in holder:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			table.insert(emitters, d)
			local at = playAtOf(d)
			if at > 0 then
				local e = d
				task.delay(at, function()
					if e.Parent then
						startEmitter(e)
					end
				end)
			else
				startEmitter(d)
			end
			maxLife = math.max(maxLife, d.Lifetime.Max)
		elseif d:IsA("Trail") or d:IsA("Beam") or d:IsA("Light") then
			if not (d :: any).Enabled then
				(d :: any).Enabled = true
				table.insert(renderables, d)
			end
		end
	end
	-- shrink a too-big authored VFX to fit the showroom (e.g. BlackHole's 42-stud RocksEffect)
	if scale and scale ~= 1 then
		local function shrink(d: Instance)
			if d:IsA("ParticleEmitter") then
				local kps = {}
				for _, kp in d.Size.Keypoints do
					table.insert(kps, NumberSequenceKeypoint.new(kp.Time, kp.Value * scale, kp.Envelope * scale))
				end
				d.Size = NumberSequence.new(kps)
				d.Speed = NumberRange.new(d.Speed.Min * scale, d.Speed.Max * scale)
			elseif d:IsA("BasePart") then
				d.Size *= scale
			end
		end
		-- ScaleTo, not per-part resizing: resizing in place shrinks the pieces and leaves them at their old offsets.
		if holder:IsA("Model") then
			holder:ScaleTo(holder:GetScale() * scale)
		elseif holder:IsA("BasePart") then
			-- Same trap part-rooted: scale each descendant's OFFSET as well as its size, or the rig comes apart.
			local rootCF = holder.CFrame
			shrink(holder)
			for _, d in holder:GetDescendants() do
				if d:IsA("BasePart") then
					local rel = rootCF:Inverse() * d.CFrame
					d.CFrame = rootCF * (CFrame.new(rel.Position * scale) * (rel - rel.Position))
				end
				shrink(d)
			end
		else
			for _, d in holder:GetDescendants() do
				shrink(d)
			end
		end
	end
	-- nil `life` = the CALLER owns the lifetime, so leave the emitters running; a showpiece clears by its tag.
	if life then
		task.delay(life, function()
			for _, d in emitters do
				d.Enabled = false
			end
			for _, d in renderables do
				(d :: any).Enabled = false
			end
		end)
		perish(holder, life + maxLife + 0.4)
	end
	return holder
end

-- Clones `onlyName` if present, else the whole folder. Auras parent to the kart so they ride the turntable.
-- skinOf reads the kart's Skin_<AbilityId>: without it every skinned ability previewed as its default art.
local function skinOf(kart: Model?, id: string): string?
	if not kart then
		return nil
	end
	local v = kart:GetAttribute("Skin_" .. id)
	return if type(v) == "string" and #v > 0 then v else nil
end

-- `tint` recolours each clone before it plays, for a skin that is a COLOUR over the shared pack
-- rather than its own art (SlimeThrow's Tomato) -- the same ramp its in-race path applies.
local function playVFX(id: string, kart: Model, anchorName: string?, life: number?, onlyName: string?, scale: number?, yoff: number?, tint: { Color3 }?): boolean
	local folder = Assets.getFolder(id, "VFX", skinOf(kart, id))
	if not folder then
		return false
	end
	life = life or 2.2
	-- "right stuff": auras emit from the Body, exhaust from BackMount (parented so they ride the
	-- spin); directional effects (behind/front/ground/above) sit at the world anchor.
	local body = kart:FindFirstChild("Body", true)
	local cf, parentTo
	if anchorName == "rear" and body and body:FindFirstChild("BackMount") then
		cf, parentTo = (body:FindFirstChild("BackMount") :: Attachment).WorldCFrame, kart
	elseif (anchorName == nil or anchorName == "center") and body then
		cf, parentTo = (body :: BasePart).CFrame, kart
	else
		cf, parentTo = anchorCF(kart, anchorName, yoff), workspace
	end

	local children: { Instance } = {}
	if onlyName then
		local c = folder:FindFirstChild(onlyName)
		if c then
			table.insert(children, c)
		end
	end
	if #children == 0 then
		for _, c in folder:GetChildren() do
			table.insert(children, c)
		end
	end

	local played = false
	for _, child in children do
		local clone = child:Clone()
		if tint then
			Assets.recolourVFX(clone, tint)
		end
		if emitClone(clone, cf, parentTo, life, scale, id) then
			played = true
		end
	end
	return played
end

-- An explicit WORLD cframe, for a burst that must land on a moving sub-part. skinId is passed: no kart here.
local function playVFXAt(id: string, worldCF: CFrame, onlyName: string, life: number?, scale: number?, skinId: string?, tint: { Color3 }?): boolean
	local folder = Assets.getFolder(id, "VFX", skinId)
	if not folder then
		return false
	end
	local function play(inst: Instance): boolean
		if tint then
			Assets.recolourVFX(inst, tint)
		end
		return emitClone(inst, worldCF, workspace, life or 1.5, scale, id) ~= nil
	end
	-- A SKIN names its art for itself (Tornado ships "Tornado"), so it cannot be made to match the base name.
	local child = folder:FindFirstChild(onlyName)
	if child then
		return play(child:Clone())
	end
	local played = false
	for _, c in folder:GetChildren() do
		if play(c:Clone()) then
			played = true
		end
	end
	return played
end

-- Mounts a named VFX on named kart attachments, parented to the kart so it rides the spin.
-- trimForIdle keeps only `Idle = true` groups where the artist named one, else the continuous emitters.
local function trimForIdle(clone: Instance)
	local function isBurst(d: ParticleEmitter): boolean
		local n = d:GetAttribute("EmitCount")
		return typeof(n) == "number" and n > 0
	end
	local function underIdleGroup(d: Instance): boolean
		local cur: Instance? = d
		while cur do
			if cur:GetAttribute("Idle") == true then
				return true
			end
			if cur == clone then
				return false
			end
			cur = cur.Parent
		end
		return false
	end

	local flagged = clone:GetAttribute("Idle") == true
	if not flagged then
		for _, d in clone:GetDescendants() do
			if d:GetAttribute("Idle") == true then
				flagged = true
				break
			end
		end
	end

	-- Rule 1: an `Idle` flag anywhere means the artist has named the idle — everything outside it goes.
	local keep: { ParticleEmitter } = {}
	for _, d in clone:GetDescendants() do
		if d.Parent and d:IsA("ParticleEmitter") then
			if flagged and not underIdleGroup(d) then
				d:Destroy()
			else
				table.insert(keep, d)
			end
		end
	end

	-- Rule 2: cap the survivors, continuous first. `IdleMax` lets a big pack say how much of itself is
	-- an idle — BlackHole is 79 emitters of cast-time spectacle and wants to rest as a hint of that.
	local max = clone:GetAttribute("IdleMax")
	if typeof(max) == "number" and #keep > max then
		table.sort(keep, function(a, b)
			return (not isBurst(a)) and isBurst(b) -- continuous ahead of one-shot
		end)
		for i = math.floor(max) + 1, #keep do
			keep[i]:Destroy()
		end
		for i = #keep, math.floor(max) + 1, -1 do
			table.remove(keep, i)
		end
	end

	-- Sustain only when nothing runs on its own: an all-burst pack would be dead a moment after appearing.
	local hasContinuous = false
	for _, d in keep do
		if not isBurst(d) then
			hasContinuous = true
			break
		end
	end
	if not hasContinuous then
		clone:SetAttribute("Sustain", true)
	end
end

-- Shared by mountVFX and mountPiece, which differ only in lifetime and in what the result hangs off.
local function prepareMount(id: string, kart: Model, vfxName: string, mountName: string, aimRear: boolean?, tint): (Instance?, CFrame?)
	local att = kart:FindFirstChild(mountName, true)
	if not (att and att:IsA("Attachment")) then
		return nil, nil
	end
	local body = kart:FindFirstChild("Body", true)
	local mountCF = (att :: Attachment).WorldCFrame
	-- Pipe attachments face the kart's SIDE and the emitters fire +Z, so re-aim +Z out the rear, keeping world-up.
	if aimRear and body and body:IsA("BasePart") then
		local pos = (att :: Attachment).WorldPosition
		mountCF = CFrame.lookAt(pos, pos - (body :: BasePart).CFrame.RightVector)
	end
	local clone = Assets.get(id, "VFX/" .. vfxName, skinOf(kart, id))
	if not clone then
		return nil, nil
	end
	-- A skin may be a COLOUR over the shared pack rather than its own art (NitroBoost).
	if tint then
		Assets.recolourVFX(clone, tint)
	end
	-- The mount part is just an emitter container (e.g. DefaultNitro ships Transparency=0, a
	-- visible box); hide it so only the flames/particles show.
	if clone:IsA("BasePart") then
		(clone :: BasePart).Transparency = 1
	end
	return clone, mountCF
end

local function mountVFX(id: string, kart: Model, vfxName: string, mounts, life: number?, aimRear: boolean?, tint): boolean
	local list = if type(mounts) == "table" then mounts else { mounts }
	local played = false
	for _, mountName in list do
		local clone, mountCF = prepareMount(id, kart, vfxName, mountName, aimRear, tint)
		if clone and mountCF and emitClone(clone, mountCF, kart, life or 2.2, nil, id) then
			played = true
		end
	end
	return played
end

-- mountVFX but emitting indefinitely under one Folder, so clearShowpiece owns it; `scale` makes it an idle.
local function mountPiece(id: string, kart: Model, vfxName: string, mounts, aimRear: boolean?, tint, scale: number?): Instance?
	local list = if type(mounts) == "table" then mounts else { mounts }
	local holder = Instance.new("Folder")
	holder.Name = id .. "Showpiece"
	holder.Parent = kart -- under the kart, so the mounts ride the turntable like every other piece
	local any = false
	for _, mountName in list do
		local clone, mountCF = prepareMount(id, kart, vfxName, mountName, aimRear, tint)
		if clone then
			trimForIdle(clone)
		end
		if clone and mountCF and emitClone(clone, mountCF, holder, nil, scale, id) then
			any = true
		end
	end
	if not any then
		holder:Destroy()
		return nil
	end
	return holder
end

-- A kart-relative anchor rather than a mount attachment, parented to the kart so it rides the turntable.
local function anchorPiece(id: string, kart: Model, vfxName: string, anchorName: string?, scale: number?, tint): Instance?
	local folder = Assets.getFolder(id, "VFX", skinOf(kart, id))
	if not folder then
		return nil
	end
	-- Same skin-names-its-own-art fallback as playVFXAt.
	local child = folder:FindFirstChild(vfxName) or folder:GetChildren()[1]
	if not child then
		return nil
	end
	local holder = Instance.new("Folder")
	holder.Name = id .. "Showpiece"
	holder.Parent = kart
	local clone = child:Clone()
	if tint then
		Assets.recolourVFX(clone, tint)
	end
	trimForIdle(clone)
	if emitClone(clone, anchorCF(kart, anchorName), holder, nil, scale, id) then
		return holder
	end
	holder:Destroy()
	return nil
end

local function scrubModel(m: Instance)
	shade(m)
	for _, d in m:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		elseif d:IsA("Highlight") or d:IsA("SelectionBox") then
			-- authored props (the bomb, balloons, …) ship with a selection Highlight; a dropped/mounted
			-- VFX model shouldn't wear a green outline.
			d:Destroy()
		end
	end
	-- Many authored models ship without a PrimaryPart (Magnet, BewareDefault) — pick one so PivotTo
	-- ORIENTS them onto the mount/anchor instead of MoveTo scattering them at the origin.
	if m:IsA("Model") and not m.PrimaryPart then
		m.PrimaryPart = m:FindFirstChildWhichIsA("BasePart")
	end
end

-- Clones an authored model onto a kart attachment; `orient` is { yaw, pitch, roll, fwd } for rigs with
-- non-standard forward axes. garagePose then nudges it to READ on the podium, which is 3/4 from the front
-- where a race mount sinks into the bodywork; `clear` seats the UNDERSIDE on the roofline, so never a tie.
local function garagePose(kart: Model, prop: Model, lift: number?, ahead: number?, clear: boolean?)
	if not (prop and prop.Parent) then
		return
	end
	local kcf, ksize = kart:GetBoundingBox()
	local fwd = -kcf.RightVector -- kart forward is -X in this game, not LookVector
	fwd = Vector3.new(fwd.X, 0, fwd.Z)
	fwd = if fwd.Magnitude > 1e-3 then fwd.Unit else Vector3.zAxis
	local rise = 0
	if clear then
		local pcf, psize = prop:GetBoundingBox()
		rise = math.max(0, (kcf.Position.Y + ksize.Y * 0.5) - (pcf.Position.Y - psize.Y * 0.5))
	end
	prop:PivotTo(
		prop:GetPivot()
			+ Vector3.new(0, rise + ksize.Y * (lift or 0), 0)
			+ fwd * (ksize.X * (ahead or 0))
	)
end

local function mountModel(id: string, kart: Model, assetPath: string, mountName: string?, life: number?, orient): Model?
	local m = Assets.get(id, assetPath, skinOf(kart, id))
	if not (m and m:IsA("Model")) then
		if m then
			m:Destroy()
		end
		return nil
	end
	-- A per-kart posed skin carries its own `SkinMount_<SkinId>` pivot, so no orient or offset applies on top.
	local skinId = skinOf(kart, id)
	local skinMount = skinId and kart:FindFirstChild("SkinMount_" .. skinId, true)
	if skinMount and not skinMount:IsA("Attachment") then
		skinMount = nil
	end
	local att = mountName and kart:FindFirstChild(mountName, true)
	local body = kart:FindFirstChild("Body", true)
	local cf = (skinMount and (skinMount :: Attachment).WorldCFrame)
		or (att and att:IsA("Attachment") and att.WorldCFrame)
		or (body and (body :: BasePart).CFrame * CFrame.new(0, 1.6, 0))
		or kart:GetPivot()
	-- A prop hung from a tie ATTACHMENT aligns the TIE to the mount, not the model pivot (as BalloonRig does).
	-- Must be an Attachment: the balloon bunch's "Tie" is a MESH whose pivot is already the knot.
	local tie = m:FindFirstChild("BalloonTie", true)
		or m:FindFirstChild("TieDown", true)
		or m:FindFirstChild("Tie", true)
	if (tie and not tie:IsA("Attachment")) or skinMount then
		tie = nil -- a skin mount is already the finished pose; hanging it off a tie would re-rotate it
	end
	-- Tie-hung and plain-mounted are EXCLUSIVE: both apply a pitch, so running the two would rotate
	-- the prop twice.
	if not tie and not skinMount then
		-- The MODEL's own attributes beat the caller's `orient`, or every skin would need a special case here.
		local function num(name: string, fallback: number?): number
			local v = m:GetAttribute(name)
			if typeof(v) == "number" then return v end
			return fallback or 0
		end
		local pitch = num("MountPitch", orient and orient.pitch)
		local yaw = num("MountYaw", orient and orient.yaw)
		local roll = num("MountRoll", orient and orient.roll)
		local fwd = num("MountOffsetForward", orient and orient.fwd)
		cf = cf * CFrame.Angles(math.rad(pitch), math.rad(yaw), math.rad(roll)) + cf.RightVector * fwd
	end
	if tie then
		local fwdV = if body then -(body :: BasePart).CFrame.RightVector else cf.LookVector
		local dir = Vector3.new(fwdV.X, 0, fwdV.Z)
		dir = if dir.Magnitude > 1e-3 then dir.Unit else Vector3.zAxis
		local lift = tonumber(m:GetAttribute("MountLift")) or 0
		local back = tonumber(m:GetAttribute("MountBack")) or 0
		-- Default pitch mirrors BalloonRig's PROP_PITCH_DEG so an un-attributed prop hangs exactly
		-- where the balloons do.
		local pitch = tonumber(m:GetAttribute("MountPitch")) or 22
		if m:GetAttribute("MountRoof") == true then
			local kcf, ksize = kart:GetBoundingBox()
			lift += (kcf.Position.Y + ksize.Y * 0.5) - cf.Position.Y
			back += (cf.Position - kcf.Position):Dot(dir)
		end
		cf = CFrame.lookAt(cf.Position, cf.Position + dir)
			* CFrame.Angles(math.rad(pitch), 0, 0)
			+ Vector3.new(0, lift, 0)
			- dir * back
	end
	scrubModel(m)
	local mountScale = skinMount and (skinMount :: Attachment):GetAttribute("MountScale")
	if typeof(mountScale) == "number" and mountScale > 0 then
		m:ScaleTo(mountScale) -- before the pivot: ScaleTo scales about it
	end
	if m.PrimaryPart then
		-- Back-solve the pivot so the TIE lands on `cf` (nil tie = pivot-first, as before).
		m:PivotTo(if tie then cf * (m:GetPivot():Inverse() * tie.WorldCFrame):Inverse() else cf)
	else
		m:MoveTo(cf.Position)
	end
	m.Parent = kart
	if life then
		perish(m, life)
	end
	return m
end

-- Fly the ability's real projectile MODEL (e.g. Rocket "Models/Ammo") toward the camera, enabling
-- its exhaust, then burst its explosion VFX at the end. Returns false if the model isn't authored.
local function flyModel(id: string, kart: Model, assetPath: string, opts): boolean
	opts = opts or {}
	local m = Assets.get(id, assetPath, skinOf(kart, id))
	if not (m and m:IsA("Model") and m.PrimaryPart) then
		if m then
			m:Destroy()
		end
		return false
	end
	scrubModel(m)
	if opts.scale and opts.scale ~= 1 then
		m:ScaleTo(m:GetScale() * opts.scale)
	end
	for _, d in m:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			d.Enabled = true
			local n = d:GetAttribute("EmitCount")
			if typeof(n) == "number" and n > 0 then
				d:Emit(n)
			end
		end
	end
	local body = kart:FindFirstChild("Body", true)
	-- Launch from an explicit muzzle if given (the animated gunner's barrel), else the body top.
	local start = (opts.from :: Vector3?) or (((body and (body :: BasePart).Position) or kart:GetPivot().Position) + Vector3.new(0, 1.4, 0))
	local dir = k.camDir(kart)
	local dest = start + dir * (opts.dist or 50)
	local dur = opts.dur or 0.5
	-- yaw corrects authored models whose nose isn't -Z (Rocket Ammo uses AmmoYawOffsetDeg = -90)
	local spin = CFrame.Angles(0, math.rad(opts.yaw or 0), 0)
	m:PivotTo(CFrame.lookAt(start, dest) * spin)
	m.Parent = workspace
	local cv = Instance.new("CFrameValue")
	cv.Value = CFrame.lookAt(start, dest) * spin
	local conn = cv.Changed:Connect(function(v)
		if m.Parent then
			m:PivotTo(v)
		end
	end)
	local tw = TweenService:Create(cv, TweenInfo.new(dur, Enum.EasingStyle.Linear), { Value = CFrame.lookAt(dest, dest + dir) * spin })
	-- `cv` is parentless and untagged, so the wipe cannot reach it: gate the payload, or a superseded rocket fires.
	local session = k.session()
	tw.Completed:Once(function()
		conn:Disconnect()
		cv:Destroy()
		if m.Parent then
			m:Destroy()
		end
		if k.session() == session then
			Assets.burstVFX(id, opts.boom or "RocketExplosion", CFrame.new(dest), skinOf(kart, id))
		end
	end)
	tw:Play()
	perish(m, dur + 0.5)
	return true
end

-- FALLBACK only: Rocket's Preview mounts the animated KartRPG rig and drops to this if it is not authored.
local function spawnGunner(id: string, kart: Model, opts): Model?
	opts = opts or {}
	local att = kart:FindFirstChild(opts.mount or "NpcMountSit", true)
	local mcf = (att and att:IsA("Attachment") and att.WorldCFrame) or kart:GetPivot()
	mcf = mcf * CFrame.Angles(0, math.rad(opts.yaw or 0), 0)
	if opts.down then
		mcf = mcf - Vector3.new(0, opts.down, 0)
	end
	local rig, torso = Mockups.r6Gunner(mcf)
	shade(rig)
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		end
	end
	if opts.launcher then
		local L = Assets.get(id, opts.launcher, skinOf(kart, id))
		if L and L:IsA("Model") then
			scrubModel(L)
			local base = (torso and torso.CFrame) or mcf
			local lcf = base * CFrame.new(0, 1.0, -1.4) * CFrame.Angles(0, math.rad(opts.launcherYaw or 0), 0)
			if L.PrimaryPart then
				L:PivotTo(lcf)
			else
				L:MoveTo(lcf.Position)
			end
			L.Parent = rig
		end
	end
	rig.Parent = kart
	-- nil life = the CALLER owns it (the garage showpiece, which lives until the selection changes).
	if opts.life then
		perish(rig, opts.life)
	end
	return rig
end

-- Drop an authored model at a WORLD anchor (e.g. TNT crate / wall behind the kart). Returns the
-- model so the preview can detonate/animate it. Cleaned after `life`.
local function dropModel(id: string, kart: Model, assetPath: string, anchorName: string?, life: number?, dist: number?): Model?
	local m = Assets.get(id, assetPath, skinOf(kart, id))
	if not (m and m:IsA("Model")) then
		if m then
			m:Destroy()
		end
		return nil
	end
	scrubModel(m)
	-- "kartfront"/"kartrear" are camera-relative, so they never depend on the kart's stacked showroom yaw.
	local cf
	if anchorName == "kartrear" or anchorName == "kartfront" then
		local center = kart:GetPivot().Position
		local toCam = k.camDir(kart) -- horizontal unit vector toward the camera
		local dir = if anchorName == "kartfront" then toCam else -toCam
		local pos = center + dir * (dist or 9)
		cf = CFrame.lookAt(pos, pos + dir) -- broad face toward the camera
	else
		cf = anchorCF(kart, anchorName or "behind")
	end
	if m.PrimaryPart then
		m:PivotTo(cf)
	else
		m:MoveTo(cf.Position)
	end
	m.Parent = workspace
	if life then
		perish(m, life)
	end
	return m
end

local function playSound(id: string, _kart: Model, name: string?, vol: number?, pitch: number?)
	local soundName = name
	if not soundName then
		local sounds = Assets.getFolder(id, "Sounds", skinOf(_kart, id))
		local first = sounds and sounds:GetChildren()[1]
		soundName = first and first.Name
	end
	if not soundName then
		return
	end
	local clone = Assets.get(id, "Sounds/" .. soundName, skinOf(_kart, id))
	if not clone or not clone:IsA("Sound") then
		return
	end
	clone.Volume = vol or 0.85
	if pitch then
		clone.PlaybackSpeed = pitch
	end
	clone.Looped = false -- a looped ambience (e.g. BlackHole's Hum) would drone on past the preview
	-- Play 2D (parented to SoundService, NOT a spatial part) so the SFX is audible in the garage no
	-- matter how far the showroom kart / the player's character sits from the camera-listener.
	clone.Parent = SoundService
	clone:Play()
	-- Bound the sound to the preview's effect length AND tag it (perish), so it stops when the preview
	-- ends and the next preview's tag-wipe kills it — instead of playing the full/looped clip out.
	perish(clone, AbilityPreviews.duration(id, skinOf(_kart, id)) + 0.3)
end

-- The kit an ability's Preview(kart, kit, ctx) gets: PreviewKit's primitives bound to the kart, plus
-- kit.hop / anchor / camDir / authored / vfx / sound. Session plumbing takes no kart, so it stays out.
local NOT_KART_BOUND = {
	session = true, track = true, after = true, endSession = true,
	driverActionStop = true, idle = true, tease = true,
}

local function buildKit(id: string, kart: Model, ctx)
	local kit = {}
	for name, fn in pairs(k) do
		if type(fn) == "function" and not NOT_KART_BOUND[name] then
			kit[name] = function(...)
				return fn(kart, ...)
			end
		end
	end
	-- Preferred over a raw task.delay for choreography: the callback is dropped outright if a newer
	-- preview started while it waited, rather than running against a kart that has moved on.
	kit.after = function(t, fn)
		k.after(t, fn)
	end
	-- Takes a token rather than the kart, so it can't ride the kart-binding sweep above.
	kit.driverActionStop = function(token)
		k.driverActionStop(token)
	end
	-- A resting showpiece's idle: fn(elapsed) -> CFrame drives the kart on the showroom's own idle channel, bound
	-- to `inst` so clearShowpiece ends the loop and snaps the kart back. No-op outside the garage.
	kit.tease = function(t, period, inSec, holdSec, outSec)
		return k.tease(t, period, inSec, holdSec, outSec)
	end
	kit.idle = function(inst: Instance, fn: (number) -> CFrame)
		local setIdle = ctx.setIdle
		if not (setIdle and inst) then
			return
		end
		local t0 = os.clock()
		local conn: RBXScriptConnection
		conn = RunService.RenderStepped:Connect(function()
			if not inst.Parent then
				conn:Disconnect()
				setIdle(nil)
				return
			end
			local ok, cf = pcall(fn, os.clock() - t0)
			setIdle(if ok and typeof(cf) == "CFrame" then cf else nil)
		end)
	end
	-- choreography (kart motion) — bound to the garage's spin offset
	kit.hop = function(h, d)
		k.hop(ctx.setOffset, h, d)
	end
	kit.bounce = function(h, c, d)
		k.bounce(ctx.setOffset, h, c, d)
	end
	kit.wobble = function(deg, d)
		k.wobble(ctx.setOffset, deg, d)
	end
	kit.shake = function(i, d)
		k.shake(ctx.setOffset, i, d)
	end
	kit.lean = function(pitch, roll, d, hold)
		k.lean(ctx.setOffset, pitch, roll, d, hold)
	end
	kit.anim = function(d, fn)
		k.anim(ctx.setOffset, d, fn)
	end
	kit.camDir = function()
		return k.camDir(kart)
	end
	-- For an ability that spawns/animates its own prop: hands it to the shared preview
	-- cleanup so a tab switch mid-effect wipes it like everything else.
	kit.perish = function(inst, after)
		perish(inst, after)
	end
	kit.anchor = function(name)
		return anchorCF(kart, name)
	end
	kit.authored = function(anchor, life, scale, yoff)
		return playVFX(id, kart, anchor, life, nil, scale, yoff)
	end
	kit.vfx = function(vfxName, anchor, life, scale, yoff, tint)
		return playVFX(id, kart, anchor, life, vfxName, scale, yoff, tint)
	end
	-- play a specific authored VFX at a WORLD cframe (e.g. at a balloon head the moment it pops)
	kit.vfxAt = function(vfxName, worldCF, life, scale, tint)
		return playVFXAt(id, worldCF, vfxName, life, scale, skinOf(kart, id), tint)
	end
	-- mount a specific VFX on named kart attachments (e.g. nitro on {"PipeLeft","PipeRight"}). Pass
	-- aimRear=true to fire the emitter out the kart's rear (exhaust) instead of the attachment's face.
	kit.mount = function(vfxName, mounts, life, aimRear, tint)
		return mountVFX(id, kart, vfxName, mounts, life, aimRear, tint)
	end
	-- Showpiece form of kit.mount: emits indefinitely, returns the holder for ShowPiece.build to hand
	-- back. `scale` shrinks it to a resting idle.
	kit.mountPiece = function(vfxName, mounts, aimRear, tint, scale)
		return mountPiece(id, kart, vfxName, mounts, aimRear, tint, scale)
	end
	-- Same, but at a kart-relative anchor instead of a named mount attachment.
	kit.anchorPiece = function(vfxName, anchorName, scale, tint)
		return anchorPiece(id, kart, vfxName, anchorName, scale, tint)
	end
	-- mount an authored model on a kart attachment (orient = {yaw,pitch,roll,fwd} fixes its facing)
	kit.mountModel = function(assetPath, mountName, life, orient)
		return mountModel(id, kart, assetPath, mountName, life, orient)
	end
	-- lift/carry a mounted prop clear of the bodywork for the podium's 3/4 shot (fractions of the
	-- kart's bounding box) — the race mount is framed from behind and hides it here
	kit.garagePose = function(prop, lift, ahead, clear)
		garagePose(kart, prop, lift, ahead, clear)
	end
	-- spawn the R6 gunner + bolt the launcher on its shoulder (Rocket)
	kit.gunner = function(opts)
		return spawnGunner(id, kart, opts)
	end
	-- fly the ability's real projectile model toward the camera, then burst its explosion
	kit.flyModel = function(assetPath, opts)
		return flyModel(id, kart, assetPath, opts)
	end
	-- drop an authored model at a WORLD anchor (e.g. a TNT crate / wall behind the kart)
	kit.dropModel = function(assetPath, anchor, life, dist)
		return dropModel(id, kart, assetPath, anchor, life, dist)
	end
	-- freeze the turntable + face the kart at the camera for `dur` (yaw offsets to a 3/4 view)
	kit.hold = function(dur, yaw)
		if ctx.hold then
			ctx.hold(dur, yaw)
		end
	end
	kit.sound = function(soundName, vol, pitch)
		playSound(id, kart, soundName, vol, pitch)
	end
	-- Keep a WORLD point framed (pass nil to release). For an effect that leaves the kart behind — the
	-- Mothership skin flying out of the showroom — a camera-local shot can't know where it went.
	kit.aim = function(pos: Vector3?, hard: boolean?)
		if ctx.aim then
			ctx.aim(pos, hard)
		end
	end

	-- Gated on the session that built it: abilities choreograph with plain task.delay chains that keep running
	-- into the next preview. Exempt: perish and the pure queries, where nil would be an error, not a no-op.
	local UNGATED = { perish = true, anchor = true, camDir = true, driverActionStop = true }
	local session = k.session()
	for name, fn in pairs(kit) do
		if type(fn) == "function" and not UNGATED[name] then
			kit[name] = function(...)
				if k.session() ~= session then
					return
				end
				return fn(...)
			end
		end
	end
	return kit
end

-- A small camera kit (drives ctx.cam via PreviewKit.camAnim). Shots are camera-LOCAL: -Z pushes in,
-- +Z pulls out, X-rotation tilts, plus a FOV delta. Each new shot cancels the previous (latest-wins).
local function buildCam(ctx)
	local setCam = ctx.cam
	local function curve(el, dur, hold)
		if el < dur then
			return el / dur
		elseif el < dur + hold then
			return 1
		end
		return math.max(0, 1 - (el - dur - hold) / dur)
	end
	local cam = {}
	cam.push = function(dist, dur, hold)
		dur, hold = dur or 0.4, hold or 1.0
		k.camAnim(setCam, dur * 2 + hold, function(_, el)
			return CFrame.new(0, 0, -(dist or 3) * curve(el, dur, hold)), 0
		end)
	end
	cam.pull = function(dist, dur, hold)
		dur, hold = dur or 0.4, hold or 1.0
		k.camAnim(setCam, dur * 2 + hold, function(_, el)
			return CFrame.new(0, 0, (dist or 4) * curve(el, dur, hold)), 0
		end)
	end
	cam.tilt = function(deg, dur, hold)
		dur, hold = dur or 0.4, hold or 1.0
		k.camAnim(setCam, dur * 2 + hold, function(_, el)
			return CFrame.Angles(math.rad(deg or 8) * curve(el, dur, hold), 0, 0), 0
		end)
	end
	cam.kick = function(dist, fov, dur)
		dur = dur or 0.5
		k.camAnim(setCam, dur, function(a)
			local t = math.sin(a * math.pi)
			return CFrame.new(0, 0, -(dist or 2) * t), (fov or 0) * t
		end)
	end
	cam.shake = function(intensity, dur)
		dur = dur or 0.5
		k.camAnim(setCam, dur, function(a)
			local m = (1 - a) * (intensity or 1)
			return CFrame.new((math.random() - 0.5) * m, (math.random() - 0.5) * m, 0)
				* CFrame.Angles(0, 0, (math.random() - 0.5) * math.rad(m * 3)), 0
		end)
	end
	cam.anim = function(dur, fn)
		k.camAnim(setCam, dur, fn)
	end

	-- camAnim is latest-wins by wall clock, so a delayed shake from the outgoing preview would steal the framing.
	local session = k.session()
	for name, fn in pairs(cam) do
		cam[name] = function(...)
			if k.session() ~= session then
				return
			end
			return fn(...)
		end
	end
	return cam
end

-- Shared by the Jump skin shots, which differ only in framing and length (a 6-stud skip to a 30-stud launch).
local function rampShot(cam, dur: number, up: number, back: number, tiltDeg: number)
	local IN, OUT = 0.3, 0.35
	cam.anim(dur, function(_, el)
		local t
		if el < IN then
			t = el / IN
		elseif el < dur - OUT then
			t = 1
		else
			t = math.max(0, (dur - el) / OUT)
		end
		t = t * t * (3 - 2 * t)
		return CFrame.new(0, up * t, back * t) * CFrame.Angles(math.rad(tiltDeg) * t, 0, 0), 0
	end)
end

-- Per-ability cinematic camera. Runs alongside the Preview; timings mirror each effect's beats.
local CAMERA: { [string]: (any, any?) -> () } = {
	-- Length and framing come from the ability's PreviewInfo, so a new Jump skin needs no entry here.
	Jump = function(cam, spec)
		local f = spec and spec.frame
		if not f then
			return -- no spec: the ability didn't declare one, so there's nothing to frame against
		end
		rampShot(cam, spec.dur, f.up, f.back, f.tilt)
	end,
	NitroBoost = function(cam)
		-- SPEED read: on ignition dolly IN + widen the FOV (a dolly-zoom — the world rushes past), hold
		-- with a fine vibration through the 3s turbo, then ease back as it fizzles.
		local IN, HOLD, OUT = 0.22, 2.4, 0.55
		cam.anim(IN + HOLD + OUT, function(_, el)
			local t
			if el < IN then
				t = el / IN
			elseif el < IN + HOLD then
				t = 1
			else
				t = math.max(0, 1 - (el - IN - HOLD) / OUT)
			end
			local s = t * t * (3 - 2 * t)
			local buzz = if el >= IN and el < IN + HOLD then (math.random() - 0.5) * 0.4 else 0
			return CFrame.new(buzz, 0, -3 * s), 15 * s
		end)
	end,
	GiantMode = function(cam)
		-- Pull back + up + look up so the swollen giant frames; ease IN as it grows, hold while giant,
		-- ease back OUT as it shrinks (the old hold-then-snap read as a jump cut).
		local GROW, HOLD, SHRINK = 0.3, 1.4, 0.4
		cam.anim(GROW + HOLD + SHRINK, function(_, el)
			local t
			if el < GROW then
				t = el / GROW
			elseif el < GROW + HOLD then
				t = 1
			else
				t = math.max(0, 1 - (el - GROW - HOLD) / SHRINK)
			end
			t = t * t * (3 - 2 * t)
			-- negative pitch = look DOWN onto the giant (positive looked up at the sky); high + a bit back.
			return CFrame.new(0, 8 * t, 17 * t) * CFrame.Angles(math.rad(-11) * t, 0, 0), 0
		end)
	end,
	MiniMode = function(cam)
		task.delay(0.1, function()
			cam.push(5, 0.4, 1.5)
		end) -- zoom into the tiny kart
	end,
	SlimeThrow = function(cam)
		-- Pull back during the windup so the gob's whole arc is on screen, then hold through the lens splat.
		local cfg = (AbilityConfigs.get("SlimeThrow") or {}).Config
		local launch = (cfg and cfg.LaunchDelay) or 3.2
		local IN, HOLD, OUT = 1.0, launch + 2.05 - 1.0, 0.5
		cam.anim(IN + HOLD + OUT, function(_, el)
			local t
			if el < IN then
				t = el / IN
			elseif el < IN + HOLD then
				t = 1
			else
				t = math.max(0, 1 - (el - IN - HOLD) / OUT)
			end
			t = t * t * (3 - 2 * t)
			return CFrame.new(0, 2.5 * t, 13 * t), 0
		end)
	end,
	Shield = function(cam)
		-- The bubble encloses the kart, so rise and look DOWN over the shell or the hexagons read as a wall.
		local IN, HOLD, OUT = 0.28, 1.5, 0.45
		cam.anim(IN + HOLD + OUT, function(_, el)
			local t
			if el < IN then
				t = el / IN
			elseif el < IN + HOLD then
				t = 1
			else
				t = math.max(0, 1 - (el - IN - HOLD) / OUT)
			end
			t = t * t * (3 - 2 * t)
			return CFrame.new(0, 7 * t, 15 * t) * CFrame.Angles(math.rad(-10) * t, 0, 0), 0
		end)
	end,
	BlackHole = function(cam)
		-- One shot, not a separate cam.shake: a second would cancel this through the camera token.
		local pull, OUT = 4.0, 0.6
		cam.anim(pull + OUT, function(_, el)
			local t
			if el < 0.8 then
				t = el / 0.8
			elseif el < pull then
				t = 1
			else
				t = math.max(0, 1 - (el - pull) / OUT)
			end
			t = t * t * (3 - 2 * t) -- smoothstep both ends
			-- collapse jolt: a quick decaying shudder right as the horizon collapses
			local jolt = 0
			if el >= pull and el < pull + 0.5 then
				jolt = math.sin(el * 55) * 1.4 * (1 - (el - pull) / 0.5)
			end
			return CFrame.new(jolt, 5 * t, 26 * t) * CFrame.Angles(math.rad(8) * t + math.rad(jolt), 0, 0), 5 * t
		end)
	end,
	DiveStomp = function(cam)
		-- Pull BACK + up a touch and look up so the higher leap frames; hold through the dive, jolt HARD
		-- at touchdown (0.70), then ease out. One shot — a separate cam.shake would cancel this.
		local IMPACT, OUT = 0.70, 0.5
		cam.anim(IMPACT + OUT, function(_, el)
			local t
			if el < 0.22 then
				t = el / 0.22
			elseif el < IMPACT then
				t = 1
			else
				t = math.max(0, 1 - (el - IMPACT) / OUT)
			end
			t = t * t * (3 - 2 * t)
			local jolt = 0
			if el >= IMPACT and el < IMPACT + 0.45 then
				jolt = (math.random() - 0.5) * 12 * (1 - (el - IMPACT) / 0.45)
			end
			return CFrame.new(jolt, 2 * t, 10 * t) * CFrame.Angles(math.rad(5) * t + math.rad(jolt), 0, 0), 0
		end)
	end,
	Rocket = function(cam)
		for i = 0, 2 do
			task.delay(i * 0.45 + 0.5, function()
				cam.shake(1.6, 0.3)
			end)
		end -- each blast
	end,
	TNTDrop = function(cam, spec)
		-- Two beats in ONE shot: creep in on the held bomb (the beat you open this preview for), then fall back
		-- wide for the blast. The jolt rides along rather than being a cam.shake, which would cancel this.
		local cfg = (AbilityConfigs.get("TNTDrop") or {}).Config
		local launch = (cfg and cfg.LaunchDelay) or 1.75
		local boom = launch + ((cfg and cfg.TossSeconds) or 0.35)
		local dur = (spec and spec.dur) or (boom + 0.75)
		local OUT = 0.5
		local function smooth(x: number): number
			x = math.clamp(x, 0, 1)
			return x * x * (3 - 2 * x)
		end
		cam.anim(dur, function(_, el)
			-- Hand-off starts on the release swing (0.35s before the bomb actually leaves the hand), so
			-- the camera is already travelling when it does instead of lurching after it.
			local handoff = smooth((el - launch + 0.35) / 0.5)
			local close = smooth(el / 0.55) * (1 - handoff)
			local wide = handoff * smooth(if el > dur - OUT then (dur - el) / OUT else 1)
			local jolt = if el >= boom and el < boom + 0.6
				then math.sin(el * 60) * 2.2 * (1 - (el - boom) / 0.6)
				else 0
			-- camera-local: -Z pushes in, +Z pulls back; +X pitch looks UP (at the raised bomb),
			-- -X looks DOWN (at the crate once it's on the ground).
			return CFrame.new(jolt, 0.8 * close + 6 * wide, -4.5 * close + 14 * wide)
				* CFrame.Angles(math.rad(6) * close - math.rad(9) * wide + math.rad(jolt), 0, 0),
				-6 * close
		end)
	end,
	CloneCar = function(cam)
		cam.pull(5, 0.5, 1.6)
	end, -- reveal the twins
	BEWARE = function(cam)
		-- Camera HIGH and looking DOWN over the wall: a level shot would let the wall wipe the kart.
		local IN, HOLD, OUT = 0.5, 1.7, 0.5
		cam.anim(IN + HOLD + OUT, function(_, el)
			local t
			if el < IN then
				t = el / IN
			elseif el < IN + HOLD then
				t = 1
			else
				t = math.max(0, 1 - (el - IN - HOLD) / OUT)
			end
			t = t * t * (3 - 2 * t)
			return CFrame.new(0, 11 * t, 13 * t) * CFrame.Angles(math.rad(-13) * t, 0, 0), 0
		end)
	end,
	UFO = function(cam)
		-- The authored saucer is 25 studs wide and parks ~21 up with the kart lifting into the beam:
		-- rise, pull back and look UP to frame saucer + beam + kart.
		local IN, HOLD, OUT = 0.5, 3.3, 0.6
		cam.anim(IN + HOLD + OUT, function(_, el)
			local t
			if el < IN then
				t = el / IN
			elseif el < IN + HOLD then
				t = 1
			else
				t = math.max(0, 1 - (el - IN - HOLD) / OUT)
			end
			t = t * t * (3 - 2 * t)
			return CFrame.new(0, 5 * t, 26 * t) * CFrame.Angles(math.rad(12) * t, 0, 0), 0
		end)
	end,
	-- Only the EYE is animated: UFO's Preview hands the hull's live position to GarageCamera.setPreviewAim, so
	-- this shot's rotation is overridden once it departs. A hand-timed pan swung at empty sky.
	["UFO/UFO_Mothership"] = function(cam)
		local IN, DEPART, DUR, OUT = 0.5, 3.8, 6.0, 0.9
		local function smooth(x: number): number
			return x * x * (3 - 2 * x)
		end
		cam.anim(DUR, function(_, el)
			local t = smooth(if el > DUR - OUT then math.max(0, (DUR - el) / OUT) else math.clamp(el / IN, 0, 1))
			-- Drop back and up a touch as it goes, so the tracked hull isn't right on the lens.
			local chase = smooth(math.clamp((el - DEPART) / 0.9, 0, 1)) * t
			return CFrame.new(0, 4 * t + 3 * chase, 31 * t + 12 * chase)
				* CFrame.Angles(math.rad(7) * t, 0, 0), -6 * chase
		end)
	end,
	-- The stock shot eases out at 4.6s, exactly as the kart is set back down, so it pulled away mid-descent.
	["BlackHole/BlackHole_Tornado"] = function(cam)
		local release, hold, OUT = 4.0, 5.1, 0.6
		cam.anim(hold + OUT, function(_, el)
			local t
			if el < 0.8 then
				t = el / 0.8
			elseif el < hold then
				t = 1
			else
				t = math.max(0, 1 - (el - hold) / OUT)
			end
			t = t * t * (3 - 2 * t)
			local jolt = 0
			if el >= release and el < release + 0.5 then
				jolt = math.sin(el * 55) * 1.4 * (1 - (el - release) / 0.5)
			end
			return CFrame.new(jolt, 5 * t, 26 * t) * CFrame.Angles(math.rad(8) * t + math.rad(jolt), 0, 0), 5 * t
		end)
	end,
	DiscoFever = function(cam)
		-- Sink the camera + look UP at the disco ball hovering over the kart (BallHeight ~15), so the
		-- ball and the boogieing kart both frame. Ease in, hold through the dance, ease back out.
		local IN, HOLD, OUT = 0.5, 4.7, 0.6
		cam.anim(IN + HOLD + OUT, function(_, el)
			local t
			if el < IN then
				t = el / IN
			elseif el < IN + HOLD then
				t = 1
			else
				t = math.max(0, 1 - (el - IN - HOLD) / OUT)
			end
			t = t * t * (3 - 2 * t)
			-- camera-local: -Y sinks the camera, +Z pulls back, +X pitch looks up at the ball.
			return CFrame.new(0, -2.5 * t, 6 * t) * CFrame.Angles(math.rad(17) * t, 0, 0), 0
		end)
	end,
	Magnetizer = function(cam)
		-- Ease in on the magnet bolted to the nose and hold through the pulses, then out — a slow
		-- creep rather than a static frame so the field reads as alive.
		cam.push(3, 0.5, 2.2)
	end,
	BalloonBoost = function(cam)
		-- HOLD tracks BalloonBoost.Preview's glide (0.4 + 3.4 + 0.5); a plain hold-then-snap read as a jump cut.
		local IN, HOLD, OUT = 0.55, 3.15, 0.6
		cam.anim(IN + HOLD + OUT, function(_, el)
			local t
			if el < IN then
				t = el / IN
			elseif el < IN + HOLD then
				t = 1
			else
				t = math.max(0, 1 - (el - IN - HOLD) / OUT)
			end
			t = t * t * (3 - 2 * t) -- smoothstep so both ends are soft
			return CFrame.new(0, 2.5 * t, 9 * t) * CFrame.Angles(math.rad(9) * t, 0, 0), 0
		end)
	end,
}

-- Every per-ability table here (CAMERA, HOLD_FACING, PREVIEW_DUR) takes an "<AbilityId>/<SkinId>" override
-- falling back to the plain entry, so a skin declares only what it changes (UFO's hull is 4x the saucer).
local function variant(tbl, id: string, skinId: string?)
	if skinId then
		local override = tbl[id .. "/" .. skinId]
		if override ~= nil then
			return override
		end
	end
	return tbl[id]
end

-- An ability may instead DECLARE `PreviewInfo(skinId)` beside its Preview, so length and framing come from
-- the choreography that will actually play. nil = not adopted, and every lookup falls through to the tables.
local function specOf(id: string, skinId: string?)
	local desc = AbilityConfigs.get(id)
	local fn = desc and (desc :: any).PreviewInfo
	if type(fn) ~= "function" then
		return nil
	end
	local ok, spec = pcall(fn, skinId)
	return if ok and type(spec) == "table" then spec else nil
end

-- Directional or dramatic effects read head-on, so the turntable freezes and faces the camera; radial spin.
-- Value = hold seconds, or { dur, yaw } to freeze at a 3/4 angle so an effect behind the kart swings in.
local HOLD_FACING: { [string]: any } = {
	-- Jump has no entry: it declares its own length + framing via PreviewInfo, derived from the hops
	-- that actually play. Don't add one back — it would be a second copy that goes stale silently.
	NitroBoost = 3.3, -- full turbo (3s Turbo sound) + fizzle + camera ease-out
	-- yaw 180 shows the REAR: the gunner fires backward. dur MUST exceed Rocket.luau's rig CLIP, or the
	-- resting-gunner restore overlaps the still-perishing preview rig and puts two gunners on screen.
	Rocket = { dur = 4.7, yaw = 180 },
	CloneCar = { dur = 2.6, yaw = 32 }, -- slight angle so the twins are visible; covers the despawn spin
	-- yaw 180 = show the kart's REAR to the camera, so we look BEHIND the kart at the wall towering
	-- beyond it (a head-on kart hid its own wall).
	BEWARE = { dur = 2.6, yaw = 180 },
	-- TNTDrop/SlimeThrow have no entries: they declare their own length + framing via PreviewInfo,
	-- derived from the windup/toss/fuse beats that actually play.
	DiveStomp = 1.6,
	BlackHole = 4.6,
	GiantMode = 2.4,
	MiniMode = 2.2,
	-- The Tornado skin's showcase runs past the collapse: the kart is set back down over a 1.4s
	-- settle, and the base 4.6 cut the HUD back in mid-descent.
	["BlackHole/BlackHole_Tornado"] = 5.7,
	-- Head-on so the beam reads as a straight column from the saucer down onto the kart, and the
	-- lift isn't swung out of frame by the turntable. Covers the camera move (0.5 + 3.3 + 0.6).
	UFO = 4.5,
	-- Mothership leaves banked-and-blasting sideways after the set-down (UFO's PREVIEW_LIFE - FALL +
	-- FlyOffTime), so the HUD has to stay out through the fly-off.
	["UFO/UFO_Mothership"] = 6.0,
	-- Freeze the turntable (no auto-spin) + angle 30° so the balloons floating up behind the tail
	-- stay in view. dur matches the camera move (0.55 + 2.15 + 0.6).
	BalloonBoost = { dur = 4.3, yaw = 30 },
}

-- Clip length for abilities that KEEP SPINNING (no HOLD_FACING) but whose effect outruns the short
-- default — the clean-view has to cover the whole thing.
local PREVIEW_DUR: { [string]: number } = {
	DiscoFever = 6, -- the ball drop + a few bars of the boogie
	Magnetizer = 3.6, -- the magnet stays welded + pulses the whole clip (keep == Magnetizer.Preview LIFE)
}

-- An ability with PreviewInfo answers for itself; else HOLD_FACING, else PREVIEW_DUR, else the default.
local DEFAULT_PREVIEW_DUR = 2.8
function AbilityPreviews.duration(id: string, skinId: string?): number
	local spec = specOf(id, skinId)
	if spec and type(spec.dur) == "number" then
		return spec.dur
	end
	local h = variant(HOLD_FACING, id, skinId)
	if type(h) == "number" then
		return h
	elseif type(h) == "table" then
		return h.dur or DEFAULT_PREVIEW_DUR
	end
	return variant(PREVIEW_DUR, id, skinId) or DEFAULT_PREVIEW_DUR
end

-- The equipped skin for `id` on this kart, or nil. Exposed so callers that need the preview's length
-- (the garage's clean-view hold) resolve the same variant this module will actually play.
function AbilityPreviews.skinOf(kart: Model?, id: string): string?
	return skinOf(kart, id)
end

-- The ability's VFX at a POINT, for a caller with no kart or podium (the prize wheel). Trimmed to the
-- resting idle, so a 79-emitter cast plays as a hint of itself; `parent` owns the rig.
function AbilityPreviews.playAt(id: string, cf: CFrame, life: number, scale: number?, parent: Instance?, skinId: string?): boolean
	local folder = (if skinId then Assets.getFolder(id, "VFX", skinId) else nil) or Assets.getFolder(id, "VFX")
	if not folder then
		return false
	end
	-- ONE effect, not the folder: the whole pack at once is a cast. A skin names its art for itself
	-- (BlackHole's Tornado ships "Tornado"), hence the first-child fallback.
	local pick = folder:FindFirstChild(id) or folder:GetChildren()[1]
	if not pick then
		return false
	end
	-- On top of `PreviewScale`, the art's own showroom size: a pack already tuned for the garage needs
	-- nothing extra here.
	local authored = folder:GetAttribute("PreviewScale")
	local size = (if typeof(authored) == "number" then authored else 1) * (scale or 1)
	local clone = pick:Clone()
	trimForIdle(clone)
	return emitClone(clone, cf, parent or workspace, life, size, id) and true or false
end

-- SHOWPIECE: the ability's gear worn on the podium kart at REST. Opt in with a `ShowPiece` table
-- ({ asset, mount, lift, ahead, clear } -- the garagePose fractions), or a `build(kart, kit) -> Instance?`
-- for a piece that must move; `asset` resolves through the skin chain, and an UNOWNED piece is flat black.
-- Its own tag, NOT the preview's: a preview wipe would take the piece with it, and the two need separate lives.
local SHOWPIECE_TAG = "AbilityShowpiece"

function AbilityPreviews.clearShowpiece()
	for _, inst in CollectionService:GetTagged(SHOWPIECE_TAG) do
		inst:Destroy()
	end
end

-- `ctx` carries only what a RESTING piece may drive (setIdle): it frames nothing and owns no lens.
function AbilityPreviews.showpiece(id: string, kart: Model?, ctx: any?): boolean
	AbilityPreviews.clearShowpiece()
	if not kart then
		return false
	end
	local desc = AbilityConfigs.get(id)
	local piece = desc and (desc :: any).ShowPiece
	if type(piece) ~= "table" then
		return false
	end

	local prop: Instance? = nil
	if type(piece.build) == "function" then
		-- Must return an Instance and must NOT schedule its own destruction: clearShowpiece owns the lifetime.
		local ok, built = pcall(piece.build, kart, buildKit(id, kart, ctx or {}))
		-- Loudly: a build that throws used to be indistinguishable from an ability with no piece at
		-- all, so a broken showpiece just silently stopped appearing.
		if not ok then
			warn(`[AbilityPreviews] '{id}' ShowPiece.build errored: {built}`)
		end
		prop = if ok and typeof(built) == "Instance" then built else nil
	elseif type(piece.asset) == "string" then
		local ok, m = pcall(mountModel, id, kart, piece.asset, piece.mount, nil, piece.orient)
		if ok and m then
			garagePose(kart, m, piece.lift, piece.ahead, piece.clear)
			prop = m
		end
	end
	if not prop then
		return false
	end
	CollectionService:AddTag(prop, SHOWPIECE_TAG)
	-- `ctx.locked`: a flat black fill with no rim, so the SHAPE reads and the detail stays behind the purchase.
	-- A Highlight rather than a recolour, because the piece is rebuilt every refresh and nothing has to undo it.
	if ctx and (ctx :: any).locked then
		-- HELD, not painted once: emitters and lights glow through a Highlight, and a piece that cycles repaints itself.
		Blackout.hold(prop)
		local hl = Instance.new("Highlight")
		hl.Name = "GarageLockedTint"
		hl.DepthMode = Enum.HighlightDepthMode.Occluded
		hl.FillColor = Color3.new(0, 0, 0)
		hl.FillTransparency = 0
		hl.OutlineTransparency = 1
		hl.Adornee = prop
		hl.Parent = prop
	end
	return true
end

-- Re-tapping the SAME ability is ignored until its clip FINISHES: a flat 0.35s window let a second press
-- land mid-clip on a kart the first had transformed, which walked Mini's kart smaller each time.
local RETRIGGER_GAP = 0.35 -- floor, for a clip too short to be its own delay
local lastId: string? = nil
local lastAt = 0
local lastGap = RETRIGGER_GAP

-- Order matters: end the session FIRST so nothing is still writing to the kart or the lens, then destroy the
-- spawns, then snap the kart transforms back -- or a lingering fade carries into the next ability.
function AbilityPreviews.stop(kart: Model?, ctx)
	ctx = ctx or {}
	lastId = nil
	Blackout.stop()
	k.endSession()
	for _, inst in CollectionService:GetTagged(k.TAG) do
		inst:Destroy()
	end
	-- The resting prop comes off for the duration: the clip mounts its own copy, and two would
	-- overlap. The garage puts it back when the clip ends.
	AbilityPreviews.clearShowpiece()
	if kart then
		k.resetKart(kart)
	end
	k.animStop(ctx.setOffset)
	k.camStop(ctx.cam)
	if ctx.aim then
		ctx.aim(nil, true) -- hard: a previous preview's tracked point must not bleed into this one
	end
end

-- Returns false if this call was debounced away, so a caller doesn't run the cinematic chrome/restore
-- pass for a preview that never started.
function AbilityPreviews.play(id: string, kart: Model?, ctx): boolean
	if not kart then
		return false
	end
	ctx = ctx or {}

	local now = os.clock()
	if id == lastId and now - lastAt < lastGap then
		return false
	end
	AbilityPreviews.stop(kart, ctx)
	lastId, lastAt = id, now
	lastGap = math.max(AbilityPreviews.duration(id, skinOf(kart, id)), RETRIGGER_GAP)

	-- The selection flash goes on BEFORE the blackout: it adorns the kart, which is one of the roots
	-- below, and a blacked-out one would darken the (owned) kart for its whole fade.
	local color = ctx.color or Color3.fromRGB(120, 170, 255)
	k.highlight(kart, color)

	-- The roots are every parent a spawn can land in: the preview FX folder, the scene VFX and Props folders,
	-- and the KART itself. Only what arrives from here on is touched, so the kart's bodywork is left alone.
	if ctx.locked then
		Blackout.start({
			k.fxParent(),
			MatchScene.localVfxParent(),
			MatchScene.localPropsParent(),
			kart,
		}, k.TAG)
	end

	local skinId = skinOf(kart, id)

	-- Stop the turntable + face the camera for directional/dramatic abilities.
	local spec = specOf(id, skinId)
	if ctx.hold then
		if spec and spec.hold then
			ctx.hold(spec.dur, spec.yaw)
		else
			local h = variant(HOLD_FACING, id, skinId)
			if h then
				if type(h) == "table" then
					ctx.hold(h.dur, h.yaw)
				else
					ctx.hold(h)
				end
			end
		end
	end

	-- The shot receives the ability's spec, so it can frame off the real choreography; older shots ignore it.
	local shot = variant(CAMERA, id, skinId)
	if ctx.cam and shot then
		pcall(shot, buildCam(ctx), spec)
	end

	-- Every ability owns its effect in a co-located Preview(kart, kit, ctx).
	if ctx.preview then
		local ok, err = pcall(ctx.preview, kart, buildKit(id, kart, ctx), ctx)
		if not ok then
			warn(`[AbilityPreviews] '{id}' Preview errored: {err}`)
		end
		return true
	end

	-- Safety net if an ability ever ships without a Preview: just play its real VFX + sound.
	if not playVFX(id, kart, "center", 2.2) then
		k.burst(kart, color, 45)
	end
	playSound(id, kart)
	return true
end

return AbilityPreviews
