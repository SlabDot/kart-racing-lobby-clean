--!nonstrict
--@title: GarageShowroom
--[[@description:
	The kart garage's 3D scene: podium ring, kart placement, rise-reveal, turntable and render step.
	Owns the `pads` array and all scene/turntable state so KartShowcaseController stays a thin
	orchestrator (and under Luau's 200-local cap); the camera lives in GarageCamera.
]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local KartNamePlate = require(Controllers:WaitForChild("Shared"):WaitForChild("KartNamePlate"))

local Config = ReplicatedStorage.Config
local KartShopConfig = require(Config.KartShopConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local RarityConfig = require(Config.RarityConfig)

local GarageCamera = require(script.Parent:WaitForChild("GarageCamera"))
local GarageDriver = require(script.Parent:WaitForChild("GarageDriver"))
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))
local Data = require(script.Parent:WaitForChild("GarageData"))
local Log = require(ReplicatedStorage.Scripts.Log)

type Pad = {
	model: Model,
	rarity: string,
	rainbow: boolean,
	center: Vector3,
	baseHalfHeight: number,
	centerOffXZ: Vector3?,
	faceYaw: number,
	yawFix: number,
	outward: Vector3,
	back: number,
	camCF: CFrame,
	neon: { BasePart },
	decals: { [Instance]: number },
	kart: Model?,
	upper: Model?,
	upperOrigCF: CFrame?,
	isCentre: boolean, -- the legendary stand in the middle of the ring: no left/right, so no fixtures
	lights: { any }, -- LightGroups this stand colours: its two flanking fixtures, or the centre's own
	riseOffset: number, -- Upper Part's reveal Y offset
	kartOffset: number, -- the kart's own: lags riseOffset so the disc reads as lifting it
	riseYaw: number,
	riseStart: number?,
	riseDur: number?,
	riseSpin: number?, -- degrees this rise turns through; nil = Cfg.REVEAL_SPIN (an unlock turns further)
}

local GarageShowroom = {}

local roster: { any } = {}
local templatesFolder: Folder? = nil
local pads: { Pad } = {}

-- Locked-kart silhouette outlines. The Highlight is an occluded overlay, so it draws THROUGH ability
-- preview VFX and reads as an ugly coloured smear over the effect. We keep it on only while browsing
-- karts and switch it off for the duration of a preview (see setHighlightsEnabled).
local highlightsOn = true
-- Garage."Led Lights": one entry per fixture — its Lens parts, its Beam(s) and PointLight(s), and its
-- angle round the ring, so a pad can claim the nearest fixture on EACH side (neighbours deliberately
-- share the one between them, see flankingLights). All three surfaces take the tier colour: lighting
-- the lens and leaving the beam its authored cyan is what made a Legendary stand look half-painted.
type LightGroup = {
	angle: number,
	radius: number,
	lenses: { BasePart },
	beams: { Beam },
	points: { PointLight },
}
local lightGroups: { LightGroup } = {} -- the ring fixtures, one per stand-gap
local centreLights: { LightGroup } = {} -- the centre stand's own fixture (its arms sit over the podium)
local ringCentre = Vector3.zero -- resolved with the pads; flankingLights needs it after resolve
local nextLightCheck = 0 -- next os.clock() the step loop re-checks for late-streaming fixtures

-- A Beam's authored gradient, captured before anything tints it — re-reading Color after a tint would
-- bake that rarity in as the "original" and the ramp would drift a shade every resolve. Weak keys:
-- streaming hands us fresh Beams on the next visit and the old ones must not be held.
local beamBase: { [Beam]: ColorSequence } = setmetatable({}, { __mode = "k" }) :: any
local holder: Folder
local resolved = false
local denseCount = 0 -- pads[1..denseCount] are all present; S.index must stay inside this run

local spinAngle = 0
local previewOffset = CFrame.identity -- an ability preview can hop/move the kart despite the spin
-- A RESTING showpiece's idle motion (MiniMode's jiggle, Jump's hover). Its own channel rather than
-- sharing previewOffset: the two have different lifetimes (a piece idles while you browse, a preview
-- runs once), and PreviewKit.anim is latest-wins on a shared token, so one would cancel the other.
local idleOffset = CFrame.identity
local holdTimer = 0 -- counts down while a preview freezes the turntable facing the camera
local holdTarget = 0 -- the camera-facing yaw to ease toward while held
local dragging = false
local dragLastX = 0
local dragVel = 0
local rainbowT = 0
-- Last kart the garage driver was seated in. Tracked as (index, model) rather than index alone
-- because a SKIN swap replaces pad.kart in place, leaving the focus index untouched.
local driverFocus = -1
local driverKart: Model? = nil

-- Ease-out with a small overshoot (the platform pops just past rest, then settles) — the "coming up" feel.
local function easeOutBack(t: number): number
	local c1 = 1.70158
	local c3 = c1 + 1
	local u = t - 1
	return 1 + c3 * u * u * u + c1 * u * u
end

-- A damped landing: overshoots rest once, dips back, settles. easeOutBack has exactly ONE overshoot
-- and then stops dead, which at podium scale reads as the disc being placed by hand; a decaying
-- oscillation reads as something with weight arriving and settling.
local function easeSettle(t: number): number
	if t >= 1 then
		return 1
	end
	return 1 - math.exp(-6 * t) * math.cos(7.5 * t)
end

-- Plain decel, no overshoot — for the spin, which must not wind backwards at the end.
local function easeOutCubic(t: number): number
	local u = 1 - t
	return 1 - u * u * u
end

local function collectNeon(root: Instance): { BasePart }
	local out = {}
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") and d.Material == Enum.Material.Neon then
			table.insert(out, d)
		end
	end
	return out
end

-- A stand's coloured surfaces: its Neon (Round Lights, Led Spheres) plus the Base ring, which is the
-- one METAL piece authored as accent rather than structure — it ships in the room's cyan while the
-- Column and Trims are grey. Material can't tell those apart, so the Base goes by name; the podiums
-- were named for exactly this (see Garage.Podium.*.Lower Part).
local function collectTinted(root: Instance): { BasePart }
	local out = collectNeon(root)
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") and d.Name == "Base" and d.Material ~= Enum.Material.Neon then
			table.insert(out, d)
		end
	end
	return out
end

-- The "Kart Spawn" attachment the user placed to mark where the kart goes (usually under Upper Part,
-- sometimes Lower Part — search all descendants).
local function spawnAttachment(model: Model): Attachment?
	for _, d in model:GetDescendants() do
		if d:IsA("Attachment") and d.Name == "Kart Spawn" then
			return d :: Attachment
		end
	end
	return nil
end

local function upperOf(model: Model): Model?
	local u = model:FindFirstChild("Upper Part")
	return (u and u:IsA("Model")) and (u :: Model) or nil
end

local function topY(model: Model): number
	local y = -math.huge
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			y = math.max(y, d.Position.Y + d.Size.Y / 2)
		end
	end
	return y
end

-- Rest point the kart sits on: X/Z from the Kart Spawn attachment (placed by hand in the map), Y = the
-- Upper Part's top so the kart sits ON the platform. nil if the podium lacks either.
local function restCenter(model: Model): Vector3?
	local att = spawnAttachment(model)
	local upper = upperOf(model)
	if not att or not upper then
		return nil
	end
	-- An Upper Part whose parts haven't replicated yet tops out at -inf, which bakes an unusable
	-- camera CFrame into the pad. Treat it as "not here yet" rather than resolving garbage.
	local top = topY(upper)
	if top == -math.huge then
		return nil
	end
	local p = att.WorldPosition
	return Vector3.new(p.X, top, p.Z)
end

-- Fixtures are found by NEON + emitter class, not by name: the lens is the only part that takes a
-- colour and the housing beside it must stay its authored plastic. Angles are measured once here — the
-- ring never moves, and doing it per tint would be a dozen atan2s per frame on the rainbow path.
-- Reads ringCentre, so only call this once the pads have resolved theirs.
local function resolveLights()
	table.clear(lightGroups)
	table.clear(centreLights)
	local garage = Workspace:FindFirstChild("Garage", true)
	local ledFolder = garage and garage:FindFirstChild("Led Lights")
	if not ledFolder then
		return
	end
	for _, fixture in ledFolder:GetChildren() do
		local lenses = collectNeon(fixture)
		local beams: { Beam } = {}
		local points: { PointLight } = {}
		for _, d in fixture:GetDescendants() do
			if d:IsA("Beam") then
				if beamBase[d] == nil then
					beamBase[d] = d.Color
				end
				table.insert(beams, d)
			elseif d:IsA("PointLight") then
				table.insert(points, d)
			end
		end
		if #lenses > 0 or #beams > 0 or #points > 0 then
			local sum, n = Vector3.zero, 0
			for _, part in lenses do
				sum += part.Position
				n += 1
			end
			local mid = if n > 0 then sum / n else fixture:GetPivot().Position
			local flat = (mid - ringCentre) * Vector3.new(1, 0, 1)
			table.insert(lightGroups, {
				angle = math.atan2(flat.Z, flat.X),
				radius = flat.Magnitude,
				lenses = lenses,
				beams = beams,
				points = points,
			})
		end
	end
	-- The centre stand's fixture sits ON it, not out on the ring, so it has no angle worth measuring —
	-- split it out by radius rather than by name, the same way everything else here is found by what it
	-- IS. Anything inside 40% of the outermost fixture belongs to the middle.
	local outer = 0
	for _, g in lightGroups do
		outer = math.max(outer, g.radius)
	end
	for i = #lightGroups, 1, -1 do
		if lightGroups[i].radius < outer * 0.4 then
			table.insert(centreLights, table.remove(lightGroups, i) :: LightGroup)
		end
	end
end

local function ledFolder(): Instance?
	local garage = Workspace:FindFirstChild("Garage", true)
	return garage and garage:FindFirstChild("Led Lights")
end

-- Whether the fixtures need finding again. They get their OWN check rather than riding the pad latch:
-- `resolved` latches on the podium ring alone, and Led Lights streams in on its own schedule.
--
-- The count comparison is the important half. An EMPTY list was the obvious failure, but the one that
-- actually shipped was a PARTIAL one: the near half of the ring replicated with the podiums and the far
-- half arrived later, so the first resolve found 5 fixtures of 10, the list was non-empty and every
-- probe was alive — so nothing re-ran, and the missing five kept their authored cyan for the whole
-- visit (they never even got dimmed, which is what gave it away).
local function lightsStale(): boolean
	local folder = ledFolder()
	if not folder then
		return false -- nothing to find yet; don't churn
	end
	if #lightGroups + #centreLights ~= #folder:GetChildren() then
		return true -- more (or fewer) fixtures than we hold: streaming moved under us
	end
	for _, g in lightGroups do
		local probe: Instance? = g.lenses[1] or g.beams[1] or g.points[1]
		if not (probe and probe.Parent) then
			return true -- streamed out and back: these are dead instances, the live ones are new
		end
	end
	return false
end


local function resolvePads(): boolean
	-- A re-resolve (the ring was still streaming last time) drops every pad, so the karts a previous
	-- visit placed would be orphaned in the holder and build() would clone a second set on top.
	if next(pads) then
		GarageShowroom.detachDriver()
		for _, pad in pads do
			if pad.kart then
				pad.kart:Destroy()
			end
		end
	end
	table.clear(pads)
	table.clear(lightGroups)
	local garage = Workspace:FindFirstChild("Garage", true)
	local podiumFolder = garage and garage:FindFirstChild("Podium")
	-- SILENT on an empty room. This runs from ensureResolved, which awaitResolved polls ten times a
	-- second while the ring streams in, so "not here yet" spoke forty times per visit for a room that
	-- then opened fine. A ring that never completes is reported once, on the timeout below.
	if not podiumFolder then
		return false
	end
	-- Ring podiums (Podium1..Podium10) ordered by number; the legendary sits at the ring centre.
	local ringModels: { Model } = {}
	local centerModel: Model? = nil
	for _, m in podiumFolder:GetChildren() do
		if m:IsA("Model") then
			if m.Name:match("[Ll]egendary") then
				centerModel = m
			elseif m.Name:match("%d") then
				table.insert(ringModels, m)
			end
		end
	end
	table.sort(ringModels, function(a, b)
		return (tonumber(a.Name:match("(%d+)")) or 0) < (tonumber(b.Name:match("(%d+)")) or 0)
	end)
	if #ringModels == 0 then
		return false
	end
	-- Ring centre: the legendary piece if present, else the mean of the ring positions.
	local ringCenter: Vector3
	if centerModel and restCenter(centerModel) then
		ringCenter = restCenter(centerModel) :: Vector3
	else
		local sum, n = Vector3.zero, 0
		for _, m in ringModels do
			local c = restCenter(m)
			if c then
				sum += c
				n += 1
			end
		end
		ringCenter = if n > 0 then sum / n else Vector3.zero
	end
	ringCentre = ringCenter

	resolveLights()

	-- The single highest-rarity kart is the "legendary" and gets the centre podium; the rest fill
	-- the ring in roster order. pads[i] pairs 1:1 with roster[i] (build reads them together).
	local legendaryIdx: number? = nil
	local bestRank = -math.huge
	for i, desc in roster do
		local r = RarityConfig.rank(desc.Rarity)
		if r > bestRank then
			bestRank = r
			legendaryIdx = i
		end
	end

	local function makePad(model: Model, center: Vector3, outward: Vector3, back: number, isCentre: boolean?)
		-- We open in the BROWSE stage, so frame it pulled-back; setStage recomputes camCF when the
		-- player picks a kart and moves into CUSTOMISE.
		local camCF = GarageCamera.podiumCamera(center, outward, back + Cfg.OVERVIEW_ADD)
		-- Kart faces inward (toward the ring centre / camera side) for a consistent 3/4 presentation.
		-- placeKart pairs this with the template's `yawFix` so the BODY's true forward hits `inward`.
		local inward = -outward
		local faceYaw = math.atan2(inward.X, inward.Z)
		local upper = upperOf(model)
		return {
			model = model,
			rarity = "Common",
			rainbow = false,
			center = center,
			baseHalfHeight = 0,
			faceYaw = faceYaw,
			yawFix = 0,
			outward = outward,
			back = back,
			camCF = camCF,
			neon = collectTinted(model),
			isCentre = isCentre == true,
			lights = {}, -- build() claims the flanking fixtures; empty until then
			decals = {},
			kart = nil,
			upper = upper,
			upperOrigCF = upper and upper:GetPivot() or nil,
			riseOffset = 0,
			kartOffset = 0,
			riseYaw = 0,
		}
	end

	local nextRing = 1
	for i, _ in roster do
		if i == legendaryIdx and centerModel then
			local center = restCenter(centerModel)
			-- No radial "outward" for the centre piece: frame it from the +Z (entrance) side.
			if center then
				pads[i] = makePad(centerModel, center, Vector3.new(0, 0, -1), Cfg.CAM_BACK_CENTER, true)
			end
		else
			local model = ringModels[nextRing]
			nextRing += 1
			if not model then
				warn("[KartShowcase] more karts than ring podiums — some karts have no podium")
				break
			end
			local center = restCenter(model)
			if center then
				local flat = Vector3.new(center.X - ringCenter.X, 0, center.Z - ringCenter.Z)
				local outward = if flat.Magnitude > 0.01 then flat.Unit else Vector3.new(0, 0, 1)
				pads[i] = makePad(model, center, outward, Cfg.CAM_BACK)
			end
		end
	end
	-- pads pair 1:1 with roster and S.index addresses them, so only the CONTIGUOUS run from 1 is
	-- usable — a hole means that kart's index has no podium and every camera call for it no-ops.
	denseCount = 0
	for i = 1, #roster do
		if not pads[i] then
			break
		end
		denseCount = i
	end
	return denseCount > 0
end

-- Whether the ring resolved far enough to open on. Distinct from a COMPLETE resolve: a short ring is
-- still worth showing, an empty one isn't.
function GarageShowroom.isUsable(): boolean
	return denseCount > 0
end

-- Lazily resolve once the room is actually streamed in (can't do it at Init — the room is far from
-- spawn and StreamingEnabled means it isn't replicated to the client yet). Latches only on a FULL
-- ring: podiums stream in one by one, so an early partial resolve must stay retryable.
function GarageShowroom.ensureResolved(): boolean
	-- Leaving the zone drops the replication focus and the room streams back out, so on the next visit
	-- the pads point at dead instances while streaming hands us fresh ones. Re-resolve onto those.
	if resolved and not (pads[1] and pads[1].model.Parent) then
		resolved = false
	end
	if resolved then
		return true
	end
	resolvePads()
	resolved = denseCount >= #roster and #roster > 0
	return resolved
end

-- Block until the whole ring replicates, or `timeout` elapses. The server holds the room streamed in
-- (GarageStreaming, keyed off the Garage zone) but the round trip means it is not here yet when the
-- fade starts.
--
-- Latching on the FIRST successful resolve was the "garage opens but the camera never moves" bug:
-- the podiums stream in piecemeal, so a ring that was 3/10 replicated latched a sparse `pads` for the
-- rest of the session, and any focused index without a pad made every camera call a silent no-op —
-- HUD up, view still in the lobby. Never reproduced in Studio, where nothing streams.
--
-- On timeout we open on whatever arrived rather than refusing: a short ring beats no garage, and this
-- resolve stays unlatched so the next open can still complete it.
function GarageShowroom.awaitResolved(timeout: number): boolean
	local t0 = os.clock()
	local deadline = t0 + timeout
	while not GarageShowroom.ensureResolved() do
		if os.clock() >= deadline then
			warn(`[KartShowcase] ring incomplete after {timeout}s — {denseCount}/{#roster} podiums\n{GarageShowroom.diagnose()}`)
			return denseCount > 0
		end
		task.wait(0.1)
	end
	local ms = math.floor((os.clock() - t0) * 1000)
	if ms > 100 then -- instant when the podiums are Persistent; anything else means they streamed late
		Log.print(`[KartShowcase] ring resolved in {ms}ms ({denseCount} podiums)`)
	end
	return true
end

-- Why the ring didn't resolve, per podium. Worth the verbosity: a podium that streamed in WITHOUT its
-- "Kart Spawn" attachment is indistinguishable at runtime from one that never arrived, and both just
-- read as "no podium" — so a plain count never tells you which of the two you're looking at.
function GarageShowroom.diagnose(): string
	local garage = Workspace:FindFirstChild("Garage", true)
	local podiumFolder = garage and garage:FindFirstChild("Podium")
	if not podiumFolder then
		return `  Workspace.Garage={if garage then "found" else "MISSING"}, .Podium=MISSING`
	end
	local lines = { `  roster={#roster} usablePads={denseCount} podiumChildren={#podiumFolder:GetChildren()}` }
	for _, m in podiumFolder:GetChildren() do
		if m:IsA("Model") then
			local upper = upperOf(m)
			local n = 0
			if upper then
				for _, d in upper:GetDescendants() do
					if d:IsA("BasePart") then
						n += 1
					end
				end
			end
			local why = if not spawnAttachment(m)
				then "NO 'Kart Spawn' attachment"
				elseif not upper then "NO 'Upper Part'"
				elseif n == 0 then "'Upper Part' has no parts yet (still streaming)"
				else "ok"
			lines[#lines + 1] = `  {m.Name}: mode={m.ModelStreamingMode.Name} — {why}`
		end
	end
	return table.concat(lines, "\n")
end

-- Resolved server-side too (GarageStreaming) — keep the two in step if the podium is ever renamed.
function GarageShowroom.garageAnchor(): BasePart?
	local garage = Workspace:FindFirstChild("Garage", true)
	local podiumFolder = garage and garage:FindFirstChild("Podium")
	if not podiumFolder then
		return nil
	end
	local center = podiumFolder:FindFirstChild("Podium Legendary") or podiumFolder:FindFirstChildWhichIsA("Model")
	return center and center:FindFirstChildWhichIsA("BasePart", true) or nil
end

local function setDecalsHidden(pad: Pad, hidden: boolean)
	for d, original in pad.decals do
		(d :: any).Transparency = if hidden then 1 else original
	end
end

-- Locked karts render as a flat dark silhouette (Cfg.SHADOW_TINT): the SHAPE reads, but no
-- paint/decals/skin, so the kart stays a tease until it's bought. Applied AFTER applySkin.
-- A locked kart is a plain black shadow: solid fill, NO rim. The outline is drawn fully transparent
-- rather than merely black, because a Highlight's outline sits OUTSIDE the silhouette — even matched
-- to the fill it reads as a halo against the room instead of disappearing into it.
local LOCKED_FILL = Color3.fromRGB(0, 0, 0)

-- What a placed kart is WEARING, stamped on the model so a reopen can tell an identical lineup from a
-- changed one and skip re-cloning it. Cleared by the in-place repaints in GarageFocus, which change
-- the look without going back through placeKart.
local BUILD_ATTR = "GarageBuild"

function GarageShowroom.buildKey(kartId: string, skinId: string?, modelSkinId: string?): string
	return `{kartId}|{skinId or ""}|{modelSkinId or ""}|{GarageShowroom.lockedFor(kartId, modelSkinId)}`
end

-- A repaint that never went through placeKart (GarageFocus swaps a wrap onto the standing model)
-- leaves the kart wearing something its stamp does not name, so the next open must not keep it.
function GarageShowroom.markRestyled(kart: Model?)
	if kart then
		kart:SetAttribute(BUILD_ATTR, nil)
	end
end

-- Whether what the podium is about to SHOW is unowned: the kart itself, or the MODEL skin swapped onto
-- it — those are whole bodies, and rendering one before it's bought hands the product over, so the
-- silhouette is the tease. WRAPS are deliberately excluded: a paint is a colour, it reads as nothing at
-- all in silhouette, so an unowned one previews in full colour on the kart you own. "Default" is the
-- kart's own look, so it is always yours.
-- Lazy: GarageStock reaches back here through GarageState, so a top-level require closes that loop.
local function stock(): any
	return require(script.Parent:WaitForChild("GarageStock"))
end

function GarageShowroom.lockedFor(kartId: string, modelSkinId: string?): boolean
	-- ON THE HOURLY SHELF WINS OVER EVERYTHING BELOW. The shop's cards deep-link into this room to SHOW
	-- a skin, and a skin renders the whole body -- so whether the kart underneath is owned decides
	-- nothing about what is on screen. Silhouetting it here is how a player pressed a picture of a skin
	-- and arrived at a black shape. `offered` is not the question: it also asks whether they may buy it,
	-- which the parent-owned rule can refuse for something they are only looking at.
	if stock().skinOnShelf("ModelSkins", modelSkinId) then
		return false
	end
	-- ...and the same exception for the kart itself. The silhouette is for what you cannot get today;
	-- what the garage is actually SELLING this cycle is meant to be looked at, so it stands there in full.
	if Data.ownedKartSet()[kartId] ~= true and not stock().offered("Karts", kartId) then
		return true
	end
	return modelSkinId ~= nil and modelSkinId ~= "Default" and not Data.ownsModelSkin(modelSkinId)
		and not stock().offered("ModelSkins", modelSkinId)
end
local function applyShadow(model: Model)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.Color = Cfg.SHADOW_TINT
			d.Material = Enum.Material.SmoothPlastic
			-- Cleared with the rest of the surface detail: a wrap's MaterialVariant survives a plain
			-- Material write and would texture the silhouette it is meant to be hidden behind.
			d.MaterialVariant = ""
			d.Reflectance = 0
		elseif d:IsA("Decal") or d:IsA("Texture") then
			(d :: any).Transparency = 1
		elseif d:IsA("SurfaceAppearance") then
			d:Destroy()
		end
	end
end

local function placeKart(kartId: string, pad: Pad, skinId: string?, modelSkinId: string?): (Model?, number)
	if not templatesFolder then
		return nil, 0
	end
	-- A MODEL skin swaps the displayed template (e.g. Kart5's premium skin = the Kart8 model); the
	-- kart's own template is the fallback. Stats/gameplay stay the kart's — this is cosmetic only.
	local modelName = KartSkinConfig.modelFor(kartId, modelSkinId)
	local tmpl = KartSkinConfig.findTemplate(templatesFolder, modelName)
		or KartSkinConfig.findTemplate(templatesFolder, kartId)
	if not tmpl then
		return nil, 0
	end
	local owned = not GarageShowroom.lockedFor(kartId, modelSkinId)
	local model = tmpl:Clone()
	-- Templates ship without it; ability previews read the kart's identity off this (e.g. Rocket's
	-- gunner picks its per-kart animation set via KartId). Model skins keep the KART's id, not the
	-- swapped model's, so a skin still animates as its own kart.
	model:SetAttribute("KartId", kartId)
	-- Which ownership this model was BUILT for. The locked look is baked in below (parts recoloured,
	-- decals stripped, SurfaceAppearance destroyed), so it cannot be undone by toggling anything —
	-- refreshLocked compares this against live ownership to decide who needs placing again.
	model:SetAttribute("GarageLocked", not owned)
	model:SetAttribute(BUILD_ATTR, GarageShowroom.buildKey(kartId, skinId, modelSkinId))
	for _, d in model:GetDescendants() do
		-- Every baked Highlight goes, owned or not: the templates carry a contour outline for the track,
		-- and under the showroom lights it reads as a sticker traced round the kart. The only outline the
		-- ring wears is the locked silhouette added below.
		if d:IsA("Script") or d:IsA("LocalScript") or d:IsA("Humanoid") or d:IsA("Highlight") then
			d:Destroy()
		elseif d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		end
	end
	KartShopConfig.applySkin(model, skinId)
	-- Your own name on the plate, so the podium shows the kart as you'll actually race it. Skipped on a
	-- LOCKED kart: that look is a flat silhouette and a crisp name on it breaks the one thing it says.
	if owned then
		KartNamePlate.apply(model, Players.LocalPlayer.DisplayName)
	end
	if not owned then
		applyShadow(model)
		local hl = Instance.new("Highlight")
		hl.DepthMode = Enum.HighlightDepthMode.Occluded
		hl.FillColor = LOCKED_FILL
		hl.FillTransparency = 0
		hl.OutlineColor = LOCKED_FILL
		hl.OutlineTransparency = 1
		hl.Adornee = model
		hl.Parent = model
	end
	-- Orient by the Body — the kart's TRUE forward is -Body.RightVector (local -X), the same reference
	-- the game drives it by, so the showroom pose matches how you'll race it. Pivoting on the bounding
	-- box (PrimaryPart = nil) instead let each template's arbitrary box rotation leak in, which faced
	-- the karts every which way (only the ones whose box happened to align looked right).
	local body = model:FindFirstChild("Body", true)
	if body and body:IsA("BasePart") then
		model.PrimaryPart = body :: BasePart
	end
	model.Parent = holder
	-- PivotTo orients the model by its baked WorldPivot, which sits at an arbitrary yaw vs. the Body.
	-- Measure that offset once so the pose is driven by the BODY, not the pivot — otherwise a template
	-- whose pivot is turned the other way (Kart5) renders 180° reversed.
	if body then
		local fwd = -(model:GetPivot():ToObjectSpace(body.CFrame)).RightVector
		pad.yawFix = math.atan2(fwd.X, fwd.Z)
	else
		pad.yawFix = 0
	end
	-- Level + face inward at the podium, then measure how far the pivot sits above the kart's underside
	-- so we can ground it on the platform top (the render loop re-applies this as baseHalfHeight).
	model:PivotTo(CFrame.new(pad.center) * CFrame.Angles(0, pad.faceYaw - pad.yawFix, 0))
	local bcf, size = model:GetBoundingBox()
	local liftToGround = model:GetPivot().Position.Y - (bcf.Position.Y - size.Y / 2)
	local pos = Vector3.new(pad.center.X, pad.center.Y + liftToGround, pad.center.Z)
	model:PivotTo(CFrame.new(pos) * CFrame.Angles(0, pad.faceYaw - pad.yawFix, 0))
	-- The pivot isn't the kart's visual centre, so placing it on pad.center shoves the kart to one side.
	-- Record the bbox centre in the PIVOT's frame (what the render loop rotates by); the render loop
	-- offsets by it so the VISIBLE kart stays centred (and doesn't orbit) while the turntable spins.
	local off = model:GetPivot():PointToObjectSpace(model:GetBoundingBox().Position)
	pad.centerOffXZ = Vector3.new(off.X, 0, off.Z)
	-- Returned at S=1, because the render loop re-grounds as `lift * GetScale()` for the Giant/Mini
	-- previews. A template built by scaling it in Studio ships a baked Scale that is NOT 1 (the Truck
	-- is 1.211, the Skate 0.12) while its parts are already at final size, so handing the measured lift
	-- back raw squared that factor in — the Truck hovered 0.9 studs over the podium, the Skate sank.
	return model, liftToGround / model:GetScale()
end
GarageShowroom.placeKart = placeKart

local function tintNeon(neon: { BasePart }, color: Color3)
	for _, r in neon do
		r.Color = color
	end
end

-- Re-hue an authored beam gradient: keep its keypoint TIMES and its bright-to-dim falloff, swap only
-- the hue. Scaling each stop by its brightness relative to the brightest is what preserves the taper —
-- a flat ColorSequence.new(color) throws the artist's ramp away and the beam reads as a solid bar.
local function rehue(base: ColorSequence, color: Color3): ColorSequence
	local peak = 0
	for _, k in base.Keypoints do
		peak = math.max(peak, k.Value.R, k.Value.G, k.Value.B)
	end
	if peak <= 0 then
		return ColorSequence.new(color)
	end
	local keys: { ColorSequenceKeypoint } = {}
	for _, k in base.Keypoints do
		local f = math.max(k.Value.R, k.Value.G, k.Value.B) / peak
		table.insert(keys, ColorSequenceKeypoint.new(k.Time, Color3.new(color.R * f, color.G * f, color.B * f)))
	end
	return ColorSequence.new(keys)
end

local function ownsLight(pad: Pad?, g: LightGroup): boolean
	if not pad then
		return false
	end
	for _, owned in pad.lights do
		if owned == g then
			return true
		end
	end
	return false
end

-- A fixture is lens + beam + point light: colour all three or the tier only half-lands.
local function tintLights(groups: { LightGroup }, color: Color3)
	for _, g in groups do
		tintNeon(g.lenses, color)
		for _, l in g.points do
			l.Color = color
		end
		for _, b in g.beams do
			local base = beamBase[b]
			if base then
				b.Color = rehue(base, color)
			end
		end
	end
end

local DIM_LIGHT = Color3.fromRGB(40, 44, 60) -- unclaimed fixture / empty stand, same dim as a bare podium

-- A stand wears the tier of what is STANDING ON IT: an equipped (or previewed) kart skin outranks the
-- kart's own, so a Common kart in a Legendary skin lights its podium legendary. KART skins only —
-- ability and ability-skin tiers belong to the ability rail, not to the thing on the podium. PAINT
-- skins are excluded too: they're a colour, and KartSkinConfig gives a Rarity only to model skins.
local function shownRarity(kartId: string, modelSkinId: string?, fallback: string): string
	if type(modelSkinId) == "string" and modelSkinId ~= "" and modelSkinId ~= "Default" then
		local skin = KartSkinConfig.skinById(kartId, modelSkinId)
		if skin and type(skin.Rarity) == "string" and skin.Rarity ~= "" then
			return skin.Rarity
		end
	end
	return fallback
end

-- The two fixtures flanking `pos`: the nearest one each way around the ring. A fixture sits BETWEEN
-- two podiums, so both claim it — that shared light is the seam between two rarities, and leaving it
-- to one owner is what would put a dark gap between every pair of stands. Whoever is built last wins
-- the shared one; with the ring built in roster order that is stable frame to frame.
local function flankingLights(pos: Vector3): { LightGroup }
	local out: { LightGroup } = {}
	local a = math.atan2(pos.Z - ringCentre.Z, pos.X - ringCentre.X)
	local cw, ccw, dCw, dCcw = nil, nil, math.huge, math.huge
	for _, g in lightGroups do
		-- Signed shortest way round, -pi..pi: positive is one way about the ring, negative the other.
		local d = (g.angle - a + math.pi * 3) % (math.pi * 2) - math.pi
		if d >= 0 then
			if d < dCcw then dCcw, ccw = d, g end
		elseif -d < dCw then
			dCw, cw = -d, g
		end
	end
	for _, g in { ccw, cw } do
		if g then
			table.insert(out, g)
		end
	end
	return out
end

-- Re-find the fixtures and hand every stand its pair again. Separate from build() because fixtures can
-- arrive while the garage is already open, and a stand is only linked to its pair at claim time.
-- Defined here, below tintLights/flankingLights, because it calls them: declared above, they would be
-- nil globals inside it and this would fail the first time streaming was late.
local function relinkLights()
	resolveLights()
	for _, g in lightGroups do
		tintLights({ g }, DIM_LIGHT) -- dark until a stand claims it below
	end
	for _, pad in pads do
		pad.lights = if pad.isCentre then centreLights else flankingLights(pad.center)
		if pad.kart then -- an empty stand leaves its share dark for the neighbour to light
			tintLights(pad.lights, RarityConfig.color(pad.rarity))
		end
	end
end

-- Park the driver before a caller destroys a pad kart out from under it; step() re-seats it once the
-- replacement is placed.
function GarageShowroom.detachDriver()
	GarageDriver.detach()
	driverFocus, driverKart = -1, nil
end

-- Colour a stand + the fixtures it owns from an EXPLICIT tier. The same podium shows karts on one tab
-- and abilities on the other, so the tier under the lights is whatever the panel is currently about —
-- a Mythic ability skin turns its stand Mythic exactly like a Mythic kart skin does.
function GarageShowroom.setRarity(pad: Pad, rarity: string)
	pad.rarity = rarity
	pad.rainbow = RarityConfig.isRainbow(rarity)
	local color = RarityConfig.color(rarity)
	tintNeon(pad.neon, color)
	tintLights(pad.lights, color)
end

-- The KART side's answer: an equipped or previewed kart skin outranks the kart's own tier. Public
-- because the skin rail swaps what is on a pad without rebuilding the ring
-- (GarageFocus.replaceModelSkin) and the podium has to follow the preview — that is how you see a
-- skin's tier before buying it.
function GarageShowroom.applyRarity(pad: Pad, kartId: string, modelSkinId: string?, fallback: string?)
	GarageShowroom.setRarity(pad, shownRarity(kartId, modelSkinId, fallback or pad.rarity))
end

-- Public so the info card can name the same tier the lights are showing: a Legendary kart wearing an
-- Admin skin has to read ADMIN in both places.
GarageShowroom.shownRarity = shownRarity

-- Blow the stand out to white and let it fall back to the tier it is already wearing — the unlock's
-- light. Driven from step() rather than its own loop so it lands AFTER the rainbow tint each frame;
-- on its own it would be overwritten mid-flash on any Mythic stand.
local flashPad: Pad? = nil
local flashStart, flashDur = 0, 0

function GarageShowroom.flashStand(pad: Pad, dur: number)
	flashPad, flashStart, flashDur = pad, os.clock(), math.max(dur, 0.05)
end

function GarageShowroom.clearFlash()
	local p = flashPad
	flashPad = nil
	if p then
		GarageShowroom.setRarity(p, p.rarity)
	end
end

-- Kill the lights on every stand EXCEPT this one, so the unlocked item is the only lit thing in the
-- room. The cut is instant (a room going dark should not fade); coming back is eased from step(), and
-- `release` starts that — a blackout with no release would leave the ring dark for the whole visit.
local spotPad: Pad? = nil
local spotReleased: number? = nil

local function tintStand(pad: Pad, color: Color3)
	tintNeon(pad.neon, color)
	tintLights(pad.lights, color)
end

function GarageShowroom.spotlight(pad: Pad?)
	spotPad, spotReleased = pad, nil
	if not pad then
		for _, p in pads do
			if p.kart then
				GarageShowroom.setRarity(p, p.rarity)
			else
				tintStand(p, DIM_LIGHT)
			end
		end
		return
	end
	for _, p in pads do
		if p ~= pad then
			tintStand(p, DIM_LIGHT)
		end
	end
end

function GarageShowroom.releaseSpotlight()
	if spotPad and not spotReleased then
		spotReleased = os.clock()
	end
end

function GarageShowroom.build()
	holder.Parent = Workspace -- back from the park (see clear)
	highlightsOn = true -- a fresh build = back to browsing; never inherit a preview's "off" state
	GarageShowroom.detachDriver()
	-- Led Lights can arrive after the ring latched, or come back as fresh instances after a stream-out,
	-- so re-ask on every open rather than trusting the resolve.
	if lightsStale() then
		resolveLights()
		if #lightGroups == 0 then
			warn("[KartShowcase] Garage['Led Lights'] has no ring fixtures — the stand lights stay unlit")
		end
	end
	-- Every fixture starts dark and only an OCCUPIED stand lights it, so an empty one can't fight its
	-- neighbour for the light they share — order of the loop below stops mattering.
	for _, g in lightGroups do
		tintLights({ g }, DIM_LIGHT)
	end
	for i, pad in pads do
		-- The centre stand is equidistant from every ring fixture, so "left/right" is meaningless there
		-- (its angle is atan2 of two near-zero offsets, which pointed it at whichever fixture rounding
		-- favoured). It owns the fixture standing over it instead -- outright, since nothing else can
		-- reach it.
		pad.lights = if pad.isCentre then centreLights else flankingLights(pad.center)
		local desc = roster[i]
		if not desc then
			if pad.kart then
				pad.kart:Destroy()
				pad.kart = nil
			end
			tintNeon(pad.neon, DIM_LIGHT) -- empty stand: dim
			pad.rainbow = false
			continue
		end
		local skin = Data.equippedSkinOf(desc.Id)
		local modelSkin = Data.equippedModelSkinOf(desc.Id)
		-- Parked from the last visit wearing exactly this: keep it. Re-cloning the ring is the single
		-- most expensive thing an open does (measured ~90-170ms for nine karts, nearly all of it the
		-- parent into Workspace), and most opens change nothing about it.
		local kept = pad.kart and pad.kart.Parent == holder
			and pad.kart:GetAttribute(BUILD_ATTR) == GarageShowroom.buildKey(desc.Id, skin, modelSkin)
		if not kept then
			if pad.kart then
				pad.kart:Destroy()
			end
			pad.kart, pad.baseHalfHeight = placeKart(desc.Id, pad, skin, modelSkin)
		end
		GarageShowroom.applyRarity(pad, desc.Id, modelSkin, desc.Rarity or "Common")
		setDecalsHidden(pad, true)
	end
end

-- Re-place any kart whose placed-for ownership no longer matches the truth. Buying one kart, or a
-- /lock, changes ownership for the WHOLE lineup, and the old code only ever re-placed the focused pad
-- — so the rest of the ring kept the look it was built with: full-colour karts the player no longer
-- owned, with the driver (which re-checks on every seat) correctly blacked out beside them.
-- Only mismatched pads are rebuilt, so buying one kart doesn't re-clone the other ten.
-- `focusIndex` + its displayed skins are passed in because the FOCUSED pad may be previewing a
-- selection that differs from what is equipped (that is how a locked skin is reached to buy it).
-- Re-deriving it from equipped data here would silently throw that preview away. `focusSkin` no longer
-- feeds the lock decision (wraps don't lock a kart) — it is the paint a rebuilt kart is re-dressed in.
function GarageShowroom.refreshLocked(focusIndex: number?, focusSkin: string?, focusModelSkin: string?): boolean
	local rebuilt = false
	for i, pad in pads do
		local desc = roster[i]
		if desc and pad.kart then
			local placedLocked = pad.kart:GetAttribute("GarageLocked") == true
			local skin = if i == focusIndex then focusSkin else Data.equippedSkinOf(desc.Id)
			local modelSkin = if i == focusIndex then focusModelSkin else Data.equippedModelSkinOf(desc.Id)
			-- Compared against the same rule placeKart used: a pad is only rebuilt when what it is
			-- WEARING changed lock state, not merely when the kart's ownership did.
			local wantLocked = GarageShowroom.lockedFor(desc.Id, modelSkin)
			if placedLocked ~= wantLocked then
				if not rebuilt then
					GarageShowroom.detachDriver() -- re-seats itself on the next step, onto whatever survives
					rebuilt = true
				end
				pad.kart:Destroy()
				pad.kart, pad.baseHalfHeight = placeKart(desc.Id, pad, skin, modelSkin)
			end
		end
	end
	if rebuilt then
		GarageShowroom.applyFocusVisibility()
	end
	return rebuilt
end

-- Closing PARKS the ring rather than tearing it down: the karts stay built, the holder just leaves the
-- DataModel, so nothing renders and the next open re-attaches instead of re-cloning nine models. What
-- each kart is wearing is stamped on it (BUILD_ATTR), so build() still replaces the ones that went
-- stale while we were away -- a kart bought, a paint equipped, a model skin changed.
function GarageShowroom.clear()
	-- Not clearFlash/releaseSpotlight: build() re-tints the whole ring on the next visit.
	flashPad, spotPad, spotReleased = nil, nil, nil
	GarageDriver.clear()
	driverFocus, driverKart = -1, nil
	for _, pad in pads do
		-- Snap the Upper Part back to rest in case we closed mid-reveal.
		pad.riseStart = nil
		pad.riseOffset = 0
		pad.kartOffset = 0
		pad.riseYaw = 0
		if pad.upper and pad.upperOrigCF then
			pad.upper:PivotTo(pad.upperOrigCF)
		end
		setDecalsHidden(pad, false)
	end
	holder.Parent = nil
end

-- Drop `pad` (its Upper Part + the kart riding it) to Cfg.RISE_DROP and start it easing back up over
-- `dur` with the settling spin. step() animates it via riseStart/riseDur; used for the open cascade
-- (staggered via `delay`) and re-fired fast on every kart switch.
function GarageShowroom.triggerRise(pad: Pad, dur: number, delay: number?, spinDeg: number?)
	pad.riseDur = dur
	pad.riseStart = os.clock() + (delay or 0)
	pad.riseOffset = Cfg.RISE_DROP
	pad.kartOffset = Cfg.RISE_DROP
	pad.riseSpin = spinDeg or Cfg.REVEAL_SPIN
	pad.riseYaw = math.rad(pad.riseSpin)
	if pad.upper and pad.upperOrigCF then
		pad.upper:PivotTo(CFrame.new(0, Cfg.RISE_DROP, 0) * pad.upperOrigCF
			* CFrame.Angles(0, pad.riseYaw * Cfg.RISE_DISC_SPIN_SHARE, 0))
	end
end

function GarageShowroom.triggerRiseAll(dur: number, stagger: number)
	for i, p in pads do
		GarageShowroom.triggerRise(p, dur, (i - 1) * stagger)
	end
end

-- Keep the whole lineup visible so the background karts read too: owned ones in full colour, locked
-- ones as their shadowed silhouette (Highlight on). Ownership does the distinguishing, not focus — the
-- camera just frames the selected pad. Nothing is ghosted.
function GarageShowroom.applyFocusVisibility()
	for _, pad in pads do
		if pad.kart then
			for _, d in pad.kart:GetDescendants() do
				if d:IsA("BasePart") or d:IsA("Decal") or d:IsA("Texture") then
					(d :: any).LocalTransparencyModifier = 0
				end
			end
			local hl = pad.kart:FindFirstChildOfClass("Highlight")
			if hl then
				hl.Enabled = highlightsOn
			end
		end
	end
	GarageDriver.setLockedEnabled(highlightsOn) -- outline only; the driver's baked tint follows the kart's
end

-- Toggle every locked-kart silhouette. Off while an ability preview plays (the outline is occluded, so
-- it bleeds through the effect VFX); back on when we return to browsing karts.
function GarageShowroom.setHighlightsEnabled(on: boolean)
	highlightsOn = on
	for _, pad in pads do
		if pad.kart then
			local hl = pad.kart:FindFirstChildOfClass("Highlight")
			if hl then
				hl.Enabled = on
			end
		end
	end
	GarageDriver.setLockedEnabled(on)
end

-- Place a pad's kart ON its podium top, spun by `spin` and posed by `preview`. Grounding tracks the
-- kart's scale (Giant grows below / Mini floats above) and its live rise offset; the XZ body offset is
-- recomputed from the current spin so the kart turns in place instead of orbiting its off-centre pivot.
local function positionKart(pad: Pad, spin: number, preview: CFrame)
	local kart = pad.kart
	if not kart then
		return
	end
	local groundedY = pad.center.Y + pad.baseHalfHeight * kart:GetScale() + pad.kartOffset
	local rot = CFrame.Angles(0, pad.faceYaw + spin + pad.riseYaw - pad.yawFix, 0)
	local worldOff = rot:VectorToWorldSpace(pad.centerOffXZ or Vector3.zero)
	local base = CFrame.new(pad.center.X - worldOff.X, groundedY, pad.center.Z - worldOff.Z)
	kart:PivotTo(base * rot * preview)
end

-- Per-frame scene tick; the caller drives this from RenderStepped.
function GarageShowroom.step(focusIndex: number, dt: number)
	rainbowT += dt
	local now = os.clock()
	for _, p in pads do
		-- THREE channels on their own curves, deliberately out of step. Driving the disc, the kart and
		-- the spin off one shared ease moved them as a single welded object, which is what made the
		-- reveal feel mechanical: the platform lifts first, the kart follows a beat later as though the
		-- disc were carrying it, and the spin keeps decelerating after both have landed (follow-through).
		if p.riseStart and p.upper and p.upperOrigCF then
			local elapsed = now - p.riseStart
			local dur = p.riseDur or Cfg.RISE_TIME
			local tDisc = math.clamp(elapsed / dur, 0, 1)
			local tKart = math.clamp((elapsed - Cfg.RISE_KART_LAG) / dur, 0, 1)
			local tSpin = math.clamp(elapsed / (dur * Cfg.RISE_SPIN_STRETCH), 0, 1)
			p.riseOffset = Cfg.RISE_DROP * (1 - easeSettle(tDisc))
			-- The kart rests ON the disc, so its lagged offset is clamped to never fall BELOW the disc's
			-- — unclamped it trails ~5 studs during the fast part of the lift and is drawn buried inside
			-- the platform. Clamped, the kart rides the disc up, carries a little past it at the top, and
			-- drops back onto it: the lag turns into a landing instead of a clipping bug.
			p.kartOffset = math.max(Cfg.RISE_DROP * (1 - easeSettle(tKart)), p.riseOffset)
			p.riseYaw = math.rad(p.riseSpin or Cfg.REVEAL_SPIN) * (1 - easeOutCubic(tSpin))
			-- The platform turns only a fraction of the kart's spin, so the kart out-turns the furniture
			-- it is standing on instead of the pair rotating as one welded piece.
			p.upper:PivotTo(CFrame.new(0, p.riseOffset, 0) * p.upperOrigCF
				* CFrame.Angles(0, p.riseYaw * Cfg.RISE_DISC_SPIN_SHARE, 0))
			if tSpin >= 1 and tKart >= 1 then
				p.riseStart = nil
				p.riseOffset = 0
				p.kartOffset = 0
				p.riseYaw = 0
				p.upper:PivotTo(p.upperOrigCF)
			end
		end
	end
	local pad = pads[focusIndex]
	if pad and pad.kart then
		if dragging then
			-- spin is driven by the cursor; nothing to add here
		elseif holdTimer > 0 then
			holdTimer -= dt
			spinAngle += (holdTarget - spinAngle) * math.min(dt * 8, 1) -- ease to face the camera, hold
		else
			spinAngle += dt * Cfg.SPIN_SPEED + dragVel -- carry any drag momentum
			dragVel *= 0.9
		end
		positionKart(pad, spinAngle, previewOffset * idleOffset)
	end
	-- Every OTHER pad's kart still tracks its own rise to rest, facing forward (no spin/preview). Without
	-- this a fast switch leaves the kart we just left frozen mid-rise (its disc keeps rising, the kart
	-- doesn't) — visible now that the whole background lineup is shown.
	for _, p in pads do
		if p ~= pad and p.kart then
			positionKart(p, 0, CFrame.identity)
		end
	end
	-- Fixtures keep streaming in while the garage is open, and a stand is only linked to its pair at
	-- claim time — so watch for the count moving and re-link. Polled at 2Hz rather than per frame: it
	-- is one GetChildren, and streaming lands on its own schedule, not on ours.
	if os.clock() >= nextLightCheck then
		nextLightCheck = os.clock() + 0.5
		if lightsStale() then
			relinkLights()
		end
	end
	for _, p in pads do
		if p.rainbow then
			local c = RarityConfig.rainbowColor(rainbowT)
			tintNeon(p.neon, c)
			-- tintLights, NOT tintNeon: pad.lights holds fixture GROUPS, and handing those to a
			-- BasePart loop just wrote a `Color` field onto each table — no error, no light.
			--
			-- A fixture answers to two stands and this runs every frame, so an unfocused Mythic
			-- neighbour would otherwise repaint the lights of the stand being looked at as fast as its
			-- own tier could set them. A focused stand holds its two outright; the Mythic keeps the rest.
			for _, g in p.lights do
				if p == pad or not ownsLight(pad, g) then
					tintLights({ g }, c)
				end
			end
		end
	end
	-- Re-asserted every frame while it holds, not written once: the rainbow loop above repaints its
	-- stands unconditionally, and a Mythic neighbour would otherwise light itself back up mid-blackout.
	if spotPad then
		local e = if spotReleased then (now - spotReleased) / Cfg.Unlock.SPOT_RESTORE else 0
		if e >= 1 then
			spotPad, spotReleased = nil, nil
			for _, p in pads do
				if p.kart then
					GarageShowroom.setRarity(p, p.rarity)
				else
					tintStand(p, DIM_LIGHT)
				end
			end
		else
			for _, p in pads do
				if p ~= spotPad then
					local lit = if p.kart then RarityConfig.color(p.rarity) else DIM_LIGHT
					tintStand(p, DIM_LIGHT:Lerp(lit, e * e))
				end
			end
		end
	end
	if flashPad then
		local t = (now - flashStart) / flashDur
		if t >= 1 or not flashPad.model.Parent then
			GarageShowroom.clearFlash()
		else
			-- Squared, so the white holds a beat before it drops into the tier rather than ramping off
			-- linearly from the frame it lands.
			local c = Color3.new(1, 1, 1):Lerp(RarityConfig.color(flashPad.rarity), t * t)
			tintNeon(flashPad.neon, c)
			tintLights(flashPad.lights, c)
		end
	end
	-- Gentle idle drift around the hero shot (GarageCamera no-ops until the dolly-in lands and while
	-- the exit is in flight, so CameraKit's pop isn't fought).
	if pad then
		GarageCamera.drift(pad.camCF, dt)
	end

	-- Re-seat the driver when the focus moves or the focused model is swapped for a skin. Only the
	-- focused kart gets one — there's a single rig, and it's the only kart the camera is on.
	local focusKart = if pad then pad.kart else nil
	if focusIndex ~= driverFocus or focusKart ~= driverKart then
		driverFocus, driverKart = focusIndex, focusKart
		local entry = roster[focusIndex]
		if focusKart and entry then
			GarageDriver.show(focusKart, entry.Id)
		end
	end
	GarageDriver.step() -- after positionKart, so the driver sits on this frame's pose, not last frame's
end

-- Drag-to-rotate the focused kart (mouse/touch); the caller guards `open` + `gameProcessed`.
function GarageShowroom.beginDrag(x: number)
	dragging = true
	dragLastX = x
	dragVel = 0
end

function GarageShowroom.updateDrag(x: number)
	if not dragging then
		return
	end
	local d = x - dragLastX
	dragLastX = x
	local turn = -d * Cfg.DRAG_TURN_PER_PX
	spinAngle += turn
	dragVel = turn -- momentum carried after release
	holdTimer = 0 -- the user has taken control; drop any face-hold
end

function GarageShowroom.endDrag()
	dragging = false
end

-- Freeze the turntable for `dur` seconds, easing the kart toward `yawOffsetDeg` (0 = head-on) so a
-- directional ability preview reads. Normalize the spin to [-pi, pi] first so it's a short turn.
function GarageShowroom.holdFacing(dur: number, yawOffsetDeg: number?)
	spinAngle = (spinAngle + math.pi) % (2 * math.pi) - math.pi
	holdTarget = math.rad(yawOffsetDeg or 0)
	holdTimer = dur
end

function GarageShowroom.resetTurntable()
	spinAngle = 0
	dragVel = 0
	previewOffset = CFrame.identity
	idleOffset = CFrame.identity
end

function GarageShowroom.setPreviewOffset(cf: CFrame?)
	previewOffset = cf or CFrame.identity
end

-- The resting-showpiece channel (see idleOffset). Driven per frame by AbilityPreviews' kit.idle,
-- which releases it the moment the piece is destroyed.
function GarageShowroom.setIdleOffset(cf: CFrame?)
	idleOffset = cf or CFrame.identity
end

-- Called on close, to clear a leftover ability-preview pose + face-hold.
function GarageShowroom.clearPreviewPose()
	previewOffset = CFrame.identity
	idleOffset = CFrame.identity
	holdTimer = 0
end

function GarageShowroom.pad(i: number): Pad?
	return pads[i]
end

function GarageShowroom.firstPadIndex(): number?
	return if denseCount > 0 then 1 else nil
end

function GarageShowroom.kart(i: number): Model?
	local p = pads[i]
	return p and p.kart
end

-- The usable run, not #pads: a short ring leaves holes, and `#` on a sparse array is undefined.
function GarageShowroom.count(): number
	return denseCount
end

-- The roster can GROW mid-session (a kart handed over by an admin), and `resolved` latches on
-- denseCount >= #roster -- so a ring that was complete for the old list would short-circuit
-- ensureResolved and leave the new kart's index without a podium. Unlatch and let it re-resolve.
function GarageShowroom.setRoster(r: { any })
	roster = r
	resolved = false
end

-- Bind the kart templates + a live holder for the placed karts (deferred to Start, like the old
-- inline setup, so the module require itself doesn't block on WaitForChild).
function GarageShowroom.init()
	templatesFolder = ReplicatedStorage:WaitForChild("KartTemplates", 10) :: Folder?
	holder = Instance.new("Folder")
	holder.Name = "KartShowcaseLive"
	holder.Parent = Workspace
end

return GarageShowroom
