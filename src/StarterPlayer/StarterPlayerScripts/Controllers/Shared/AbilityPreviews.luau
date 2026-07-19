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
local Assets = require(ReplicatedStorage.Scripts.Abilities.Util.Assets)
local Mockups = require(ReplicatedStorage.Scripts.Abilities.Util.Mockups)

local CollectionService = game:GetService("CollectionService")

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

-- Place a cloned authored VFX at `cf` under `parentTo`, sustain its continuous emitters for `life` +
-- fire its one-shot EmitCount ones, then disable + Debris-clean. World-space spawns (parentTo ==
-- workspace) collect under Workspace.AbilityPreviewFX/<id>; auras parented to the kart stay on it so
-- they ride the turntable. Returns true if it placed.
local function emitClone(clone: Instance, cf: CFrame, parentTo: Instance, life: number, scale: number?, id: string?): boolean
	local label = clone.Name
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
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
		clone.CFrame = cf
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
	for _, d in holder:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			table.insert(emitters, d)
			local n = d:GetAttribute("EmitCount")
			if typeof(n) == "number" and n > 0 then
				d:Emit(n) -- one-shot burst; leave Enabled as authored
			else
				-- Continuous emitters ship DISABLED (e.g. every BlackHole emitter); the in-game path
				-- toggles them on via setRenderables, so mirror that here or the effect is invisible.
				d.Enabled = true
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
		if holder:IsA("BasePart") then
			shrink(holder)
		end
		for _, d in holder:GetDescendants() do
			shrink(d)
		end
	end
	task.delay(life, function()
		for _, d in emitters do
			d.Enabled = false
		end
		for _, d in renderables do
			(d :: any).Enabled = false
		end
	end)
	perish(holder, life + maxLife + 0.4)
	return true
end

-- Play this ability's authored AbilityAssets VFX PROPERLY (the reason previews read like the real
-- ability): clone `onlyName` if given+present, else ALL the folder's children (robust to name
-- mismatches). Auras ("center"/nil) parent to the kart so they ride the turntable; directional
-- effects sit at the world anchor. Continuous emitters run for `life`, one-shot EmitCount emitters
-- fire once, then everything disables + Debris-cleans after the last particle dies. Returns true if
-- anything played.
local function playVFX(id: string, kart: Model, anchorName: string?, life: number?, onlyName: string?, scale: number?, yoff: number?): boolean
	local folder = Assets.getFolder(id, "VFX")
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
		if emitClone(child:Clone(), cf, parentTo, life, scale, id) then
			played = true
		end
	end
	return played
end

-- Like playVFX but at an explicit WORLD cframe instead of a kart anchor — for a burst that must land
-- at a specific moving sub-part (e.g. each balloon head the instant it pops). Collects under the
-- preview FX folder + is tagged, like every other preview spawn.
local function playVFXAt(id: string, worldCF: CFrame, onlyName: string, life: number?, scale: number?): boolean
	local folder = Assets.getFolder(id, "VFX")
	if not folder then
		return false
	end
	local child = folder:FindFirstChild(onlyName)
	if not child then
		return false
	end
	return emitClone(child:Clone(), worldCF, workspace, life or 1.5, scale, id)
end

-- Mount a SPECIFIC authored VFX onto named kart attachments (e.g. nitro flames on PipeLeft +
-- PipeRight, exactly like the in-game NitroFlames controller). Parented to the kart so it rides the
-- spin; emits for `life`.
local function mountVFX(id: string, kart: Model, vfxName: string, mounts, life: number?, aimRear: boolean?): boolean
	local list = if type(mounts) == "table" then mounts else { mounts }
	local body = kart:FindFirstChild("Body", true)
	local played = false
	for _, mountName in list do
		local att = kart:FindFirstChild(mountName, true)
		if att and att:IsA("Attachment") then
			local mountCF = att.WorldCFrame
			-- The exhaust-pipe attachments face the kart's SIDE and the flame emitters fire out their
			-- +Z (EmissionDirection = Back), so mounted raw the flames shoot sideways. Re-aim so +Z
			-- points out the kart REAR (kart forward = -Body.RightVector, so rear = +RightVector),
			-- keeping world-up so the upward sparks still rise.
			if aimRear and body and body:IsA("BasePart") then
				local pos = att.WorldPosition
				mountCF = CFrame.lookAt(pos, pos - (body :: BasePart).CFrame.RightVector)
			end
			local clone = Assets.get(id, "VFX/" .. vfxName)
			if clone then
				-- The mount part is just an emitter container (e.g. DefaultNitro ships Transparency=0, a
				-- visible box); hide it so only the flames/particles show.
				if clone:IsA("BasePart") then
					(clone :: BasePart).Transparency = 1
				end
				if emitClone(clone, mountCF, kart, life or 2.2, nil, id) then
					played = true
				end
			end
		end
	end
	return played
end

local function scrubModel(m: Instance)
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

-- Clone an authored AbilityAssets model (e.g. Rocket "Models/Rocket Launcher") and mount it on a
-- kart attachment (or the Body), parented to the kart so it rides the spin. Cleaned after `life`.
-- `orient` = { yaw, pitch, roll, fwd } degrees + a forward offset along the mount axis (mirrors the
-- in-game rigs, whose authored models have non-standard forward axes — e.g. the magnet pitch 90/yaw 180).
local function mountModel(id: string, kart: Model, assetPath: string, mountName: string?, life: number?, orient): Model?
	local m = Assets.get(id, assetPath)
	if not (m and m:IsA("Model")) then
		if m then
			m:Destroy()
		end
		return nil
	end
	local att = mountName and kart:FindFirstChild(mountName, true)
	local body = kart:FindFirstChild("Body", true)
	local cf = (att and att:IsA("Attachment") and att.WorldCFrame)
		or (body and (body :: BasePart).CFrame * CFrame.new(0, 1.6, 0))
		or kart:GetPivot()
	if orient then
		local rotated = cf * CFrame.Angles(math.rad(orient.pitch or 0), math.rad(orient.yaw or 0), math.rad(orient.roll or 0))
		if orient.fwd then
			rotated = rotated + cf.RightVector * orient.fwd
		end
		cf = rotated
	end
	scrubModel(m)
	if m.PrimaryPart then
		m:PivotTo(cf)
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
	local m = Assets.get(id, assetPath)
	if not (m and m:IsA("Model") and m.PrimaryPart) then
		if m then
			m:Destroy()
		end
		return false
	end
	scrubModel(m)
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
	local start = ((body and (body :: BasePart).Position) or kart:GetPivot().Position) + Vector3.new(0, 1.4, 0)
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
	tw.Completed:Once(function()
		conn:Disconnect()
		cv:Destroy()
		if m.Parent then
			m:Destroy()
		end
		Assets.burstVFX(id, opts.boom or "RocketExplosion", CFrame.new(dest))
	end)
	tw:Play()
	perish(m, dur + 0.5)
	return true
end

-- Spawn the procedural R6 rocket gunner (Mockups.r6Gunner — what the real ability uses since the
-- authored RocketRig is empty) on `opts.mount` (NpcMountSit), oriented like the in-game rig, with the
-- launcher bolted to its shoulder. Parented to the kart so it rides the spin. Cleaned after life.
local function spawnGunner(id: string, kart: Model, opts): Model?
	opts = opts or {}
	local att = kart:FindFirstChild(opts.mount or "NpcMountSit", true)
	local mcf = (att and att:IsA("Attachment") and att.WorldCFrame) or kart:GetPivot()
	mcf = mcf * CFrame.Angles(0, math.rad(opts.yaw or 0), 0)
	if opts.down then
		mcf = mcf - Vector3.new(0, opts.down, 0)
	end
	local rig, torso = Mockups.r6Gunner(mcf)
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		end
	end
	if opts.launcher then
		local L = Assets.get(id, opts.launcher)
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
	perish(rig, opts.life or 2.5)
	return rig
end

-- Drop an authored model at a WORLD anchor (e.g. TNT crate / wall behind the kart). Returns the
-- model so the preview can detonate/animate it. Cleaned after `life`.
local function dropModel(id: string, kart: Model, assetPath: string, anchorName: string?, life: number?, dist: number?): Model?
	local m = Assets.get(id, assetPath)
	if not (m and m:IsA("Model")) then
		if m then
			m:Destroy()
		end
		return nil
	end
	scrubModel(m)
	-- "kartfront"/"kartrear": placed `dist` studs toward / away from the CAMERA (= in front of / behind
	-- the kart as the viewer sees it — robust, no dependence on the kart's stacked showroom orientation),
	-- broadside to the camera so the full wall face reads. Other anchors stay plain camera-relative.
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

local function playSound(id: string, _kart: Model, name: string?, vol: number?)
	local soundName = name
	if not soundName then
		local sounds = Assets.getFolder(id, "Sounds")
		local first = sounds and sounds:GetChildren()[1]
		soundName = first and first.Name
	end
	if not soundName then
		return
	end
	local clone = Assets.get(id, "Sounds/" .. soundName)
	if not clone or not clone:IsA("Sound") then
		return
	end
	clone.Volume = vol or 0.85
	clone.Looped = false -- a looped ambience (e.g. BlackHole's Hum) would drone on past the preview
	-- Play 2D (parented to SoundService, NOT a spatial part) so the SFX is audible in the garage no
	-- matter how far the showroom kart / the player's character sits from the camera-listener.
	clone.Parent = SoundService
	clone:Play()
	-- Bound the sound to the preview's effect length AND tag it (perish), so it stops when the preview
	-- ends and the next preview's tag-wipe kills it — instead of playing the full/looped clip out.
	perish(clone, AbilityPreviews.duration(id) + 0.3)
end

-- The kit a co-located ability Preview(kart, kit, ctx) receives: every PreviewKit primitive bound to
-- the kart (call kit.scale(1.9), kit.ring(color), kit.prop{...}, kit.clone{...}), plus:
--   kit.hop(height, dur), kit.anchor(name) -> CFrame, kit.camDir() -> Vector3
--   kit.authored(anchor?, life?) -> bool  -- play ALL the ability's real VFX (sustained) at anchor
--   kit.vfx(name, anchor?, life?) -> bool -- like authored but prefers one named child (falls back to all)
--   kit.sound(name?, vol?)                -- play an authored sound (or the first one)
local function buildKit(id: string, kart: Model, ctx)
	local kit = {}
	for name, fn in pairs(k) do
		if type(fn) == "function" then
			kit[name] = function(...)
				return fn(kart, ...)
			end
		end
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
	kit.anchor = function(name)
		return anchorCF(kart, name)
	end
	kit.authored = function(anchor, life, scale, yoff)
		return playVFX(id, kart, anchor, life, nil, scale, yoff)
	end
	kit.vfx = function(vfxName, anchor, life, scale, yoff)
		return playVFX(id, kart, anchor, life, vfxName, scale, yoff)
	end
	-- play a specific authored VFX at a WORLD cframe (e.g. at a balloon head the moment it pops)
	kit.vfxAt = function(vfxName, worldCF, life, scale)
		return playVFXAt(id, worldCF, vfxName, life, scale)
	end
	-- mount a specific VFX on named kart attachments (e.g. nitro on {"PipeLeft","PipeRight"}). Pass
	-- aimRear=true to fire the emitter out the kart's rear (exhaust) instead of the attachment's face.
	kit.mount = function(vfxName, mounts, life, aimRear)
		return mountVFX(id, kart, vfxName, mounts, life, aimRear)
	end
	-- mount an authored model on a kart attachment (orient = {yaw,pitch,roll,fwd} fixes its facing)
	kit.mountModel = function(assetPath, mountName, life, orient)
		return mountModel(id, kart, assetPath, mountName, life, orient)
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
	kit.sound = function(soundName, vol)
		playSound(id, kart, soundName, vol)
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
	return cam
end

-- Per-ability cinematic camera. Runs alongside the Preview; timings mirror each effect's beats.
local CAMERA: { [string]: (any) -> () } = {
	Jump = function(cam)
		-- Pull back + up + look up so BOTH hops (forward flip, then the sideways barrel-roll) frame;
		-- hold across the pair, ease back at the end (smoothstep both ends, no snap).
		local IN, HOLD, OUT = 0.3, 1.6, 0.35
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
			return CFrame.new(0, 2 * t, 11 * t) * CFrame.Angles(math.rad(7) * t, 0, 0), 0
		end)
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
	BlackHole = function(cam)
		-- Pull BACK + up + look up so the whole singularity and the orbiting mini karts are in frame
		-- (not a creep-in that swallows the shot); hold through the suction, jolt at the collapse, then
		-- ease back out — all in ONE shot (a separate cam.shake would cancel this via the camera token).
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
			return CFrame.new(jolt, 3 * t, 13 * t) * CFrame.Angles(math.rad(8) * t + math.rad(jolt), 0, 0), 3 * t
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
	TNTDrop = function(cam)
		task.delay(2.0, function()
			cam.shake(3, 0.6)
		end) -- the boom (FuseSeconds)
	end,
	CloneCar = function(cam)
		cam.pull(5, 0.5, 1.6)
	end, -- reveal the twins
	BEWARE = function(cam)
		-- The kart shows its REAR (HOLD_FACING yaw 180) and the wall slams up on the camera SIDE (off the
		-- kart's rear). Sit the camera HIGH + back and look DOWN over the wall so we see the wall AND the
		-- kart beyond it (a level shot would let the wall wipe the kart).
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
	BalloonBoost = function(cam)
		-- Frame the kart AND the balloons floating ~8 studs above it: rise + pull back + look up.
		-- Ease IN, hold through the float, then ease back OUT (a plain hold+snap read as a jump cut).
		local IN, HOLD, OUT = 0.55, 2.15, 0.6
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

-- Abilities whose effect is DIRECTIONAL or a dramatic reveal read far better head-on, so the
-- turntable freezes + faces the kart at the camera for these (seconds = effect length). The rest
-- (radial auras, floaty/vertical motion) keep spinning.
-- value = hold seconds, OR { dur, yaw } to freeze at a 3/4 angle (yaw deg off head-on) so an effect
-- behind the kart (BEWARE's wall) swings into view instead of hiding directly behind it.
local HOLD_FACING: { [string]: any } = {
	Jump = 2.3, -- freeze the turntable so both hops (forward flip + sideways roll) read clean
	NitroBoost = 3.3, -- full turbo (3s Turbo sound) + fizzle + camera ease-out
	Rocket = 2.8,
	CloneCar = { dur = 2.6, yaw = 32 }, -- slight angle so the twins are visible; covers the despawn spin
	-- yaw 180 = show the kart's REAR to the camera, so we look BEHIND the kart at the wall towering
	-- beyond it (a head-on kart hid its own wall).
	BEWARE = { dur = 2.6, yaw = 180 },
	TNTDrop = 3.0, -- kart is hidden + bomb is centred, so no angle needed; just the clean-view length
	DiveStomp = 1.6,
	BlackHole = 4.6,
	GiantMode = 2.4,
	MiniMode = 2.2,
	-- Head-on so the beam reads as a straight column from the saucer down onto the kart, and the
	-- lift isn't swung out of frame by the turntable. Covers the camera move (0.5 + 3.3 + 0.6).
	UFO = 4.5,
	-- Freeze the turntable (no auto-spin) + angle 30° so the balloons floating up behind the tail
	-- stay in view. dur matches the camera move (0.55 + 2.15 + 0.6).
	BalloonBoost = { dur = 3.3, yaw = 30 },
}

-- Clip length for abilities that KEEP SPINNING (no HOLD_FACING) but whose effect outruns the short
-- default — the clean-view has to cover the whole thing.
local PREVIEW_DUR: { [string]: number } = {
	DiscoFever = 6, -- the ball drop + a few bars of the boogie
}

-- Roughly how long an ability's preview effect plays — the cinematic clean-view holds for this long
-- before the HUD chrome slides back. HOLD_FACING already encodes the effect length for the timed
-- (directional / dramatic) abilities; the rest use PREVIEW_DUR, else a short default.
local DEFAULT_PREVIEW_DUR = 2.8
function AbilityPreviews.duration(id: string): number
	local h = HOLD_FACING[id]
	if type(h) == "number" then
		return h
	elseif type(h) == "table" then
		return h.dur or DEFAULT_PREVIEW_DUR
	end
	return PREVIEW_DUR[id] or DEFAULT_PREVIEW_DUR
end

function AbilityPreviews.play(id: string, kart: Model?, ctx)
	if not kart then
		return
	end
	ctx = ctx or {}

	-- Clean up the PREVIOUS preview before starting this one: wipe its spawned models/VFX/clones,
	-- snap kart-mutating transforms (scale/fade/tint) back to rest, and reset the kart motion +
	-- camera. Without resetKart, a lingering fade/scale would carry into the next ability (e.g.
	-- Invisibility staying half-faded under GiantMode).
	for _, inst in CollectionService:GetTagged(k.TAG) do
		inst:Destroy()
	end
	k.resetKart(kart)
	k.animStop(ctx.setOffset)
	k.camStop(ctx.cam)

	local color = ctx.color or Color3.fromRGB(120, 170, 255)
	k.highlight(kart, color)

	-- Stop the turntable + face the camera for directional/dramatic abilities.
	local h = HOLD_FACING[id]
	if ctx.hold and h then
		if type(h) == "table" then
			ctx.hold(h.dur, h.yaw)
		else
			ctx.hold(h)
		end
	end

	-- Cinematic camera shot for this ability (runs alongside the Preview).
	if ctx.cam and CAMERA[id] then
		pcall(CAMERA[id], buildCam(ctx))
	end

	-- Every ability owns its effect in a co-located Preview(kart, kit, ctx).
	if ctx.preview then
		local ok, err = pcall(ctx.preview, kart, buildKit(id, kart, ctx), ctx)
		if not ok then
			warn(`[AbilityPreviews] '{id}' Preview errored: {err}`)
		end
		return
	end

	-- Safety net if an ability ever ships without a Preview: just play its real VFX + sound.
	if not playVFX(id, kart, "center", 2.2) then
		k.burst(kart, color, 45)
	end
	playSound(id, kart)
end

return AbilityPreviews
