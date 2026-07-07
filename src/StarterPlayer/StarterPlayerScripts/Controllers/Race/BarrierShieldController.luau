--@title: BarrierShieldController
--[[@description:
	Skins the per-map boundary walls with the animated energy-shield look (the HexagonBarrier
	effect), client-side. Every BasePart tagged `ShieldBarrier` gets a DistanceFade surface on its
	inward face; the shield ripples into view within a few studs of the local kart, marking where
	the track ends. Purely local + visual — collision is still the server's Barrier walls, untouched.

	Tag lives on the map templates' Barrier parts, so each instanced map's clone inherits it and the
	controller reacts to parts streaming in/out via CollectionService. New maps/walls opt in by
	tagging their parts `ShieldBarrier`.
]]

local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local MatchScene = require(Shared.MatchScene)
local DistanceFade = require(script.Parent._DistanceFade)

local TAG = "ShieldBarrier"

-- Swap this per variant to give a look its own art; both point at the reference id for now.
local BASE_TEXTURE = "rbxassetid://18852900044"

-- Shared shield tuning (the cyan look is the default). Distance/radius are scaled up from the module
-- defaults (16/4/16) so the shield reads bigger and fades in from further out — these three knobs are
-- the "how far away / how large" dials. Colour + texture come from the per-part variant below.
local SHIELD_SETTINGS = {
	DistanceOuter = 50, -- studs from the wall at which the shield begins to appear
	DistanceInner = 12, -- studs at which it's fully revealed
	EffectRadius = 40,  -- on-wall size of the revealed patch
	EdgeDistanceCalculations = true,
	Texture = BASE_TEXTURE,
	TextureTransparency = 0.25,
	BackgroundTransparency = 0.95,
	TextureColor = Color3.fromRGB(115, 248, 255),
	BackgroundColor = Color3.fromRGB(0, 153, 255),
	TextureSize = Vector2.new(6, 5.5),
	TextureOffset = Vector2.new(0, 0.5),
	Brightness = 3,
}

-- Per-part colour/texture overrides applied on top of SHIELD_SETTINGS. A ShieldBarrier that also
-- carries one of these tags renders that variant (first match wins); everything else stays cyan.
-- To give a variant its own art, change its `Texture`.
local VARIANTS: { { tag: string, override: { [string]: any } } } = {
	{
		tag = "Water",
		override = {
			Texture = BASE_TEXTURE, -- same id for now
			TextureColor = Color3.fromRGB(255, 70, 70),
			BackgroundColor = Color3.fromRGB(150, 0, 0),
		},
	},
}

-- Drift the texture along V so the shield shimmers even when standing still (the reference tweened
-- the offset over 6s across one TextureSize.Y). Kept in studs/sec.
local SCROLL_SPEED = SHIELD_SETTINGS.TextureSize.Y / 6

-- The shield is background shimmer, not gameplay, and DistanceFade:Step is expensive, so drive it at a
-- fixed cadence instead of every frame. Scroll advances by the real elapsed time so the shimmer speed is
-- unchanged. NOTE: the reveal patch tracks the kart, so at slow cadences it SNAPS to the kart's new spot
-- each step rather than sliding — fine when parked, visibly steppy while racing. ~1/15 is the sweet spot
-- if that bugs you; higher values trade smoothness for CPU.
local STEP_INTERVAL = 1 / 5

-- Perpendicular distance from a face plane at which we bother stepping it. Only the face a kart is in
-- FRONT of ever reveals, so we step exactly that one face per wall (see step()). With a handful of HUGE
-- walls this is the win: their bounding radius makes a center-distance cull useless (every wall reads as
-- "near"), and DistanceFade otherwise ran its per-face setup + EdgeDistanceCalculations CFrame math on all
-- four sides of every wall each frame.
local REACH = SHIELD_SETTINGS.DistanceOuter + 8

local BarrierShieldController = {}

local player = Players.LocalPlayer

local fade -- DistanceFade instance (lazily built on first barrier)
local shielded: { [BasePart]: boolean } = {}
local scroll = 0
local stepAccum = 0

-- Alias of fade.TargetParts (the full registered set); step() swaps a single-face view in per frame and
-- restores it, so reconcile (stream events) still sees the full set.
local allTargets
-- Per-wall precomputed face geometry: world outward normal, half-thickness along it, and the fade's gui
-- info. Lets step() pick the kart-facing face with four dot products and no CFrame work. Walls don't move,
-- so it's computed once per wall in reconcile.
local faceInfos: { [BasePart]: { { normal: Enum.NormalId, dir: Vector3, half: number, info: any } } } = {}
-- Reused single-face view handed to fade:Step, and the face currently lit per wall (so we can disable a
-- wall's gui when the kart moves out of reach or around to a different face, instead of freezing it).
local stepSet: { [BasePart]: any } = {}
local active: { [BasePart]: Enum.NormalId } = {}

-- Every currently-live shield wall (skip the tagged map TEMPLATES sitting in ReplicatedStorage).
local function liveBarriers(): { BasePart }
	local out = {}
	for _, inst in CollectionService:GetTagged(TAG) do
		if inst:IsA("BasePart") and inst:IsDescendantOf(workspace) then
			table.insert(out, inst)
		end
	end
	return out
end

-- Karts hit walls from the side (horizontally), so shield all four VERTICAL faces. DistanceFade only
-- lights the one the kart is in front of and leaves the rest dormant, so this lands the effect on the
-- face the kart is facing regardless of the wall's proportions or rotation — and never on its
-- top/bottom (which is where picking the "thinnest axis" wrongly put it for wide/flat walls).
local SIDE_FACES: { Enum.NormalId } = {
	Enum.NormalId.Front, Enum.NormalId.Back, Enum.NormalId.Right, Enum.NormalId.Left,
}

-- World-space outward normal and half-thickness along it for one side face. Cached in faceInfos so the
-- per-frame face pick is dot products, not CFrame math.
local function faceWorld(part: BasePart, normal: Enum.NormalId): (Vector3, number)
	local cf = part.CFrame
	if normal == Enum.NormalId.Front then
		return cf.LookVector, part.Size.Z * 0.5
	elseif normal == Enum.NormalId.Back then
		return -cf.LookVector, part.Size.Z * 0.5
	elseif normal == Enum.NormalId.Right then
		return cf.RightVector, part.Size.X * 0.5
	end
	return -cf.RightVector, part.Size.X * 0.5 -- Left
end

-- Colour/texture override for this wall, or nil for the plain cyan default (passing nil to
-- UpdateFaceSettings clears any prior per-face override, so re-oriented walls reset cleanly).
local function variantOverride(part: BasePart): { [string]: any }?
	for _, variant in VARIANTS do
		if CollectionService:HasTag(part, variant.tag) then
			return variant.override
		end
	end
	return nil
end

-- DistanceFade destroys its SurfaceParts folder when its last face is removed and only recreates it
-- from Step(), not AddFace() — so after a map unloads, the next map's first barrier would parent its
-- surface to nil and never render. Re-seat the folder before adding any face.
local function ensureFadeFolder()
	if fade.WorkspaceFolder and fade.WorkspaceFolder.Parent then
		return
	end
	local folder = workspace:FindFirstChild("DistanceFade_SurfaceParts")
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = "DistanceFade_SurfaceParts"
		folder.Parent = workspace
	end
	fade.WorkspaceFolder = folder
end

-- Bring `shielded` in line with the live walls. Idempotent, so it's safe to fire on every stream
-- event: newly-present walls get their side faces shielded, walls that vanished drop out.
local function reconcile()
	if not fade then
		return
	end
	local live: { [BasePart]: boolean } = {}
	for _, part in liveBarriers() do
		live[part] = true
		if not shielded[part] then
			ensureFadeFolder()
			local override = variantOverride(part)
			local geoms = {}
			for _, face in SIDE_FACES do
				fade:AddFace(part, face)
				fade:UpdateFaceSettings(part, face, override)
				local dir, half = faceWorld(part, face)
				table.insert(geoms, { normal = face, dir = dir, half = half, info = allTargets[part][face] })
			end
			faceInfos[part] = geoms
			shielded[part] = true
		end
	end
	for part in shielded do
		if not live[part] then
			for _, face in SIDE_FACES do
				fade:RemoveFace(part, face)
				fade:UpdateFaceSettings(part, face, nil)
			end
			shielded[part] = nil
			faceInfos[part] = nil
			active[part] = nil
		end
	end
end

-- Reveal point: the local kart, else the camera (so the shield still shows when spectating / before
-- the kart spawns). No character exists in this game, so DistanceFade's own default would never fire.
local function targetPosition(): Vector3?
	local kart = MatchScene.findByOwner(player.UserId)
	if kart then
		return kart:GetPivot().Position
	end
	local cam = workspace.CurrentCamera
	return cam and cam.CFrame.Position or nil
end

local function step(dt: number)
	if not fade or not next(shielded) then
		return
	end
	stepAccum += dt
	if stepAccum < STEP_INTERVAL then
		return
	end
	local elapsed = stepAccum
	stepAccum = 0
	local pos = targetPosition()
	if not pos then
		return
	end
	scroll = (scroll + elapsed * SCROLL_SPEED) % SHIELD_SETTINGS.TextureSize.Y
	fade.Settings.TextureOffset = Vector2.new(0, scroll)

	-- Per wall, hand DistanceFade ONLY the single side face the kart is in front of and within REACH of.
	-- bestDot = the kart's distance from the wall centre along a face's outward normal; the largest picks
	-- the face the kart faces, and (bestDot - half) is that face's perpendicular distance. Stepping just
	-- that one face (vs all four) is the big saving with a few huge walls, and it also stops thin walls
	-- lighting their back face. fade.TargetParts is restored right after so reconcile sees the full set;
	-- step() never yields, so the swap is atomic.
	table.clear(stepSet)
	for part, geoms in faceInfos do
		if not part.Parent then
			continue
		end
		local rel = pos - part.Position
		local best: any = nil
		local bestDot = -math.huge
		for _, f in geoms do
			local d = rel:Dot(f.dir)
			if d > bestDot then
				bestDot = d
				best = f
			end
		end
		if best and (bestDot - best.half) <= REACH then
			stepSet[part] = { [best.normal] = best.info }
			local prev = active[part]
			if prev and prev ~= best.normal then
				local pf = allTargets[part][prev]
				if pf then
					pf.SurfaceGui.Enabled = false
				end
			end
			active[part] = best.normal
		end
	end

	-- Walls that dropped out of reach (moved away / teleport): disable the face last lit so it can't
	-- freeze mid-reveal.
	for part, normal in active do
		if not stepSet[part] then
			local pf = allTargets[part] and allTargets[part][normal]
			if pf then
				pf.SurfaceGui.Enabled = false
			end
			active[part] = nil
		end
	end

	fade.TargetParts = stepSet
	fade:Step(pos)
	fade.TargetParts = allTargets
end

function BarrierShieldController:Init() end

function BarrierShieldController:Start()
	fade = DistanceFade.new()
	fade:UpdateSettings(SHIELD_SETTINGS)
	-- AddFace/RemoveFace mutate this table in place, so the alias stays valid; step() only swaps a
	-- filtered view in transiently and restores it.
	allTargets = fade.TargetParts

	reconcile()
	CollectionService:GetInstanceAddedSignal(TAG):Connect(reconcile)
	CollectionService:GetInstanceRemovedSignal(TAG):Connect(reconcile)

	RunService.Heartbeat:Connect(step)
end

return BarrierShieldController
