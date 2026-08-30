--@title: BarrierShieldController
--[[@description:
	Skins the per-map boundary walls with the animated energy-shield look (the HexagonBarrier
	effect), client-side. Every BasePart tagged `ShieldBarrier` gets a DistanceFade surface on its
	inward face; the shield ripples into view within a few studs of the local kart, marking where
	the track ends. Purely local + visual — collision is still the server's Barrier walls, untouched.

	Tag lives on the map templates' Barrier parts, so each instanced map's clone inherits it and the
	controller reacts to parts streaming in/out via CollectionService. New maps/walls opt in by
	tagging their parts `ShieldBarrier`.

	Box `Part` walls shield their four vertical bounding-box faces directly. Curved `MeshPart` walls
	can't — the box face sits up to ~200 studs off the real surface — so they get a tangent proxy
	plate fitted to the wall each step instead (see PROXY_SPAN).
]]

local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local MatchScene = require(Shared.MatchScene)
local MatchLayer = require(Shared.MatchLayer)
local DistanceFade = require(script.Parent._DistanceFade)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local PerfMode = Import("PerfMode")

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
	-- The module default (100) renders the reveal patch at up to 8000px across — invisible quality gain on
	-- a soft tiled texture, real GPU cost. The gradients are vector, so only the texture loses resolution.
	PixelsPerStud = 20,
	MaxDistance = 200,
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

-- The reveal patch tracks the kart, so it SNAPS to the kart's new spot each step rather than sliding: at
-- race speed anything slower than ~1/30 reads as a stuttering hologram. Scroll advances by the real elapsed
-- time, so changing this doesn't change the shimmer speed. Only one face per wall is stepped and only walls
-- within REACH qualify, so the per-step cost is a face or two — cheap enough to run near frame rate.
local STEP_INTERVAL = 1 / 30

-- Perpendicular distance from a face plane at which we bother stepping it. Only the face a kart is in
-- FRONT of ever reveals, so we step exactly that one face per wall (see step()). With a handful of HUGE
-- walls this is the win: their bounding radius makes a center-distance cull useless (every wall reads as
-- "near"), and DistanceFade otherwise ran its per-face setup + EdgeDistanceCalculations CFrame math on all
-- four sides of every wall each frame.
local REACH = SHIELD_SETTINGS.DistanceOuter + 8

-- Curved (MeshPart) walls can't use the bounding-box face: DistanceFade pins the shield at Size/2 along
-- the part's axes, which on Forest's arc segments lands up to ~200 studs off the actual surface. Those
-- walls instead get a flat proxy plate that snaps to the nearest real surface point each step, and the
-- plate is what DistanceFade sees. Span must exceed the reveal patch (EffectRadius * 2) so the patch —
-- centred on the contact point — has room before the clipping path kicks in.
local PROXY_SPAN = SHIELD_SETTINGS.EffectRadius * 2 + 40
local PROXY_THICKNESS = 1

-- A plate is a flat tangent to a curved wall, so past a point the wall either ends or bends off the
-- plane and the plate juts into open air — the shield then renders on nothing. Each step we probe out
-- from the contact point to find how far the wall actually tracks the plane and shrink the plate to
-- match, which hands the trimming to DistanceFade's own bounds clipping.
local PROBE_STEPS = 8
local PROBE_LIFT = 12     -- start probes off the surface so they can't begin inside the wall
local PLANE_TOLERANCE = 4 -- studs the wall may deviate from the tangent plane before we call it gone
local MIN_PLATE = 8       -- floor on plate size; DistanceFade divides by it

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
-- Curved walls: source mesh -> its tangent plate and the plate's single (Front) fade info.
local proxies: { [BasePart]: { proxy: BasePart, info: any } } = {}
local proxyFolder: Folder?

-- The arena we're racing/spectating in, or nil when we're not in one: the legacy single map
-- (Workspace.CurrentMap), training, the lobby, or a match whose arena hasn't been parented yet.
local function myArena(): Instance?
	return MatchLayer.arenaFor(MatchLayer.viewLayer(player))
end

-- Every currently-live shield wall we could actually reach (skip the tagged map TEMPLATES sitting in
-- ReplicatedStorage). Scoped to our own arena: every concurrent match's walls are tagged too, and each
-- one registers four faces + guis that can never light, since we're never within reveal range of them.
--
-- NO SCENE MEANS NO SHIELD. This used to fall back to bare `workspace` (minus Arenas), which in the
-- LOBBY matched the lobby's own tagged walls: eight walls times four faces times a 49-tile surface grid,
-- 1568 GuiObjects built into PlayerGui — measured at 23% of the whole client UI — for a reveal that
-- cannot fire, since there is no kart to reveal it. Only a real scene is worth shielding, so the one
-- fallback left is the legacy single map (see MobileAssist, which scopes the same way). Leaving a match
-- now empties the set, and reconcile's own teardown pass takes the faces down with it.
local function liveBarriers(): { BasePart }
	local root: Instance? = myArena() or workspace:FindFirstChild("CurrentMap")
	if not root then
		return {}
	end
	local out = {}
	for _, inst in CollectionService:GetTagged(TAG) do
		if inst:IsA("BasePart") and inst:IsDescendantOf(root) then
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

local function ensureProxyFolder(): Folder
	if proxyFolder and proxyFolder.Parent then
		return proxyFolder
	end
	local folder = workspace:FindFirstChild("ShieldBarrier_Proxies") :: Folder?
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = "ShieldBarrier_Proxies"
		folder.Parent = workspace
	end
	proxyFolder = folder
	return folder
end

local function newProxy(): BasePart
	local plate = Instance.new("Part")
	plate.Size = Vector3.new(PROXY_SPAN, PROXY_SPAN, PROXY_THICKNESS)
	plate.Transparency = 1
	plate.Anchored = true
	plate.CanCollide = false
	plate.CanTouch = false
	plate.CanQuery = false
	plate.Locked = true
	plate.Parent = ensureProxyFolder()
	return plate
end

-- Lower bound on the distance from `pos` to a part's geometry (distance to its OBB). Cheap enough to run
-- over every wall each step, and conservative, so it only ever culls walls the real surface is farther from.
local function boxDistance(part: BasePart, pos: Vector3): number
	local localPos = part.CFrame:PointToObjectSpace(pos)
	local half = part.Size * 0.5
	return Vector3.new(
		math.max(0, math.abs(localPos.X) - half.X),
		math.max(0, math.abs(localPos.Y) - half.Y),
		math.max(0, math.abs(localPos.Z) - half.Z)
	).Magnitude
end

local probeParams = RaycastParams.new()
probeParams.FilterType = Enum.RaycastFilterType.Include
probeParams.IgnoreWater = true

-- How far the wall keeps hugging the tangent plane from `origin` along `dir`, capped at half a span.
-- Stops at the first probe that finds no wall or finds it off the plane.
local function surfaceExtent(src: BasePart, origin: Vector3, normal: Vector3, dir: Vector3): number
	local step = (PROXY_SPAN * 0.5) / PROBE_STEPS
	local reached = 0
	for i = 1, PROBE_STEPS do
		local t = i * step
		local from = origin + dir * t + normal * PROBE_LIFT
		local hit = workspace:Raycast(from, -normal * (PROBE_LIFT + PLANE_TOLERANCE), probeParams)
		if not hit or math.abs((hit.Position - origin):Dot(normal)) > PLANE_TOLERANCE then
			break
		end
		reached = t
	end
	return reached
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
			local override = variantOverride(part)
			if part:IsA("MeshPart") then
				local plate = newProxy()
				fade:AddFace(plate, Enum.NormalId.Front)
				-- The plate's bounds are synthetic, so edge-derived distances would describe the plate,
				-- not the wall; the plate is centred on the true closest point, which is the distance we want.
				local proxyOverride = table.clone(override or {})
				proxyOverride.EdgeDistanceCalculations = false
				fade:UpdateFaceSettings(plate, Enum.NormalId.Front, proxyOverride)
				proxies[part] = { proxy = plate, info = allTargets[plate][Enum.NormalId.Front] }
			else
				local geoms = {}
				for _, face in SIDE_FACES do
					fade:AddFace(part, face)
					fade:UpdateFaceSettings(part, face, override)
					local dir, half = faceWorld(part, face)
					table.insert(geoms, { normal = face, dir = dir, half = half, info = allTargets[part][face] })
				end
				faceInfos[part] = geoms
			end
			shielded[part] = true
		end
	end
	for part in shielded do
		if not live[part] then
			local entry = proxies[part]
			if entry then
				fade:RemoveFace(entry.proxy, Enum.NormalId.Front)
				fade:UpdateFaceSettings(entry.proxy, Enum.NormalId.Front, nil)
				entry.proxy:Destroy()
				proxies[part] = nil
			else
				for _, face in SIDE_FACES do
					fade:RemoveFace(part, face)
					fade:UpdateFaceSettings(part, face, nil)
				end
				faceInfos[part] = nil
				active[part] = nil
			end
			shielded[part] = nil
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

-- Perf mode drops the shield look entirely: this is the heaviest ambient loop in the game (a surface
-- query plus four extent probes per curved wall, every step). Stopping the loop alone would freeze
-- whatever was lit mid-reveal, so put every face out first.
local perfStilled = false

local function unlightAll()
	for part, normal in active do
		local pf = allTargets and allTargets[part] and allTargets[part][normal]
		if pf then
			pf.SurfaceGui.Enabled = false
		end
	end
	table.clear(active)
	table.clear(stepSet)
	for _, entry in proxies do
		entry.info.SurfaceGui.Enabled = false
	end
end

local function step(dt: number)
	if not fade or not next(shielded) then
		-- Leaving a match empties `shielded`, and every entry still in the view points at a gui on the
		-- map that is being torn down. Nothing rebuilds the view once we start returning here.
		table.clear(stepSet)
		return
	end
	if PerfMode.on() then
		if not perfStilled then
			perfStilled = true
			unlightAll()
		end
		return
	end
	perfStilled = false
	stepAccum += dt
	if stepAccum < STEP_INTERVAL then
		return
	end
	local elapsed = stepAccum
	stepAccum = 0
	table.clear(stepSet)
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

	-- Curved walls: fit each plate to the wall's nearest real surface point, facing the kart. The box cull
	-- rejects walls whose bounding box alone is out of reach, so the surface query and the extent probes
	-- only run for the handful nearby.
	for src, entry in proxies do
		local gui = entry.info.SurfaceGui
		if not src.Parent or boxDistance(src, pos) > REACH then
			gui.Enabled = false
			continue
		end
		local surface = src:GetClosestPointOnSurface(pos)
		local delta = pos - surface
		local dist = delta.Magnitude
		if dist > REACH or dist < 1e-3 then
			gui.Enabled = false
			continue
		end
		local normal = delta / dist
		local up = math.abs(normal.Y) > 0.99 and Vector3.xAxis or Vector3.yAxis
		local base = CFrame.lookAlong(surface, normal, up)

		probeParams.FilterDescendantsInstances = { src }
		local right, over = base.RightVector, base.UpVector
		local extR = surfaceExtent(src, surface, normal, right)
		local extL = surfaceExtent(src, surface, normal, -right)
		local extU = surfaceExtent(src, surface, normal, over)
		local extD = surfaceExtent(src, surface, normal, -over)

		entry.proxy.Size = Vector3.new(
			math.max(extL + extR, MIN_PLATE),
			math.max(extD + extU, MIN_PLATE),
			PROXY_THICKNESS
		)
		-- Seat the plate back half a thickness so DistanceFade's Front face lands flush on the surface,
		-- then slide it laterally to centre on the span the wall actually occupies.
		entry.proxy.CFrame = CFrame.lookAlong(surface - normal * (PROXY_THICKNESS * 0.5), normal, up)
			* CFrame.new((extR - extL) * 0.5, (extU - extD) * 0.5, 0)
		stepSet[entry.proxy] = { [Enum.NormalId.Front] = entry.info }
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
	-- Entering/leaving a match changes which arena's walls are ours, so re-scope on the view layer too.
	player:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(reconcile)

	RunService.Heartbeat:Connect(step)
end

return BarrierShieldController
