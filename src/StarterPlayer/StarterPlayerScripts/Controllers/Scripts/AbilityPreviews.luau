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

local function anchorCF(kart: Model, name: string?): CFrame
	local cf, size = kart:GetBoundingBox()
	local pos = cf.Position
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
-- fire its one-shot EmitCount ones, then disable + Debris-clean. Returns true if it placed.
local function emitClone(clone: Instance, cf: CFrame, parentTo: Instance, life: number, scale: number?): boolean
	local holder: Instance? = nil
	if clone:IsA("Attachment") then
		local host = Instance.new("Part")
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
		clone.Parent = workspace
		holder = clone
	else
		clone:Destroy()
		return false
	end
	local maxLife = 0
	local emitters = {}
	for _, d in holder:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			table.insert(emitters, d)
			local n = d:GetAttribute("EmitCount")
			if typeof(n) == "number" and n > 0 then
				d:Emit(n)
			end
			maxLife = math.max(maxLife, d.Lifetime.Max)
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
local function playVFX(id: string, kart: Model, anchorName: string?, life: number?, onlyName: string?, scale: number?): boolean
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
		cf, parentTo = anchorCF(kart, anchorName), workspace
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
		if emitClone(child:Clone(), cf, parentTo, life, scale) then
			played = true
		end
	end
	return played
end

-- Mount a SPECIFIC authored VFX onto named kart attachments (e.g. nitro flames on PipeLeft +
-- PipeRight, exactly like the in-game NitroFlames controller). Parented to the kart so it rides the
-- spin; emits for `life`.
local function mountVFX(id: string, kart: Model, vfxName: string, mounts, life: number?): boolean
	local list = if type(mounts) == "table" then mounts else { mounts }
	local played = false
	for _, mountName in list do
		local att = kart:FindFirstChild(mountName, true)
		if att and att:IsA("Attachment") then
			local clone = Assets.get(id, "VFX/" .. vfxName)
			if clone and emitClone(clone, att.WorldCFrame, kart, life or 2.2) then
				played = true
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
local function dropModel(id: string, kart: Model, assetPath: string, anchorName: string?, life: number?): Model?
	local m = Assets.get(id, assetPath)
	if not (m and m:IsA("Model")) then
		if m then
			m:Destroy()
		end
		return nil
	end
	scrubModel(m)
	-- "kartfront"/"kartrear": placed toward / away from the CAMERA (= in front of / behind the kart as
	-- the viewer sees it — robust, no dependence on the kart's stacked showroom orientation), broadside
	-- to the camera so the full wall face reads. Other anchors stay plain camera-relative.
	local cf
	if anchorName == "kartrear" or anchorName == "kartfront" then
		local center = kart:GetPivot().Position
		local toCam = k.camDir(kart) -- horizontal unit vector toward the camera
		local dir = if anchorName == "kartfront" then toCam else -toCam
		local pos = center + dir * 9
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

local function playSound(id: string, kart: Model, name: string?, vol: number?)
	local body = kart:FindFirstChild("Body", true) or kart.PrimaryPart
	if not body then
		return
	end
	if name then
		Assets.playSound(id, name, body, vol or 0.6)
		return
	end
	local sounds = Assets.getFolder(id, "Sounds")
	if sounds then
		for _, s in sounds:GetChildren() do
			Assets.playSound(id, s.Name, body, vol or 0.6)
			break
		end
	end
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
	kit.authored = function(anchor, life, scale)
		return playVFX(id, kart, anchor, life, nil, scale)
	end
	kit.vfx = function(vfxName, anchor, life, scale)
		return playVFX(id, kart, anchor, life, vfxName, scale)
	end
	-- mount a specific VFX on named kart attachments (e.g. nitro on {"PipeLeft","PipeRight"})
	kit.mount = function(vfxName, mounts, life)
		return mountVFX(id, kart, vfxName, mounts, life)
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
	kit.dropModel = function(assetPath, anchor, life)
		return dropModel(id, kart, assetPath, anchor, life)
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
	NitroBoost = function(cam)
		task.delay(0.18, function()
			cam.kick(2.5, 14, 0.6)
		end) -- dolly-zoom speed punch
	end,
	GiantMode = function(cam)
		task.delay(0.16, function()
			cam.anim(2.0, function(_, el)
				local t = math.min(el / 0.45, 1)
				return CFrame.new(0, 1.5 * t, 7 * t) * CFrame.Angles(math.rad(7) * t, 0, 0), 0
			end)
		end) -- pull back + look up at the giant
	end,
	MiniMode = function(cam)
		task.delay(0.1, function()
			cam.push(5, 0.4, 1.5)
		end) -- zoom into the tiny kart
	end,
	BlackHole = function(cam)
		cam.anim(4.0, function(a)
			return CFrame.new(0, 0, -3 * a), 6 * a
		end) -- slow creep in + lens warp
		task.delay(4.0, function()
			cam.shake(3, 0.6)
		end) -- collapse jolt
	end,
	DiveStomp = function(cam)
		task.delay(0.62, function()
			cam.shake(3, 0.5)
		end) -- the SLAM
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
		cam.pull(3, 0.5, 1.8)
	end, -- back off to take in kart + wall
	BalloonBoost = function(cam)
		task.delay(0.16, function()
			cam.tilt(10, 0.6, 1.6)
		end) -- look up as it floats
	end,
}

-- Abilities whose effect is DIRECTIONAL or a dramatic reveal read far better head-on, so the
-- turntable freezes + faces the kart at the camera for these (seconds = effect length). The rest
-- (radial auras, floaty/vertical motion) keep spinning.
-- value = hold seconds, OR { dur, yaw } to freeze at a 3/4 angle (yaw deg off head-on) so an effect
-- behind the kart (BEWARE's wall) swings into view instead of hiding directly behind it.
local HOLD_FACING: { [string]: any } = {
	NitroBoost = 2.6,
	Rocket = 2.8,
	CloneCar = { dur = 2.2, yaw = 32 }, -- slight angle so the twins behind the kart are visible
	BEWARE = { dur = 2.6, yaw = 55 },
	TNTDrop = 3.0,
	DiveStomp = 1.6,
	BlackHole = 4.6,
	GiantMode = 2.4,
	MiniMode = 2.2,
}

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
