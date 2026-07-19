--!strict
--@title: UFO
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
-- Multi-target lock rides a private UFOTargetIds attr since Targeting holds only one.

local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Targeting = require(script.Parent.Util:WaitForChild("Targeting"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Traps = require(script.Parent.Util:WaitForChild("Traps"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))

local TARGET_ATTR = "UFOTargetIds"

local CONFIG = {
	Cooldown = 26,

	MinStuds = 0,
	MaxStuds = 90,
	MaxTargets = 3,

	Lift = 14, -- studs the beam hauls a victim up. Kept low on purpose; the "clips into the ground on the
	-- way down" was the release free-falling them, now fixed by an eased settle in Effects.Levitate.
	LevitateDuration = 3.0,

	-- One saucer PER nearby enemy (up to MaxTargets). Each drops in from high overhead, tracks its own
	-- target while the beam holds it, then climbs back out.
	MatchScale = 0.6, -- authored saucer is ~50 studs wide; 0.6 fills the sky over a single kart
	SpawnHeight = 42, -- above the activator
	HoverAbove = 24, -- mockup fallback: hover height above its target (authored uses its beam reach)
	MoveAlpha = 0.12, -- tracking lerp toward the target each frame
	SpinRad = math.rad(120), -- rad/s
	VisualLinger = 1.0,

	EntryHeight = 130, -- how far above the hover spot the saucer starts its eased drop-in
	EntryTime = 0.55, -- descent duration
	ExitTime = 0.9, -- ascent + fade-out duration
	-- No enemy in range at cast: the saucer loiters over the caster this long, grabbing the first enemy
	-- to wander into range; if none does, it climbs back up and vanishes.
	HoverWaitDuration = 2.5,
	LoiterHoverBonus = 22, -- extra height while searching, so the beam clearly hangs SHORT of the caster
	PreviewEntryHeight = 34, -- garage preview drop-in height (EntryHeight would start off-frame)

	HullColor = Color3.fromRGB(150, 152, 170),
	DomeColor = Color3.fromRGB(140, 230, 255),
	BeamColor = Color3.fromRGB(120, 255, 170),
	BeamWidth = 3.5,
	BeamTransparency = 0.5,
	SaucerDiameter = 14,
	HoverVolume = 1.5,

	PreviewScale = 0.5, -- the authored saucer is 50 studs wide; half fills the garage frame
	-- Fraction of the authored beams' reach to hover at. Under 1 the beams overshoot THROUGH the kart
	-- (they're fixed-length) — that still reads as a light column, and it keeps the saucer in frame.
	PreviewHoverScale = 0.7,

	-- DRIFT-cast (cast while drifting, like Nitro's drift-nitro): instead of a saucer per kart, ONE
	-- mothership looms high over the pack and beams up EVERYONE in a far wider radius — higher, longer.
	Special = {
		Scale = 1.7, -- ~85 studs across: the big one
		Radius = 150,
		MaxTargets = 8,
		Lift = 26,
		LevitateDuration = 4.5,
		EntryHeight = 240, -- drops in from way up
		EntryTime = 0.95,
		HoverHeight = 55, -- looms this high over its FIXED world anchor (locked — it does NOT follow you)
		FrontOffset = 44, -- solo cast: anchor this far in front of the caster so the drop-in is in view
	},
}

local AUTHORED_SAUCER = "Models/UFO"
local HOVER_SOUND = "Hovering"

-- Hovering plays FROM the abducted kart (parented to its body, so it's spatial and follows the lift).
-- Managed here rather than via Assets.playSound: that helper holds the Sound for the CLIP's length
-- (18s+), which would leave it droning long after the kart is set back down.
local function playHover(body: BasePart, life: number, volume: number, skinId: string?): Sound?
	local clone = Assets.get("UFO", "Sounds/" .. HOVER_SOUND, skinId)
	if not (clone and clone:IsA("Sound")) then return nil end
	local sound = clone :: Sound
	sound.Volume = volume
	sound.Parent = body
	sound:Play()
	task.delay(life, function()
		if not sound.Parent then return end
		TweenService:Create(sound, TweenInfo.new(0.4), { Volume = 0 }):Play()
		Debris:AddItem(sound, 0.5)
	end)
	return sound
end

local function serializeIds(ids: { number }): string
	local parts = {}
	for _, id in ids do
		table.insert(parts, tostring(id))
	end
	return table.concat(parts, ",")
end

local function readTargetKarts(activator: Model): { Model }
	local raw = activator:GetAttribute(TARGET_ATTR)
	local karts: { Model } = {}
	if typeof(raw) ~= "string" or raw == "" then return karts end
	for _, s in string.split(raw, ",") do
		local id = tonumber(s)
		if id then
			local kart = Karts.findByOwner(id)
			if kart then table.insert(karts, kart) end
		end
	end
	return karts
end

local function newPart(name: string, size: Vector3, color: Color3, transparency: number): BasePart
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.Color = color
	p.Material = Enum.Material.Neon
	p.Transparency = transparency
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	Traps.tagAsKartProbe(p) -- so kart wall-sweeps don't treat it as a wall
	return p
end

local function buildSaucer(): (Model, BasePart)
	local model = Instance.new("Model")
	model.Name = "UFO_Mockup"

	local d = CONFIG.SaucerDiameter
	local hull = newPart("Hull", Vector3.new(1.4, d, d), CONFIG.HullColor, 0.1)
	hull.Shape = Enum.PartType.Cylinder
	hull.Parent = model
	model.PrimaryPart = hull

	local dome = newPart("Dome", Vector3.new(d * 0.5, d * 0.5, d * 0.5), CONFIG.DomeColor, 0.35)
	dome.Shape = Enum.PartType.Ball
	dome.Parent = model

	local light = Instance.new("PointLight")
	light.Color = CONFIG.BeamColor
	light.Range = 30
	light.Brightness = 3
	light.Parent = hull

	return model, hull
end

-- The authored saucer: real mesh hull, its own tractor Beams, and its own particle emitters (all
-- ship Enabled). Nil when the asset is missing so callers fall back to the mockup above.
local function loadAuthoredSaucer(scale: number, skinId: string?): Model?
	local model = Assets.get("UFO", AUTHORED_SAUCER, skinId)
	if not (model and model:IsA("Model") and (model :: Model).PrimaryPart) then
		if model then model:Destroy() end
		return nil
	end
	local saucer = model :: Model
	saucer:ScaleTo(scale)
	for _, d in saucer:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true -- the emitter hosts are authored unanchored; they'd drop out of the hull
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.CastShadow = false
			Traps.tagAsKartProbe(d)
		end
	end
	return saucer
end

-- How far the authored beams hang below the pivot. They're fixed-length and point straight DOWN, so
-- the hover height must match their reach or the beam stops in mid-air short of the kart.
local function beamReach(model: Model): number
	local pivotY = model:GetPivot().Position.Y
	local lowest = pivotY
	for _, d in model:GetDescendants() do
		if d:IsA("Beam") then
			local a0, a1 = d.Attachment0, d.Attachment1
			if a0 then lowest = math.min(lowest, a0.WorldPosition.Y) end
			if a1 then lowest = math.min(lowest, a1.WorldPosition.Y) end
		end
	end
	return pivotY - lowest
end

-- `upright` for the authored mesh saucer; the mockup's hull is a Cylinder built on its side, so it
-- needs the 90° roll.
local function poseSaucer(model: Model, pos: Vector3, spin: number, upright: boolean?)
	local base = CFrame.new(pos) * CFrame.Angles(0, spin, 0)
	model:PivotTo(if upright then base else base * CFrame.Angles(0, 0, math.rad(90)))
	local dome = model:FindFirstChild("Dome") :: BasePart?
	if dome then
		dome.CFrame = base * CFrame.new(0, CONFIG.SaucerDiameter * 0.18, 0)
	end
end

local function easeOutBack(t: number): number
	local c1, c3 = 1.70158, 2.70158
	local u = t - 1
	return 1 + c3 * u * u * u + c1 * u * u
end

-- Fade the whole saucer out (LocalTransparencyModifier leaves the authored transparencies intact so a
-- pooled/re-shown model still looks right) and cut its emitters/lights/beams past the halfway point.
local function setSaucerFade(model: Instance, alpha: number)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") or d:IsA("Decal") or d:IsA("Texture") then
			(d :: any).LocalTransparencyModifier = alpha
		elseif d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Trail") or d:IsA("Light") then
			(d :: any).Enabled = alpha < 0.5
		end
	end
end

-- One self-contained saucer with its own lifecycle: eased drop-in from high overhead, track its point,
-- then climb back up and fade. `centerGetter()` returns the world point to hover over (a live target)
-- or nil; while nil the saucer loiters over `loiterGetter()` (the caster) and hangs its beam short.
-- Engages for `engageSeconds` once a point appears; if none appears within `waitSeconds`, it leaves.
-- Its instances live in a private sub-scope so one saucer finishing never tears down its siblings.
local function runSaucer(
	parent: Scope.Scope,
	skinId: string?,
	centerGetter: () -> Vector3?,
	loiterGetter: () -> Vector3,
	engageSeconds: number,
	waitSeconds: number
)
	local scope = Scope.new()
	parent:Add(function()
		scope:Clean()
	end)

	local authored = loadAuthoredSaucer(CONFIG.MatchScale, skinId)
	local saucer: Model = authored or (buildSaucer())
	saucer.Parent = MatchScene.localVfxParent()
	scope:Add(saucer)

	local hover = if authored then beamReach(saucer) else CONFIG.HoverAbove

	-- The mockup has no beams of its own — give it the procedural beam + ring the original used.
	local beam: BasePart? = nil
	local ring: BasePart? = nil
	if not authored then
		beam = newPart("Beam", Vector3.new(CONFIG.BeamWidth, CONFIG.BeamWidth, 1), CONFIG.BeamColor, CONFIG.BeamTransparency)
		beam.Parent = MatchScene.localVfxParent()
		scope:Add(beam)
		ring = newPart("Ring", Vector3.new(0.4, CONFIG.BeamWidth * 2.4, CONFIG.BeamWidth * 2.4), CONFIG.BeamColor, 0.3)
		ring.Shape = Enum.PartType.Cylinder
		ring.Parent = MatchScene.localVfxParent()
		scope:Add(ring)
	end

	local firstCenter = centerGetter() or loiterGetter()
	local pos = firstCenter + Vector3.new(0, hover + CONFIG.EntryHeight, 0)
	local spin = 0
	local t0 = os.clock()
	local engagedAt: number? = nil
	local exitStart: number? = nil

	-- Arrival flash once the drop-in lands.
	task.delay(CONFIG.EntryTime, function()
		if scope.dead then return end
		VFX.burstSphere(pos, CONFIG.BeamColor, 2, 10, 0.5)
	end)

	scope:Connect(RunService.Heartbeat, function(dt: number)
		if not saucer.Parent then
			scope:Clean()
			return
		end
		local now = os.clock()
		local el = now - t0
		spin += CONFIG.SpinRad * dt

		local center = centerGetter()
		if center and not engagedAt then
			engagedAt = now
		end
		if not exitStart then
			if engagedAt then
				if now - engagedAt >= engageSeconds then exitStart = now end
			elseif el >= waitSeconds then
				exitStart = now -- loitered the full wait, nobody came
			end
		end

		local searching = center == nil
		local aim = center or loiterGetter()
		local hoverH = hover + (if searching then CONFIG.LoiterHoverBonus else 0)
		local landed = aim + Vector3.new(0, hoverH, 0)

		if exitStart then
			local a = math.clamp((now - (exitStart :: number)) / CONFIG.ExitTime, 0, 1)
			pos = pos:Lerp(landed + Vector3.new(0, CONFIG.EntryHeight, 0), 0.12)
			setSaucerFade(saucer, a)
			if beam then beam.Transparency = CONFIG.BeamTransparency + (1 - CONFIG.BeamTransparency) * a end
			if ring then ring.Transparency = 0.3 + 0.7 * a end
			if a >= 1 then
				scope:Clean()
				return
			end
		elseif el < CONFIG.EntryTime then
			local a = easeOutBack(math.clamp(el / CONFIG.EntryTime, 0, 1))
			pos = (landed + Vector3.new(0, CONFIG.EntryHeight, 0)):Lerp(landed, a)
		else
			pos = pos:Lerp(landed, CONFIG.MoveAlpha)
		end

		poseSaucer(saucer, pos, spin, authored ~= nil)

		if beam and ring then
			if center then
				local len = math.max(0.2, (pos - center).Magnitude)
				beam.Size = Vector3.new(CONFIG.BeamWidth, CONFIG.BeamWidth, len)
				beam.CFrame = CFrame.lookAt((pos + center) * 0.5, center)
				ring.CFrame = CFrame.new(center) * CFrame.Angles(0, 0, math.rad(90))
				if not exitStart then
					beam.Transparency = CONFIG.BeamTransparency
					ring.Transparency = 0.3
				end
			else
				beam.Transparency = 1
				ring.Transparency = 1
			end
		end
	end)
end

-- DRIFT-cast payload: ONE oversized mothership that drops from the sky onto a FIXED world anchor
-- (captured at cast — the hull does NOT follow the caster), holds there while its tractor beams haul in
-- every abducted kart at once, then climbs back out and fades. The beams track each moving victim; the
-- ship stays world-locked. Procedural beams because the authored saucer's own beams only point down.
local function runMothership(
	parent: Scope.Scope,
	skinId: string?,
	anchor: Vector3,
	targetKarts: { Model }
)
	local scope = Scope.new()
	parent:Add(function()
		scope:Clean()
	end)
	local sp = CONFIG.Special

	local authored = loadAuthoredSaucer(sp.Scale, skinId)
	local saucer: Model = authored or (buildSaucer())
	saucer.Parent = MatchScene.localVfxParent()
	scope:Add(saucer)

	local beams: { BasePart } = {}
	local rings: { BasePart } = {}
	for i = 1, #targetKarts do
		local beam = newPart("MBeam" .. i, Vector3.new(CONFIG.BeamWidth, CONFIG.BeamWidth, 1), CONFIG.BeamColor, CONFIG.BeamTransparency)
		beam.Parent = MatchScene.localVfxParent()
		scope:Add(beam)
		beams[i] = beam
		local ring = newPart("MRing" .. i, Vector3.new(0.4, CONFIG.BeamWidth * 2.4, CONFIG.BeamWidth * 2.4), CONFIG.BeamColor, 0.3)
		ring.Shape = Enum.PartType.Cylinder
		ring.Parent = MatchScene.localVfxParent()
		scope:Add(ring)
		rings[i] = ring
	end

	-- World-locked hover point: constant for the whole cast, so the ship holds its spot in the world.
	local landed = anchor + Vector3.new(0, sp.HoverHeight, 0)
	local pos = landed + Vector3.new(0, sp.EntryHeight, 0)
	local spin = 0
	local t0 = os.clock()
	local exitStart: number? = nil

	task.delay(sp.EntryTime, function()
		if not scope.dead then
			VFX.burstSphere(landed, CONFIG.BeamColor, 3, 16, 0.7)
		end
	end)

	scope:Connect(RunService.Heartbeat, function(dt: number)
		if not saucer.Parent then
			scope:Clean()
			return
		end
		local now = os.clock()
		local el = now - t0
		spin += CONFIG.SpinRad * 0.7 * dt -- the big hull turns slower

		if not exitStart and el >= sp.EntryTime + sp.LevitateDuration then
			exitStart = now
		end

		local fade = 0
		if exitStart then
			fade = math.clamp((now - (exitStart :: number)) / CONFIG.ExitTime, 0, 1)
			pos = pos:Lerp(landed + Vector3.new(0, sp.EntryHeight, 0), 0.1)
			setSaucerFade(saucer, fade)
			if fade >= 1 then
				scope:Clean()
				return
			end
		elseif el < sp.EntryTime then
			local a = easeOutBack(math.clamp(el / sp.EntryTime, 0, 1))
			pos = (landed + Vector3.new(0, sp.EntryHeight, 0)):Lerp(landed, a)
		else
			pos = landed -- world-locked hold: the hull stays put, it does NOT drift toward the player
		end
		poseSaucer(saucer, pos, spin, authored ~= nil)

		for i, kart in targetKarts do
			local beam, ring = beams[i], rings[i]
			if not (beam and ring) then continue end
			local tp = if kart.Parent and Karts.getBody(kart) then Karts.getPos(kart) else nil
			if tp then
				local len = math.max(0.2, (pos - tp).Magnitude)
				beam.Size = Vector3.new(CONFIG.BeamWidth, CONFIG.BeamWidth, len)
				beam.CFrame = CFrame.lookAt((pos + tp) * 0.5, tp)
				beam.Transparency = CONFIG.BeamTransparency + (1 - CONFIG.BeamTransparency) * fade
				ring.CFrame = CFrame.new(tp) * CFrame.Angles(0, 0, math.rad(90))
				ring.Transparency = 0.3 + 0.7 * fade
			else
				beam.Transparency = 1
				ring.Transparency = 1
			end
		end
	end)
end

return {
	Id = "UFO",
	Name = "UFO",
	Icon = "🛸",
	Image = "rbxassetid://132361134055236",
	Description = "Call down a saucer that beams up nearby enemies — they float helpless with no traction for a few seconds. Cast while drifting for a MOTHERSHIP that abducts the whole pack.",
	Cooldown = CONFIG.Cooldown,
	Config = CONFIG,

	-- Castable even with nobody near: the lock may come back empty, and a target-less cast summons a
	-- single loitering saucer (see OnActivated). We still stamp whatever IS in range so each of them
	-- gets its own saucer.
	CanActivate = function(ownerId: number): (boolean, string?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return false, "no-kart" end

		local targets = Targeting.findAll(activator, {
			abilityId = "UFO",
			minStuds = CONFIG.MinStuds,
			maxStuds = CONFIG.MaxStuds,
			allyFilter = "enemy",
			requireLineOfSight = false,
			limit = CONFIG.MaxTargets,
		})

		local ids: { number } = {}
		for _, t in targets do
			local id = t.kart:GetAttribute("OwnerUserId")
			if typeof(id) == "number" then table.insert(ids, id) end
		end

		activator:SetAttribute(TARGET_ATTR, serializeIds(ids)) -- "" when nobody is near
		return true
	end,

	OnServerActivated = function(ownerId: number, ctx: any)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end

		-- DRIFT-cast (exactly like Nitro's drift-nitro): mothership — beam up the whole pack in a far
		-- wider radius, lifted higher and longer. Gated on the authoritative replicated `Drifting`
		-- attribute (OR the act.drift snapshot as backup). Scanned fresh here, not from the lock.
		local drifting = activator:GetAttribute("Drifting") == true
			or (ctx ~= nil and ctx.act ~= nil and ctx.act.drift == true)
		if drifting then
			local sp = CONFIG.Special
			local found = Targeting.findAll(activator, {
				abilityId = "UFO",
				minStuds = CONFIG.MinStuds,
				maxStuds = sp.Radius,
				allyFilter = "enemy",
				requireLineOfSight = false,
				limit = sp.MaxTargets,
			})
			for _, t in found do
				Effects.levitate(t.kart, sp.Lift, sp.LevitateDuration)
			end
			return
		end

		local locked = readTargetKarts(activator)
		if #locked > 0 then
			for _, kart in locked do
				Effects.levitate(kart, CONFIG.Lift, CONFIG.LevitateDuration)
			end
			return
		end

		-- Nobody was in range at cast: the loitering saucer grabs the first enemy that wanders into
		-- range within the wait window. Poll on the server so the levitate stays authoritative.
		task.spawn(function()
			local deadline = os.clock() + CONFIG.HoverWaitDuration
			while os.clock() < deadline do
				if not activator.Parent then return end
				local found = Targeting.findAll(activator, {
					abilityId = "UFO",
					minStuds = CONFIG.MinStuds,
					maxStuds = CONFIG.MaxStuds,
					allyFilter = "enemy",
					requireLineOfSight = false,
					limit = CONFIG.MaxTargets,
				})
				if #found > 0 then
					for _, t in found do
						Effects.levitate(t.kart, CONFIG.Lift, CONFIG.LevitateDuration)
					end
					return
				end
				task.wait(0.15)
			end
		end)
	end,

	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?, ctx: any)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local actBody = Karts.getBody(activator)
		if not actBody then return end
		local skinId = Karts.getSkin(activator, "UFO")

		local scope = Scope.new()
		local function casterPos(): Vector3
			return Karts.getPos(activator) or actBody.Position
		end

		-- DRIFT-cast: the mothership. Triggered off the replicated `Drifting` attribute (what Nitro's
		-- drift-nitro / Rocket's rapid-fire use — set every frame from state.drift by OwnKartView, so it's
		-- reliable and stays true through the whole slide) OR the press-frame act.drift snapshot as a
		-- backup. ONE giant saucer drops onto a FIXED anchor and beams the whole pack at once.
		local drifting = activator:GetAttribute("Drifting") == true
			or (ctx ~= nil and ctx.act ~= nil and ctx.act.drift == true)
		if RunService:IsStudio() then
			print(string.format("[UFO] cast — Drifting attr=%s act.drift=%s -> mothership=%s",
				tostring(activator:GetAttribute("Drifting")),
				tostring(ctx and ctx.act and ctx.act.drift),
				tostring(drifting)))
		end
		if drifting then
			local sp = CONFIG.Special
			local found = Targeting.findAll(activator, {
				abilityId = "UFO",
				minStuds = CONFIG.MinStuds,
				maxStuds = sp.Radius,
				allyFilter = "enemy",
				requireLineOfSight = false,
				limit = sp.MaxTargets,
			})
			local targetKarts: { Model } = {}
			for _, t in found do
				table.insert(targetKarts, t.kart)
				playHover(t.body, sp.LevitateDuration + CONFIG.VisualLinger, CONFIG.HoverVolume, skinId)
			end
			playHover(actBody, sp.EntryTime + sp.LevitateDuration + CONFIG.VisualLinger, CONFIG.HoverVolume, skinId)

			-- FIXED world anchor, detached from the caster: over the pack's centroid if there is one,
			-- else a point in FRONT of the caster so the drop-in is squarely in view (kart forward is
			-- -Body.RightVector in this game, not LookVector).
			local anchor: Vector3
			if #targetKarts > 0 then
				local sum = Vector3.zero
				for _, kart in targetKarts do
					sum += Karts.getPos(kart) or casterPos()
				end
				anchor = sum / #targetKarts
			else
				local cf = Karts.getCFrame(activator) or actBody.CFrame
				local fwd = Vector3.new(-cf.RightVector.X, 0, -cf.RightVector.Z)
				fwd = if fwd.Magnitude > 1e-3 then fwd.Unit else Vector3.new(0, 0, 1)
				anchor = casterPos() + fwd * sp.FrontOffset
			end
			runMothership(scope, skinId, anchor, targetKarts)
			scope:CleanAfter(sp.EntryTime + sp.LevitateDuration + CONFIG.ExitTime + CONFIG.VisualLinger + 0.5)
			return
		end

		local targets: { Model } = {}
		for _, kart in readTargetKarts(activator) do
			if Karts.getBody(kart) then table.insert(targets, kart) end
		end

		if #targets > 0 then
			-- One saucer per enemy in range: each drops in over its own target and beams it.
			for _, kart in targets do
				local body = Karts.getBody(kart)
				if body then
					playHover(body, CONFIG.LevitateDuration + CONFIG.VisualLinger, CONFIG.HoverVolume, skinId)
				end
				local castPos = Karts.getPos(kart) or (body and body.Position) or casterPos()
				local function live(): Vector3?
					return if kart.Parent and Karts.getBody(kart) then Karts.getPos(kart) else nil
				end
				runSaucer(scope, skinId, live, function()
					return castPos
				end, CONFIG.LevitateDuration, 0)
			end
			scope:CleanAfter(CONFIG.EntryTime + CONFIG.LevitateDuration + CONFIG.ExitTime + CONFIG.VisualLinger + 0.5)
		else
			-- Nobody near: one saucer drops in over the caster and loiters, locking onto the first enemy
			-- to enter range; if none does, it climbs back out and vanishes.
			playHover(actBody, CONFIG.HoverWaitDuration + CONFIG.LevitateDuration + CONFIG.VisualLinger, CONFIG.HoverVolume, skinId)
			local locked: Model? = nil
			local function scan(): Vector3?
				if locked and locked.Parent and Karts.getBody(locked) then
					return Karts.getPos(locked)
				end
				locked = nil
				local found = Targeting.findAll(activator, {
					abilityId = "UFO",
					minStuds = CONFIG.MinStuds,
					maxStuds = CONFIG.MaxStuds,
					allyFilter = "enemy",
					requireLineOfSight = false,
					limit = 1,
				})
				local t = found[1]
				if t then
					locked = t.kart
					return Karts.getPos(t.kart)
				end
				return nil
			end
			runSaucer(scope, skinId, scan, casterPos, CONFIG.LevitateDuration, CONFIG.HoverWaitDuration)
			scope:CleanAfter(CONFIG.EntryTime + CONFIG.HoverWaitDuration + CONFIG.LevitateDuration + CONFIG.ExitTime + CONFIG.VisualLinger + 0.5)
		end
	end,

	-- Garage preview: the AUTHORED saucer, spinning over the kart and beaming it up with its own
	-- tractor beams + emitters. It holds a FIXED world spot so the kart visibly rises INTO the beam.
	Preview = function(kart, kit, _ctx)
		local body = Karts.getBody(kart)
		if not body then return end

		local PREVIEW_LIFE = 4.5
		local RISE, FALL = 0.6, 0.7
		local LIFT = CONFIG.Lift * 0.5

		local scope = Scope.new()
		local skinId = Karts.getSkin(kart, "UFO")
		local authored = loadAuthoredSaucer(CONFIG.PreviewScale, skinId)
		local saucer: Model = authored or buildSaucer()

		-- Hover off the authored beams' reach; the mockup has no beams of its own, so it keeps the
		-- procedural beam + ring.
		local hover, beam, ring
		if authored then
			hover = beamReach(saucer) * CONFIG.PreviewHoverScale
		else
			hover = CONFIG.HoverAbove
			beam = newPart("Beam", Vector3.new(CONFIG.BeamWidth, CONFIG.BeamWidth, 1), CONFIG.BeamColor, CONFIG.BeamTransparency)
			beam.Parent = MatchScene.localVfxParent()
			ring = newPart("Ring", Vector3.new(0.4, CONFIG.BeamWidth * 2.4, CONFIG.BeamWidth * 2.4), CONFIG.BeamColor, 0.3)
			ring.Shape = Enum.PartType.Cylinder
			ring.Parent = MatchScene.localVfxParent()
			scope:Add(beam)
			scope:Add(ring)
			CollectionService:AddTag(beam, "AbilityPreviewFX")
			CollectionService:AddTag(ring, "AbilityPreviewFX")
			VFX.burstSphere(body.Position + Vector3.new(0, hover, 0), CONFIG.BeamColor, 2, 10, 0.5)
		end
		saucer.Parent = MatchScene.localVfxParent()
		scope:Add(saucer)
		CollectionService:AddTag(saucer, "AbilityPreviewFX") -- PreviewKit.TAG: wiped on the next preview

		-- Captured once: the saucer parks above the kart's REST spot, so the lift closes the gap.
		local ufoPos = body.Position + Vector3.new(0, hover, 0)
		local spin = 0
		local t0 = os.clock()
		local hoverSound = playHover(body, PREVIEW_LIFE, CONFIG.HoverVolume, skinId)
		if hoverSound then
			-- Still parented to the kart (so it rides the lift), but full-volume well past wherever the
			-- garage camera sits — the preview must always be audible, however far out the showroom is.
			hoverSound.RollOffMinDistance = 250
		end

		scope:Connect(RunService.Heartbeat, function(dt: number)
			if not (saucer.Parent and body.Parent) then
				scope:Clean() -- the next preview's tag-wipe took our parts
				return
			end
			spin += CONFIG.SpinRad * dt
			-- Eased drop-in from PreviewEntryHeight above the park spot, settling with a slight overshoot.
			local a = easeOutBack(math.clamp((os.clock() - t0) / CONFIG.EntryTime, 0, 1))
			local posNow = ufoPos + Vector3.new(0, CONFIG.PreviewEntryHeight * (1 - a), 0)
			poseSaucer(saucer, posNow, spin, authored ~= nil)
			if not (beam and ring) then return end
			local c = body.Position
			local len = math.max(0.2, (posNow - c).Magnitude)
			beam.Size = Vector3.new(CONFIG.BeamWidth, CONFIG.BeamWidth, len)
			beam.CFrame = CFrame.lookAt((posNow + c) * 0.5, c)
			ring.CFrame = CFrame.new(c) * CFrame.Angles(0, 0, math.rad(90))
		end)

		-- Abduction: rise into the beam, hang there helpless (bob + slow yaw + sway), then set down.
		kit.anim(PREVIEW_LIFE, function(_, el)
			local t
			if el < RISE then
				t = el / RISE
			elseif el < PREVIEW_LIFE - FALL then
				t = 1
			else
				t = math.max(0, 1 - (el - (PREVIEW_LIFE - FALL)) / FALL)
			end
			t = t * t * (3 - 2 * t)
			local bob = math.sin(el * 4) * 0.6 * t
			return CFrame.new(0, LIFT * t + bob, 0)
				* CFrame.Angles(0, math.rad(45) * el * t, math.rad(7) * math.sin(el * 3) * t)
		end)

		scope:CleanAfter(PREVIEW_LIFE)
	end,
}
