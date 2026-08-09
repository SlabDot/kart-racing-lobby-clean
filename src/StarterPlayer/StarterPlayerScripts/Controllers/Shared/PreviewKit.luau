--!nonstrict
--@title: PreviewKit
--[[@description:
	Client preview primitives for the Garage ability previews (used by AbilityPreviews). Reuses
	Abilities.Util.VFX where possible. Everything self-cleans and is safe on the SPINNING showroom
	kart: scale / transparency / colour / child-parts survive the turntable PivotTo; loose props +
	particles spawn in world space; a vertical hop routes through ctx.setOffset (the garage's spin
	applies it). "Target" abilities fire toward the camera (camDir) since there's no real target.
]]

local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local VFX = require(ReplicatedStorage.Scripts.Abilities.Util.VFX)
local HandProp = require(ReplicatedStorage.Scripts.Abilities.Util.HandProp)
local DriverActionConfig = require(ReplicatedStorage.Config.DriverActionConfig)
local DriverActionTrack = require(ReplicatedStorage.Scripts.DriverActionTrack)
-- The SAME original-scale store the real Mini/Giant casts use, so a preview and a cast can never
-- disagree about what full size is (see Abilities.Util.Scale).
local Scale = require(ReplicatedStorage.Scripts.Abilities.Util.Scale)

local CollectionService = game:GetService("CollectionService")

-- Everything a preview spawns is tagged so the next preview can wipe it instantly (see
-- AbilityPreviews.play), and auto-destroys after its own lifetime.
local PREVIEW_TAG = "AbilityPreviewFX"
local function perish(inst: Instance, after: number)
	CollectionService:AddTag(inst, PREVIEW_TAG)
	task.delay(after, function()
		if inst.Parent then
			inst:Destroy()
		end
	end)
end

local DECAL_FADE_ATTR = "Preview_DecalOrig"

local PreviewKit = {}
PreviewKit.TAG = PREVIEW_TAG

-- PREVIEW SESSIONS ----------------------------------------------------------------------------
-- Anything a preview schedules past the current frame belongs to a session. Starting the next preview
-- (or closing the garage) ends the session, which drops its per-frame loops and effect delays instead
-- of letting them animate, burst or re-frame the camera on top of their successor.
--
-- Cleanup delays (perish) are deliberately NOT session-bound: destroying a leftover is always correct,
-- and skipping it would leak the instance for good.
PreviewKit._session = 0
local sessionConns: { RBXScriptConnection } = {}

function PreviewKit.session(): number
	return PreviewKit._session
end

-- Hand a per-frame loop to the current session. Returns the connection so callers can still end it
-- early on their own terms.
function PreviewKit.track(conn: RBXScriptConnection): RBXScriptConnection
	table.insert(sessionConns, conn)
	return conn
end

-- task.delay that goes inert if a newer preview started while it was waiting.
function PreviewKit.after(t: number, fn: () -> ())
	local s = PreviewKit._session
	task.delay(t, function()
		if PreviewKit._session == s then
			fn()
		end
	end)
end

-- Callers own the instance wipe (the tag sweep) separately; this only stops the writers.
function PreviewKit.endSession()
	PreviewKit._session += 1
	for _, c in sessionConns do
		if c.Connected then
			c:Disconnect()
		end
	end
	table.clear(sessionConns)
end

-- All world-space preview VFX collect under Workspace.AbilityPreviewFX (per-move subfolders for
-- authored effects) instead of scattering loose in the workspace root, so a preview's spawns are
-- easy to find/inspect. The folder itself persists (untagged); its children are tagged + self-clean.
local function fxParent(name: string?): Instance
	local root = Workspace:FindFirstChild("AbilityPreviewFX")
	if not root then
		root = Instance.new("Folder")
		root.Name = "AbilityPreviewFX"
		root.Parent = Workspace
	end
	if name and #name > 0 then
		local sub = root:FindFirstChild(name)
		if not sub then
			sub = Instance.new("Folder")
			sub.Name = name
			sub.Parent = root
		end
		return sub
	end
	return root
end
PreviewKit.fxParent = fxParent

local function info(kart: Model): (Vector3, Vector3)
	local cf, size = kart:GetBoundingBox()
	return cf.Position, size
end

-- Horizontal direction from the kart toward the camera (for projectiles/beams).
function PreviewKit.camDir(kart: Model): Vector3
	local cam = Workspace.CurrentCamera
	local pos = info(kart)
	if not cam then
		return Vector3.zAxis
	end
	local d = cam.CFrame.Position - pos
	d = Vector3.new(d.X, 0, d.Z)
	return if d.Magnitude < 0.1 then Vector3.zAxis else d.Unit
end

-- The garage driver rig is parented ALONGSIDE the kart (see GarageDriver), so a kart-only descendant
-- walk misses it and previews that hide, shrink or duplicate the kart leave the avatar behind.
local function driverOf(kart: Model): Model?
	local holder = kart.Parent
	local d = holder and holder:FindFirstChild("_GarageDriver")
	return if d and d:IsA("Model") then d :: Model else nil
end
PreviewKit.driver = driverOf

-- The rider is its OWN model with its own rest scale — only the MULTIPLIER is shared with the kart.
-- Handing it the kart's absolute scale shrank the avatar to 12% on the Skate (baked scale 0.12,
-- parts already at final size) and grew it 21% on the Truck (1.211), while every 1.0 template hid
-- the bug. `mult` is 1 at rest, so this is also the reset.
local function scaleDriver(driver: Model?, mult: number)
	if not (driver and driver.Parent) then
		return
	end
	driver:ScaleTo(Scale.captureOriginal(driver, Scale.ORIG_ATTR) * mult)
end

-- Park a prop in the garage driver's throwing hand for `dur` (SlimeThrow/TNTDrop windups).
function PreviewKit.handProp(kart: Model, prop: PVInstance, dur: number, offset: CFrame?): boolean
	local d = driverOf(kart)
	if not d then
		prop:Destroy()
		return false
	end
	CollectionService:AddTag(prop, PREVIEW_TAG)
	HandProp.hold(d, prop, dur, offset, HandProp.handFor(kart))
	return true
end

-- Play a DriverActionConfig arm overlay on the garage driver rig. Showroom clones keep their
-- template name (= kartId), so the grip-style lookup matches the real kart; unknown names fall
-- back to the default grip clip. DriverActionTrack owns the freeze-until-release semantics;
-- `releaseAfter` (seconds from play) triggers the throw, mirroring the in-race play()/release()
-- split. resetKart stops a still-running/held clip.
local driverCtrl: DriverActionTrack.Control? = nil
-- The held overlay a showpiece owns, if any (see driverActionHold).
local driverHeld: any = nil

-- Load the action's clips onto the garage rig, retiring whatever overlay was running. Returns nil if
-- this kart/action has no authored clip for the rig's grip style; the second return is the arm-only
-- hold clip, nil where that style has none.
local function loadDriverTrack(kart: Model, action: string): (AnimationTrack?, AnimationTrack?)
	local d = driverOf(kart)
	local hum = d and d:FindFirstChildOfClass("Humanoid")
	local animator = hum and hum:FindFirstChildOfClass("Animator")
	local id = DriverActionConfig.animIdFor(kart.Name, action)
	if not (animator and id) then
		return nil, nil
	end
	if driverCtrl then
		driverCtrl.stop(0)
	end
	local track = DriverActionTrack.load(animator :: Animator, id)
	if track then
		track.Priority = Enum.AnimationPriority.Action4
	end
	local holdId = DriverActionConfig.holdClipIdFor(kart.Name, action)
	local hold = if holdId then DriverActionTrack.load(animator :: Animator, holdId) else nil
	return track, hold
end

function PreviewKit.driverAction(kart: Model, action: string, releaseAfter: number?)
	local track, hold = loadDriverTrack(kart, action)
	if not track then
		return
	end
	local ctrl = DriverActionTrack.start(track, action, 0.1, DriverActionConfig.gripStyleFor(kart.Name), hold)
	driverCtrl = ctrl
	driverHeld = nil
	if releaseAfter then
		task.delay(releaseAfter, function()
			if driverCtrl == ctrl then
				ctrl.release()
			end
		end)
	end
end

-- Showpiece variant: the same frozen hold with no release scheduled, so the driver keeps the prop up
-- for as long as the piece is on the podium. Idempotent for the same action — a refresh rebuilds the
-- showpiece, and a plain restart would re-play the raise every time the panel repaints.
-- Returns a token for driverActionStop; nil if this kart/action has no authored clip.
function PreviewKit.driverActionHold(kart: Model, action: string): any?
	-- Keep the RUNNING clip when the action is unchanged (a repaint, or stepping between two abilities
	-- that share an overlay, must not re-play the raise) — but always mint a FRESH token. Handing back
	-- the same table let the outgoing showpiece's watcher, which fires a frame after the incoming one
	-- builds, match on it and stop the clip its replacement had just claimed.
	if driverHeld and driverHeld.action == action and driverCtrl then
		driverHeld = { action = action, ctrl = driverCtrl }
		return driverHeld
	end
	local track, hold = loadDriverTrack(kart, action)
	if not track then
		return nil
	end
	local ctrl = DriverActionTrack.start(track, action, 0.1, DriverActionConfig.gripStyleFor(kart.Name), hold)
	driverCtrl = ctrl
	driverHeld = { action = action, ctrl = ctrl }
	return driverHeld
end

-- Stop a held overlay, but only if it is still the current one: clearShowpiece destroys the outgoing
-- piece BEFORE the incoming one builds, so the outgoing watcher fires a frame late and would
-- otherwise cancel the clip its replacement just started.
function PreviewKit.driverActionStop(token: any?)
	if not token or driverHeld ~= token then
		return
	end
	if driverCtrl == token.ctrl then
		token.ctrl.stop(0.12)
		driverCtrl = nil
	end
	driverHeld = nil
end

-- Kart-mutating transforms (scale/fade/tint) that hold then self-restore. They edit the kart in
-- place (not a tagged spawn), so the tag-wipe in AbilityPreviews.play can't clear them — each
-- registers a reset here so a NEW preview snaps the kart back to rest (true scale / opaque / original
-- tint) instead of leaving e.g. Invisibility's fade lingering under GiantMode's scale.
local activeXforms: { { kart: Model, reset: () -> () } } = {}

local function registerXform(kart: Model, reset: () -> ())
	table.insert(activeXforms, { kart = kart, reset = reset })
end

-- Cancel + snap `kart`'s running preview transforms back to rest. Scoped to one kart so cycling to
-- another stand doesn't un-ghost the kart we just left.
function PreviewKit.resetKart(kart: Model)
	local keep = {}
	for _, x in activeXforms do
		if x.kart == kart then
			pcall(x.reset)
		elseif x.kart.Parent then
			table.insert(keep, x)
		end
		-- A transform whose kart is gone (skin swap, garage close) can never be reset by anyone; drop it
		-- rather than let the list grow for the session's lifetime.
	end
	activeXforms = keep

	-- A still-running (or parked) arm overlay from the last preview must not survive into this one.
	-- driverHeld goes with it: leaving it set desyncs the pair, and the next showpiece then sees a
	-- stale token and re-plays the raise instead of holding.
	if driverCtrl then
		driverCtrl.stop(0.1)
		driverCtrl = nil
	end
	driverHeld = nil

	-- The driver rig is scaled/faded alongside the kart, so it needs the same snap back to rest — and
	-- unconditionally: an interrupted GiantMode leaves it scaled with no registered reset of its own.
	scaleDriver(driverOf(kart), 1)
	PreviewKit.fadeSetter(kart, true)(0)
end

local function tweenScalar(kart: Model, get, set, to, dur, hold, back)
	local nv = Instance.new("NumberValue")
	nv.Value = get()
	local conn = nv.Changed:Connect(set)
	local done = false
	local function finish()
		if done then
			return
		end
		done = true
		conn:Disconnect()
		nv:Destroy()
	end
	-- A new preview cancels this transform mid-flight and writes the resting value directly.
	registerXform(kart, function()
		if not done and back ~= nil then
			set(back)
		end
		finish()
	end)
	local up = TweenService:Create(nv, TweenInfo.new(dur, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Value = to })
	up.Completed:Once(function()
		if done then
			return
		end
		if back == nil then
			finish()
			return
		end
		task.delay(hold or 0, function()
			if done then
				return
			end
			local dn = TweenService:Create(nv, TweenInfo.new(dur, Enum.EasingStyle.Quad), { Value = back })
			dn.Completed:Once(finish)
			dn:Play()
		end)
	end)
	up:Play()
end

-- The showpiece idle envelope, shared by every self-transform ability (Mini shrinks, Giant grows,
-- Invisibility fades): ease in, hold, ease back, then REST for the remainder of the period.
-- Returns 0 (at rest) .. 1 (fully teased) for a time in seconds.
--
-- The long tail at 0 is the whole point. A continuous throb reads as a broken kart; a periodic tease
-- reads as the ability showing you what it does, and it leaves the piece still most of the time so it
-- doesn't fight whatever the player is actually reading.
function PreviewKit.tease(t: number, period: number?, inSec: number?, holdSec: number?, outSec: number?): number
	local P = period or 3.2
	local IN, HOLD, OUT = inSec or 0.42, holdSec or 0.3, outSec or 0.45
	local function smooth(x: number): number
		x = math.clamp(x, 0, 1)
		return x * x * (3 - 2 * x)
	end
	local p = t % P
	if p < IN then
		return smooth(p / IN)
	elseif p < IN + HOLD then
		return 1
	elseif p < IN + HOLD + OUT then
		return smooth(1 - (p - IN - HOLD) / OUT)
	end
	return 0
end

-- TRANSFORMS ON THE KART (survive the spin) ---------------------------------

-- `mult` is a MULTIPLIER of full size, matching what the real cast applies (MiniMode tweens to
-- original * ShrinkScale) — passing it straight to ScaleTo instead is what made the preview a
-- different size from the ability on any template whose baked scale isn't 1, and turned Mini into a
-- 3.7x GROWTH on the Skate. Full size comes from the shared store, never from the live scale: read
-- live, a preview fired while the kart was still shrunk captured the shrunk value as "full" and every
-- repeat press compounded it a little smaller.
function PreviewKit.scale(kart: Model, mult: number, dur: number?, hold: number?)
	local driver = driverOf(kart)
	local rest = Scale.captureOriginal(kart, Scale.ORIG_ATTR)
	tweenScalar(kart, function()
		return kart:GetScale()
	end, function(v)
		kart:ScaleTo(v)
		scaleDriver(driver, v / rest)
	end, rest * mult, dur or 0.4, hold or 0.6, rest)
end

-- A fade channel over a kart (and optionally its rider): call the returned setter with 0 (opaque) .. 1
-- (gone). Collected once, so a per-frame idle fade doesn't re-walk the model.
--
-- Decal/Texture carry their own Transparency and ignore LocalTransparencyModifier, so a BasePart-only
-- fade leaves the livery floating on an otherwise-vanished kart. Their originals go on the instance so
-- any reset can undo them, not just the closure that applied the fade.
function PreviewKit.fadeSetter(kart: Model, withDriver: boolean?): (number) -> ()
	local parts: { BasePart }, decals: { Decal } = {}, {}
	local function collect(m: Instance?)
		if not m then
			return
		end
		for _, d in m:GetDescendants() do
			if d:IsA("BasePart") then
				table.insert(parts, d)
			elseif d:IsA("Decal") then
				table.insert(decals, d)
			end
		end
	end
	collect(kart)
	if withDriver then
		collect(driverOf(kart))
	end
	return function(v: number)
		for _, p in parts do
			if p.Parent then
				p.LocalTransparencyModifier = v
			end
		end
		for _, dec in decals do
			if not dec.Parent then
				continue
			end
			local orig = dec:GetAttribute(DECAL_FADE_ATTR)
			if typeof(orig) ~= "number" then
				orig = dec.Transparency
				dec:SetAttribute(DECAL_FADE_ATTR, orig)
			end
			if v <= 0 then
				dec.Transparency = orig :: number
				dec:SetAttribute(DECAL_FADE_ATTR, nil)
			else
				dec.Transparency = (orig :: number) + (1 - (orig :: number)) * v
			end
		end
	end
end

function PreviewKit.fade(kart: Model, to: number, dur: number?, hold: number?)
	tweenScalar(kart, function()
		return 0
	end, PreviewKit.fadeSetter(kart, true), to, dur or 0.4, hold or 0.7, 0)
end

function PreviewKit.flash(kart: Model, color: Color3, dur: number?)
	VFX.kartFlash(kart, color, dur or 0.9)
end

function PreviewKit.tint(kart: Model, color: Color3, material: Enum.Material?, dur: number?)
	local restores: { () -> () } = {}
	for _, d in kart:GetDescendants() do
		if d:IsA("BasePart") and (d.Name == "Body" or d.Name:match("^Rim")) then
			local part, oc, om = d, d.Color, d.Material
			part.Color = color
			if material then
				part.Material = material
			end
			local restored = false
			local function restore()
				if restored then
					return
				end
				restored = true
				if part.Parent then
					part.Color = oc
					part.Material = om
				end
			end
			table.insert(restores, restore)
			task.delay(dur or 1.1, restore)
		end
	end
	registerXform(kart, function()
		for _, restore in restores do
			restore()
		end
	end)
end

function PreviewKit.bubble(kart: Model, color: Color3, dur: number?)
	local _, size = info(kart)
	local b = Instance.new("Part")
	b.Shape = Enum.PartType.Ball
	b.Size = Vector3.one * (math.max(size.X, size.Z) * 1.7)
	b.Anchored = true
	b.CanCollide = false
	b.CanQuery = false
	b.CanTouch = false
	b.Color = color
	b.Material = Enum.Material.ForceField
	b.Transparency = 0.3
	b.CFrame = kart:GetPivot()
	b.Parent = kart -- child of the model → rides the spin
	TweenService:Create(b, TweenInfo.new(dur or 1.2, Enum.EasingStyle.Quad), { Transparency = 1 }):Play()
	perish(b, (dur or 1.2) + 0.2)
end

-- WORLD-SPACE EFFECTS AT THE KART -------------------------------------------

-- color ground ring; fromR>toR contracts (pull-in), else expands.
function PreviewKit.ring(kart: Model, color: Color3, fromR: number?, toR: number?, dur: number?)
	local pos, size = info(kart)
	VFX.burstRing(Vector3.new(pos.X, pos.Y - size.Y * 0.4, pos.Z), color, fromR or 1, toR or math.max(size.X, size.Z) * 3, dur or 0.7)
end

function PreviewKit.sphere(kart: Model, color: Color3, fromS: number?, toS: number?, dur: number?)
	local pos, size = info(kart)
	VFX.burstSphere(pos, color, fromS or 0.5, toS or math.max(size.X, size.Z) * 2, dur or 0.6)
end

function PreviewKit.burst(kart: Model, color: Color3, count: number?, o)
	o = o or {}
	local pos = info(kart)
	local host = Instance.new("Part")
	host.Size = Vector3.one
	host.Transparency = 1
	host.Anchored = true
	host.CanCollide = false
	host.CanQuery = false
	host.CanTouch = false
	host.CFrame = CFrame.new(o.at or pos)
	host.Parent = fxParent()
	local a = Instance.new("Attachment")
	a.Parent = host
	local pe = Instance.new("ParticleEmitter")
	pe.Color = ColorSequence.new(color, color:Lerp(Color3.new(1, 1, 1), 0.6))
	pe.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, o.size or 2.2), NumberSequenceKeypoint.new(1, 0) })
	pe.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.05), NumberSequenceKeypoint.new(1, 1) })
	pe.Lifetime = NumberRange.new(o.lifeMin or 0.4, o.lifeMax or 0.9)
	pe.Speed = NumberRange.new(o.speedMin or 12, o.speedMax or 22)
	pe.SpreadAngle = o.spread or Vector2.new(180, 180)
	pe.Acceleration = o.accel or Vector3.zero
	pe.Rate = 0
	pe.LightEmission = o.light or 0.6
	pe.Rotation = NumberRange.new(0, 360)
	pe.Parent = a
	pe:Emit(count or 40)
	perish(host, (o.lifeMax or 0.9) + 0.5)
end

-- flying neon cubes (shockwave debris)
function PreviewKit.debris(kart: Model, color: Color3, count: number?)
	local pos, size = info(kart)
	for i = 1, count or 12 do
		local p = Instance.new("Part")
		p.Size = Vector3.one * (1 + math.random() * 1.5)
		p.Color = color
		p.Material = Enum.Material.Neon
		p.Anchored = true
		p.CanCollide = false
		p.CanQuery = false
		p.CanTouch = false
		p.CFrame = CFrame.new(pos)
		p.Parent = fxParent()
		local dir = Vector3.new(math.cos(i), 0.3 + math.random() * 0.5, math.sin(i)).Unit
		local dest = pos + dir * (size.X * 3 + math.random() * 8)
		TweenService:Create(p, TweenInfo.new(0.7, Enum.EasingStyle.Quad), {
			CFrame = CFrame.new(dest) * CFrame.Angles(math.random() * 6, math.random() * 6, 0),
			Transparency = 1,
		}):Play()
		perish(p, 0.9)
	end
end

-- floating neon orb above/at the kart (black hole / UFO / magnet rig)
function PreviewKit.orb(kart: Model, color: Color3, o)
	o = o or {}
	local pos, size = info(kart)
	local at = pos + Vector3.new(0, o.up or size.Y * 1.3, 0)
	local orb = Instance.new("Part")
	orb.Shape = Enum.PartType.Ball
	orb.Material = Enum.Material.Neon
	orb.Color = color
	orb.Anchored = true
	orb.CanCollide = false
	orb.CanQuery = false
	orb.CanTouch = false
	orb.Size = Vector3.one * 0.5
	orb.CFrame = CFrame.new(at)
	orb.Parent = fxParent()
	TweenService:Create(orb, TweenInfo.new(0.35, Enum.EasingStyle.Back), { Size = Vector3.one * (o.size or 5) }):Play()
	PreviewKit.burst(kart, color, 30, { at = at, speedMin = 3, speedMax = 9, lifeMax = 0.8 })
	local hold = o.hold or 0.85
	if o.collapse ~= false then
		task.delay(hold, function()
			if orb.Parent then
				TweenService:Create(orb, TweenInfo.new(0.4, Enum.EasingStyle.Quad), { Size = Vector3.one * 0.1, Transparency = 1 }):Play()
			end
		end)
	else
		task.delay(hold, function()
			if orb.Parent then
				TweenService:Create(orb, TweenInfo.new(0.4), { Transparency = 1 }):Play()
			end
		end)
	end
	perish(orb, hold + 0.6)
end

function PreviewKit.balloons(kart: Model)
	local pos, size = info(kart)
	local top = pos + Vector3.new(0, size.Y * 0.5, 0)
	local cols = { Color3.fromRGB(255, 90, 90), Color3.fromRGB(90, 160, 255), Color3.fromRGB(255, 210, 80), Color3.fromRGB(120, 230, 120), Color3.fromRGB(220, 120, 255) }
	for i = 1, 5 do
		local off = Vector3.new(math.cos(i * 1.3) * size.X * 0.35, 0, math.sin(i * 1.3) * size.Z * 0.35)
		local b = Instance.new("Part")
		b.Shape = Enum.PartType.Ball
		b.Size = Vector3.one * 2.2
		b.Color = cols[(i - 1) % #cols + 1]
		b.Material = Enum.Material.SmoothPlastic
		b.Anchored = true
		b.CanCollide = false
		b.CanQuery = false
		b.CanTouch = false
		b.CFrame = CFrame.new(top + off)
		b.Parent = fxParent()
		TweenService:Create(b, TweenInfo.new(1.2, Enum.EasingStyle.Quad), { CFrame = CFrame.new(top + off + Vector3.new(0, 9, 0)), Transparency = 1, Size = Vector3.one }):Play()
		perish(b, 1.4)
	end
end

-- a ghosted duplicate of the kart beside it, then fades (CloneCar / FreakyFriday)
function PreviewKit.clone(kart: Model, o)
	o = o or {}
	local _, size = info(kart)
	local toCam = PreviewKit.camDir(kart)
	local side = Vector3.new(-toCam.Z, 0, toCam.X) -- horizontal, perpendicular to view
	local c = kart:Clone()
	local pivot = kart:GetPivot()
	local driver = driverOf(kart)
	if driver then
		local dc = driver:Clone()
		local hum = dc:FindFirstChildOfClass("Humanoid")
		if hum then
			hum:Destroy() -- the twin is a frozen prop; nothing should re-pose or state-machine it
		end
		dc.Parent = c -- under the clone so the PivotTo follow below carries the driver with it
	end
	c.WorldPivot = pivot -- the driver child would otherwise shift a bounding-box pivot off the kart
	for _, d in c:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		elseif d:IsA("Highlight") or d:IsA("SelectionBox") or d:IsA("BillboardGui") then
			-- the garage's selected kart carries a green Highlight/selection outline + nametag; a bare
			-- twin shouldn't wear them.
			d:Destroy()
		elseif d:IsA("Sound") then
			-- THIS CLONES A LIVE KART, and a live kart's Body is where EngineAudio parents its looped
			-- idle/drive/redline/skid beds -- all Playing. Cloned, every decoy brought a second engine
			-- with it, riding the kart a couple of studs away for its whole life. Several decoys stacked
			-- several engines. A twin is a silent prop; the kart it copies is still making the noise.
			d:Destroy()
		end
	end
	c.Parent = fxParent()
	-- Solid same-colour twins placed BEHIND the kart (away from camera) + staggered to a side. Lock
	-- the pose into the kart's LOCAL frame, then track its pivot each frame so they RIDE the kart.
	local pose = kart:GetPivot() + (-toCam) * (size.Z * 0.85 + 2) + side * (o.dist or size.X * 0.9)
	local rel = kart:GetPivot():ToObjectSpace(pose)
	local conn
	conn = PreviewKit.track(RunService.RenderStepped:Connect(function()
		if c.Parent and kart.Parent then
			c:PivotTo(kart:GetPivot() * rel)
		elseif conn then
			conn:Disconnect()
		end
	end))
	-- Optional spawn burst at the twin's own position (CloneCar bursts at each decoy, not the caster).
	if o.onSpawn then
		task.defer(function()
			if c.Parent then
				o.onSpawn(c:GetPivot())
			end
		end)
	end

	local hold = o.hold or 0.9
	local fade = 0.4
	local life = hold + fade + 0.2
	PreviewKit.after(hold, function()
		if not c.Parent then
			return
		end
		if o.onDespawn then
			o.onDespawn(c:GetPivot())
		end
		-- spin: the in-game decoy spins in place (~720°/s) as it's "wiped out", then vanishes. Stop
		-- riding the kart first so the direct spin writes aren't overwritten by the follow.
		if o.spin then
			if conn then
				conn:Disconnect()
				conn = nil
			end
			local base = c:GetPivot()
			local t0 = os.clock()
			local spin
			spin = RunService.RenderStepped:Connect(function()
				local el = os.clock() - t0
				if not c.Parent or el >= fade then
					spin:Disconnect()
					return
				end
				c:PivotTo(base * CFrame.Angles(0, math.rad(900) * el, 0))
			end)
		end
		for _, d in c:GetDescendants() do
			if d:IsA("BasePart") then
				TweenService:Create(d, TweenInfo.new(fade), { Transparency = 1 }):Play()
			end
		end
	end)
	task.delay(life, function()
		if conn then
			conn:Disconnect()
		end
	end)
	perish(c, life)
	return c
end

-- a part that flies out (toward camera by default) and bursts at the end
-- Fraction of the way to the camera a camera-aimed shot is allowed to travel, so the impact always
-- reads in FRONT of the lens.
local CAM_LEAD = 0.6

-- Returns (dest, dur) so the caller can land its own impact VFX exactly where the shot stopped.
function PreviewKit.projectile(kart: Model, color: Color3, o): (Vector3, number)
	o = o or {}
	local pos, size = info(kart)
	local start = pos + Vector3.new(0, o.up or 1, 0)
	-- No o.dir = aimed at the camera. An authored `dist` longer than the camera's own distance then
	-- flies the shot PAST the viewer and detonates behind their head — which is what happens now that
	-- the garage camera sits ~22-28 studs out. Cap it, and scale `dur` by the same ratio so the throw
	-- keeps its speed instead of turning sluggish over the shorter path.
	local dir = o.dir or PreviewKit.camDir(kart)
	local dist = o.dist or (size.X * 3)
	local dur = o.dur or 0.4
	if not o.dir and dist > 0 then
		local cam = workspace.CurrentCamera
		if cam then
			local toCam = cam.CFrame.Position - start
			local capped = math.min(dist, Vector3.new(toCam.X, 0, toCam.Z).Magnitude * CAM_LEAD)
			if capped < dist then
				dur = math.max(dur * (capped / dist), 0.18)
				dist = capped
			end
		end
	end
	local dest = start + dir * dist
	local p = Instance.new("Part")
	p.Shape = o.shape or Enum.PartType.Ball
	p.Size = o.size or (Vector3.one * 2)
	p.Color = color
	p.Material = o.material or Enum.Material.Neon
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CFrame = CFrame.new(start, dest)
	p.Parent = fxParent()
	local a0 = Instance.new("Attachment")
	a0.Position = Vector3.new(0, 0, 0.6)
	a0.Parent = p
	local a1 = Instance.new("Attachment")
	a1.Position = Vector3.new(0, 0, -0.6)
	a1.Parent = p
	local tr = Instance.new("Trail")
	tr.Attachment0 = a0
	tr.Attachment1 = a1
	tr.Color = ColorSequence.new(color)
	tr.Lifetime = 0.3
	tr.Transparency = NumberSequence.new(0, 1)
	tr.Parent = p
	TweenService:Create(p, TweenInfo.new(dur, Enum.EasingStyle.Linear), { CFrame = CFrame.new(dest, dest + dir) }):Play()
	local boom = o.boom or 7
	task.delay(dur, function()
		if p.Parent then
			-- boom = 0 lets a caller that lands its own authored impact rig skip this stand-in.
			if boom > 0 then
				VFX.burstSphere(dest, color, 1, boom, 0.4)
			end
			p:Destroy()
		end
	end)
	perish(p, dur + 0.6)
	return dest, dur
end

-- a neon beam from the kart toward the camera (or o.dir), fading out
function PreviewKit.beam(kart: Model, color: Color3, o)
	o = o or {}
	local pos = info(kart)
	local dir = o.dir or PreviewKit.camDir(kart)
	local len = o.len or 30
	local mid = pos + dir * (len / 2)
	local up = if math.abs(dir.Y) > 0.9 then Vector3.xAxis else Vector3.yAxis
	local b = Instance.new("Part")
	b.Shape = Enum.PartType.Cylinder
	b.Material = Enum.Material.Neon
	b.Color = color
	b.Size = Vector3.new(len, o.thick or 0.6, o.thick or 0.6)
	b.CFrame = CFrame.fromMatrix(mid, dir, up) -- long axis (local X) along dir
	b.Anchored = true
	b.CanCollide = false
	b.CanQuery = false
	b.CanTouch = false
	b.Transparency = 0.1
	b.Parent = fxParent()
	TweenService:Create(b, TweenInfo.new(o.dur or 0.4, Enum.EasingStyle.Quad), { Transparency = 1 }):Play()
	perish(b, (o.dur or 0.4) + 0.2)
end

-- drop a prop behind the kart (wall / crate / strip / mine), then fade it out
function PreviewKit.prop(kart: Model, o)
	o = o or {}
	local pos, size = info(kart)
	local dir = o.dir or -PreviewKit.camDir(kart) -- behind = away from camera
	local sz = o.size or Vector3.new(6, 6, 1)
	local at = pos + dir * (o.back or size.X * 1.5)
	local p = Instance.new("Part")
	p.Size = sz
	p.Color = o.color or Color3.fromRGB(150, 110, 70)
	p.Material = o.material or Enum.Material.Wood
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CFrame = CFrame.new(Vector3.new(at.X, pos.Y - size.Y * 0.4 + sz.Y / 2, at.Z))
	p.Transparency = 1
	p.Parent = fxParent()
	TweenService:Create(p, TweenInfo.new(0.18), { Transparency = 0 }):Play()
	local life = o.life or 1.5
	task.delay(life, function()
		if p.Parent then
			TweenService:Create(p, TweenInfo.new(0.4), { Transparency = 1 }):Play()
		end
	end)
	perish(p, life + 0.6)
	return p
end

-- CHOREOGRAPHY (kart motion via the garage spin offset — gives previews personality) -----------
-- All routed through one RenderStepped animator with a LATEST-WINS token: starting a new motion
-- cancels the previous one (so sequential choreography via task.delay never leaves a stuck pose).
-- For SIMULTANEOUS motion, write one PreviewKit.anim(setOffset, dur, fn) returning a combined CFrame.

PreviewKit._animToken = 0

function PreviewKit.anim(setOffset, dur: number, fn: (number, number) -> CFrame)
	if not setOffset then
		return
	end
	PreviewKit._animToken += 1
	local token = PreviewKit._animToken
	local el = 0
	local conn
	conn = PreviewKit.track(RunService.RenderStepped:Connect(function(dt)
		if PreviewKit._animToken ~= token then
			conn:Disconnect()
			return
		end
		el += dt
		local a = math.min(el / dur, 1)
		local ok, cf = pcall(fn, a, el)
		setOffset(if ok and typeof(cf) == "CFrame" then cf else CFrame.identity)
		if el >= dur then
			if PreviewKit._animToken == token then
				setOffset(CFrame.identity)
			end
			conn:Disconnect()
		end
	end))
end

-- single up-and-down hop
function PreviewKit.hop(setOffset, height: number?, dur: number?)
	local h = height or 8
	PreviewKit.anim(setOffset, dur or 0.5, function(a)
		return CFrame.new(0, math.sin(a * math.pi) * h, 0)
	end)
end

-- springy multi-bounce that decays (pogo / landing)
function PreviewKit.bounce(setOffset, height: number?, count: number?, dur: number?)
	local h, c = height or 8, count or 3
	PreviewKit.anim(setOffset, dur or 0.9, function(a)
		return CFrame.new(0, math.abs(math.sin(a * math.pi * c)) * h * (1 - a), 0)
	end)
end

-- side-to-side rocking that settles (balloons sway, mini wobble)
function PreviewKit.wobble(setOffset, deg: number?, dur: number?)
	local d = deg or 8
	PreviewKit.anim(setOffset, dur or 1.0, function(a, el)
		return CFrame.Angles(0, 0, math.sin(el * 10) * math.rad(d) * (1 - a))
	end)
end

-- rapid jitter that decays (impacts, explosions, magnetic buzz)
function PreviewKit.shake(setOffset, intensity: number?, dur: number?)
	local i = intensity or 1.5
	PreviewKit.anim(setOffset, dur or 0.45, function(a)
		local m = (1 - a) * i
		return CFrame.new((math.random() - 0.5) * m, (math.random() - 0.5) * m, 0)
			* CFrame.Angles(0, 0, (math.random() - 0.5) * math.rad(m * 6))
	end)
end

-- tilt to a pose, hold, return (anticipation / nose-up / lean-back recoil)
function PreviewKit.lean(setOffset, pitchDeg: number?, rollDeg: number?, dur: number?, hold: number?)
	local px, rz, d, hd = math.rad(pitchDeg or 0), math.rad(rollDeg or 0), dur or 0.25, hold or 0.4
	PreviewKit.anim(setOffset, d * 2 + hd, function(_, el)
		local t
		if el < d then
			t = el / d
		elseif el < d + hd then
			t = 1
		else
			t = math.max(0, 1 - (el - d - hd) / d)
		end
		return CFrame.Angles(px * t, 0, rz * t)
	end)
end

-- N shrunken clones of the kart caught in orbit around a centre point, spiralling inward (angular
-- speed rises as the radius collapses — a black hole's captured debris), then flung outward + faded
-- when the horizon collapses. Self-cleans + tagged for the preview wipe. Used by the BlackHole preview.
function PreviewKit.orbiters(kart: Model, o)
	o = o or {}
	local count = o.count or 3
	local pos, size = info(kart)
	local span = math.max(size.X, size.Z)
	local center = o.center or (pos + Vector3.new(0, o.up or size.Y * 0.35, 0))
	local scale = o.scale or 0.3
	local rOuter = o.radius or span * 1.8
	local rInner = o.inner or span * 0.7
	local dur = o.dur or 4.0
	local fling = o.fling or 0.5
	local spins = o.spins or 3

	local recs: { { model: Model, parts: { BasePart }, phase: number } } = {}
	for i = 1, count do
		local c = kart:Clone()
		local parts: { BasePart } = {}
		for _, d in c:GetDescendants() do
			-- Strip anything the preview already stamped onto the kart (the singularity VFX parented at
			-- "center", a highlight) so the clones are bare karts, not karts each wearing a black hole.
			-- Sound is in the list for the same reason the rest are: the kart being copied is LIVE, and its
			-- Body holds EngineAudio's looped beds. `count` bare karts meant `count` extra engines.
			if d:IsA("Script") or d:IsA("LocalScript") or d:IsA("ModuleScript") or d:IsA("Humanoid") or d:IsA("Highlight") or d:IsA("Sound") or CollectionService:HasTag(d, PREVIEW_TAG) then
				d:Destroy()
			elseif d:IsA("BasePart") then
				d.Anchored = true
				d.CanCollide = false
				d.CanQuery = false
				d.CanTouch = false
				table.insert(parts, d)
			end
		end
		if not c.PrimaryPart then
			c.PrimaryPart = c:FindFirstChild("Body", true) or c:FindFirstChildWhichIsA("BasePart")
		end
		c:ScaleTo(scale)
		c.Name = "MiniKart"
		c.Parent = fxParent()
		table.insert(recs, { model = c, parts = parts, phase = (i - 1) / count * math.pi * 2 })
	end

	local start = os.clock()
	local total = dur + fling
	local conn
	conn = PreviewKit.track(RunService.RenderStepped:Connect(function()
		local el = os.clock() - start
		local pull = math.clamp(el / dur, 0, 1)
		local radius, fade
		if el <= dur then
			radius = rOuter + (rInner - rOuter) * pull
			fade = 0
		else
			local f = math.min((el - dur) / fling, 1)
			radius = rInner + f * span * 2.4 -- flung back out
			fade = f
		end
		local ang = math.pi * 2 * spins * (pull + pull * pull) -- accelerate as it winds in
		for _, rec in recs do
			if rec.model.Parent then
				local a = rec.phase + ang
				local p = center + Vector3.new(
					math.cos(a) * radius,
					math.sin(a * 0.5) * (o.bob or 1.4) * (1 - pull),
					math.sin(a) * radius)
				local tangent = Vector3.new(-math.sin(a), 0, math.cos(a))
				rec.model:PivotTo(CFrame.lookAt(p, p + tangent) * CFrame.Angles(math.rad(-16 - 30 * pull), 0, 0))
				if fade > 0 then
					for _, part in rec.parts do
						part.LocalTransparencyModifier = fade
					end
				end
			end
		end
		if el >= total then
			conn:Disconnect()
			for _, rec in recs do
				rec.model:Destroy()
			end
		end
	end))
	for _, rec in recs do
		perish(rec.model, total + 0.5)
	end
end

function PreviewKit.highlight(kart: Model, color: Color3)
	local hl = Instance.new("Highlight")
	hl.FillColor = color
	hl.OutlineColor = color
	hl.FillTransparency = 0.45
	hl.OutlineTransparency = 0
	hl.Adornee = kart
	hl.Parent = kart
	TweenService:Create(hl, TweenInfo.new(0.8, Enum.EasingStyle.Quad), { FillTransparency = 1, OutlineTransparency = 1 }):Play()
	perish(hl, 1)
end

-- CAMERA CHOREOGRAPHY — drives the garage's camera offset/FOV (camera-local) the same latest-wins
-- way as the kart animator. fn(a, el) returns (CFrame offset, number fovDelta).
PreviewKit._camToken = 0

function PreviewKit.camAnim(setCam, dur: number, fn: (number, number) -> (CFrame, number))
	if not setCam then
		return
	end
	PreviewKit._camToken += 1
	local token = PreviewKit._camToken
	local el = 0
	local conn
	conn = PreviewKit.track(RunService.RenderStepped:Connect(function(dt)
		if PreviewKit._camToken ~= token then
			conn:Disconnect()
			return
		end
		el += dt
		local a = math.min(el / dur, 1)
		local ok, cf, fov = pcall(fn, a, el)
		setCam(if ok and typeof(cf) == "CFrame" then cf else CFrame.identity, if ok and type(fov) == "number" then fov else 0)
		if el >= dur then
			if PreviewKit._camToken == token then
				setCam(CFrame.identity, 0)
			end
			conn:Disconnect()
		end
	end))
end

-- cancel any running camera shot + snap back to the hero framing (call on each new preview)
function PreviewKit.camStop(setCam)
	PreviewKit._camToken += 1
	if setCam then
		setCam(CFrame.identity, 0)
	end
end

-- cancel any running kart motion + snap the spin offset back to identity (call on each new preview)
function PreviewKit.animStop(setOffset)
	PreviewKit._animToken += 1
	if setOffset then
		setOffset(CFrame.identity)
	end
end

return PreviewKit
