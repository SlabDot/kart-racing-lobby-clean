--@title: Abilities.Util.VfxKit
-- Declarative VFX library for the AbilityKit. Each spec is { kind, at, <params> }; VfxKit.draw renders it.
-- `at` (default "victim"): per victim, "caster" at the caster body, or "origin" at the AoE epicentre.

local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local VFX = require(script.Parent:WaitForChild("VFX"))
local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local AbilitySweep = require(script.Parent:WaitForChild("AbilitySweep"))

local VfxKit = {}

local VICTIM_OVERLAY_TAG = "AbilityVictimOverlay"
local WHITE = Color3.fromRGB(255, 255, 255)
local FALLBACK_SOUND = "rbxassetid://138186576"

-- kind -> draw(c, entry, pos: Vector3, victimBody: BasePart?)
local KINDS: { [string]: (any, any, Vector3, BasePart?) -> () } = {}

function VfxKit.registerVfx(kind: string, draw: (any, any, Vector3, BasePart?) -> ())
	KINDS[kind] = draw
end

KINDS.ring = function(_c, e, pos, _vb)
	VFX.burstRing(pos, e.color or WHITE, e.from or 1, e.to or 14, e.time or 0.5)
end

KINDS.burst = function(_c, e, pos, _vb)
	VFX.burstSphere(pos, e.color or WHITE, e.from or 2, e.to or 12, e.time or 0.45)
end

KINDS.flash = function(_c, e, _pos, vb)
	local model = vb and vb.Parent
	if model and model:IsA("Model") then
		VFX.kartFlash(model, e.color or WHITE, e.time or 1)
	end
end

KINDS.sound = function(c, e, _pos, vb)
	local host = vb or c.casterBody
	if host then
		VFX.playSound(host, e.sound or FALLBACK_SOUND, e.volume or 0.8)
	end
end

-- Neon beam from the caster to the draw point (tractor-beam / lightning-arc).
KINDS.beam = function(c, e, pos, _vb)
	local from = if c.casterBody then c.casterBody.Position else pos
	local axis = pos - from
	local len = axis.Magnitude
	if len < 0.5 then return end
	local part = Instance.new("Part")
	part.Name = "_KitBeam"
	part.Material = Enum.Material.Neon
	part.Color = e.color or WHITE
	part.Transparency = e.transparency or 0.3
	local t = e.thickness or 1.4
	part.Size = Vector3.new(t, t, len)
	-- Long axis is local Z; lookAt aims -Z at `pos`, so Z runs along the beam.
	part.CFrame = CFrame.lookAt((from + pos) / 2, pos)
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	AbilitySweep.mark(part)
	part.Parent = MatchScene.localVfxParent()
	TweenService:Create(part, TweenInfo.new(e.time or 0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
		Transparency = 1,
		Size = Vector3.new(0.1, 0.1, len),
	}):Play()
	Debris:AddItem(part, (e.time or 0.5) + 0.1)
end

-- One-shot particle puff on the victim/caster body.
KINDS.particles = function(c, e, _pos, vb)
	local host = vb or c.casterBody
	if not host then return end
	local att = Instance.new("Attachment")
	AbilitySweep.mark(att) -- rides the victim's Body, outside every scene folder
	att.Parent = host
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = e.texture or "rbxasset://textures/particles/sparkles_main.dds"
	pe.Color = ColorSequence.new(e.color or WHITE)
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.3, 0.8)
	pe.Rate = 0
	pe.Size = NumberSequence.new(e.size or 1)
	pe.Speed = NumberRange.new(2, 6)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.LightEmission = 0.5
	pe.Parent = att
	pe:Emit(e.count or 20)
	Debris:AddItem(att, 1.2)
end

-- A prop that appears above the point, optionally drops onto it, then fades
-- (UFO saucer / anvil look).
KINDS.hover = function(_c, e, pos, _vb)
	local height = e.height or 30
	local p = Instance.new("Part")
	p.Name = "_KitHover"
	p.Shape = if e.ball then Enum.PartType.Ball else Enum.PartType.Block
	p.Size = e.size or Vector3.new(7, 2, 7)
	p.Material = e.material or Enum.Material.Metal
	p.Color = e.color or Color3.fromRGB(190, 200, 210)
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CFrame = CFrame.new(pos + Vector3.new(0, height, 0))
	AbilitySweep.mark(p)
	p.Parent = MatchScene.localVfxParent()
	local time = e.time or 0.6
	if e.drop then
		TweenService:Create(p, TweenInfo.new(time * 0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			CFrame = CFrame.new(pos + Vector3.new(0, (p.Size.Y / 2), 0)),
		}):Play()
		task.delay(time * 0.45, function()
			if p.Parent then VFX.burstRing(pos, e.color or WHITE, 1, 10, 0.4) end
		end)
	end
	TweenService:Create(p, TweenInfo.new(time, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Transparency = 1,
	}):Play()
	Debris:AddItem(p, time + 0.2)
end

local function originPoint(c: any): Vector3?
	return c.origin
end

local warnedVfx: { [string]: boolean } = {}

function VfxKit.draw(c: any, entry: any, victims: { any })
	local fn = KINDS[entry.kind]
	if not fn then
		if not warnedVfx[entry.kind] then
			warnedVfx[entry.kind] = true
			warn(string.format("[VfxKit] unknown vfx kind %q (skipped)", tostring(entry.kind)))
		end
		return
	end
	local at = entry.at or "victim"
	if at == "victim" then
		for _, v in victims do
			local ok, err = pcall(fn, c, entry, v.body.Position, v.body)
			if not ok then warn(string.format("[VfxKit] %q errored: %s", tostring(entry.kind), tostring(err))) end
		end
	else
		local pos = if at == "caster" and c.casterBody then c.casterBody.Position else originPoint(c)
		if pos then
			local ok, err = pcall(fn, c, entry, pos, nil)
			if not ok then warn(string.format("[VfxKit] %q errored: %s", tostring(entry.kind), tostring(err))) end
		end
	end
end

-- Where a full-screen victim overlay sits. UNDER the race HUD, deliberately: these used to be at 50,
-- above everything, so a face full of slime hid the ability bar — including the one card that would
-- have got it off your screen. An overlay is allowed to obscure the WORLD; it is never allowed to
-- obscure the controls. InGameHud raises its own container above this (see AbilitySlots.mount), and
-- the pair only make sense read together.
VfxKit.VICTIM_OVERLAY_ORDER = 12

-- Full-screen overlays a victim wears (slime, smoke, brake flash). They live only on the victim's
-- own client, so tagging them is enough for Shield to wipe every one when the bubble goes up —
-- an ability that no longer affects you must not still be blinding you.
-- Also stamps the shared DisplayOrder, so a new overlay cannot reintroduce the bug by picking its own.
function VfxKit.markVictimOverlay(gui: Instance)
	CollectionService:AddTag(gui, VICTIM_OVERLAY_TAG)
	if gui:IsA("ScreenGui") then
		gui.DisplayOrder = VfxKit.VICTIM_OVERLAY_ORDER
	end
end

function VfxKit.clearVictimOverlays()
	for _, gui in CollectionService:GetTagged(VICTIM_OVERLAY_TAG) do
		gui:Destroy()
	end
end

return VfxKit
