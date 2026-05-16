--[[
	GodStage — two physical god altars at the centre of the lobby.

	One altar at world-local X=-60, another at X=+60, both on the Z line of
	`Config.Arena.PodiumOrigin`. Each has a stone base + pillar + orb on
	top. Inactive: dim grey orb, empty plaque. Active (during a `spacegod`
	round): the orb glows in the rolled god's colour, the plaque displays
	the god's name + rolled offer label.

	See `docs/tft/space-gods.md` § Physical arena for the design.

	Public:
	  Build(parent, originCFrame)          — one-shot at boot. Stores refs.
	  Show({ godA, godB })                  — light up; each entry is
	                                          { godId, godName, title,
	                                            color = {r,g,b} (0..1),
	                                            icon, offerLabel }
	  Hide()                                — dim orbs, clear plaques.
--]]

local GodStage = {}

local ALTAR_X         = 60      -- abs X offset from origin for each altar
local BASE_SIZE       = Vector3.new(14, 4, 14)
local PILLAR_SIZE     = Vector3.new(6, 22, 6)
local ORB_SIZE        = Vector3.new(8, 8, 8)
local PLAQUE_SIZE     = Vector3.new(12, 2.5, 0.2)

-- Shared voting platform: a wide disc players teleport to during spacegod
-- rounds. They walk their LL toward one of the two altars to vote.
local PLATFORM_RADIUS    = 80
local PLATFORM_THICKNESS = 1.5
local SPAWN_COUNT        = 8        -- one per arena slot
local SPAWN_ARC_RADIUS   = 30       -- LLs spawn on an arc at this distance from origin
local VOTE_INSET         = 10       -- vote anchor sits this far inward from each altar
local VOTE_CLAIM_RADIUS  = 14       -- LL within this XZ distance counts as a vote

local altars = {}    -- 1-indexed: { base, pillar, orb, light, plaqueLabel, godLabel }
local spawnPositions = {}    -- [slotIndex] = Vector3 on the platform
local voteAnchors = {}       -- [1|2] = invisible Part tagged GodAltarIndex
local platformTopY = nil     -- world Y of the platform's walkable surface

local function buildAltar(parent, originCFrame, sideSign)
	local model = Instance.new("Model")
	model.Name = sideSign < 0 and "GodAltar_A" or "GodAltar_B"

	local localX = sideSign * ALTAR_X

	-- Base slab.
	local base = Instance.new("Part")
	base.Name = "Base"
	base.Anchored = true
	base.Material = Enum.Material.Slate
	base.Color = Color3.fromRGB(70, 72, 88)
	base.Size = BASE_SIZE
	base.CFrame = originCFrame * CFrame.new(localX, BASE_SIZE.Y / 2, 0)
	base.Parent = model

	-- Pillar.
	local pillar = Instance.new("Part")
	pillar.Name = "Pillar"
	pillar.Anchored = true
	pillar.Material = Enum.Material.Marble
	pillar.Color = Color3.fromRGB(120, 124, 144)
	pillar.Size = PILLAR_SIZE
	pillar.CFrame = originCFrame * CFrame.new(localX, BASE_SIZE.Y + PILLAR_SIZE.Y / 2, 0)
	pillar.Parent = model

	-- Orb (the god).
	local orb = Instance.new("Part")
	orb.Name = "Orb"
	orb.Anchored = true
	orb.CanCollide = false
	orb.Shape = Enum.PartType.Ball
	orb.Material = Enum.Material.Neon
	orb.Color = Color3.fromRGB(60, 64, 80)  -- inactive grey
	orb.Transparency = 0.15
	orb.Size = ORB_SIZE
	orb.CFrame = originCFrame * CFrame.new(
		localX,
		BASE_SIZE.Y + PILLAR_SIZE.Y + ORB_SIZE.Y / 2,
		0
	)
	orb.Parent = model

	-- PointLight inside the orb — disabled until Show() lights it up.
	local light = Instance.new("PointLight")
	light.Name = "GodLight"
	light.Range = 0
	light.Brightness = 0
	light.Color = Color3.fromRGB(255, 255, 255)
	light.Enabled = false
	light.Parent = orb

	-- Front-facing plaque on the base — uses a SurfaceGui so the text
	-- reads sharp from all podium angles in the row that faces it.
	local plaque = Instance.new("Part")
	plaque.Name = "Plaque"
	plaque.Anchored = true
	plaque.CanCollide = false
	plaque.Material = Enum.Material.SmoothPlastic
	plaque.Color = Color3.fromRGB(28, 30, 40)
	plaque.Size = PLAQUE_SIZE
	-- Face away from origin (toward outer podium row) on the +Z face.
	plaque.CFrame = originCFrame * CFrame.new(
		localX, BASE_SIZE.Y - PLAQUE_SIZE.Y / 2 - 0.3, BASE_SIZE.Z / 2 + 0.15
	)
	plaque.Parent = model

	local surface = Instance.new("SurfaceGui")
	surface.Face = Enum.NormalId.Front
	surface.CanvasSize = Vector2.new(600, 120)
	surface.PixelsPerStud = 50
	surface.LightInfluence = 0
	surface.AlwaysOnTop = false
	surface.Parent = plaque

	local godLabel = Instance.new("TextLabel")
	godLabel.Name = "GodLabel"
	godLabel.BackgroundTransparency = 1
	godLabel.Size = UDim2.new(1, 0, 0.55, 0)
	godLabel.Position = UDim2.new(0, 0, 0, 0)
	godLabel.Font = Enum.Font.GothamBold
	godLabel.TextScaled = true
	godLabel.TextColor3 = Color3.fromRGB(140, 144, 160)
	godLabel.Text = "—"
	godLabel.Parent = surface

	local offerLabel = Instance.new("TextLabel")
	offerLabel.Name = "OfferLabel"
	offerLabel.BackgroundTransparency = 1
	offerLabel.Size = UDim2.new(1, 0, 0.45, 0)
	offerLabel.Position = UDim2.new(0, 0, 0.55, 0)
	offerLabel.Font = Enum.Font.GothamMedium
	offerLabel.TextScaled = true
	offerLabel.TextColor3 = Color3.fromRGB(180, 184, 200)
	offerLabel.Text = ""
	offerLabel.Parent = surface

	-- Also: a floating BillboardGui above the orb for skyward visibility
	-- (some podium angles can't see the front plaque cleanly).
	local sky = Instance.new("BillboardGui")
	sky.Name = "SkyTag"
	sky.Adornee = orb
	sky.Size = UDim2.fromOffset(220, 60)
	sky.StudsOffset = Vector3.new(0, 6, 0)
	sky.AlwaysOnTop = true
	sky.LightInfluence = 0
	sky.Enabled = false       -- only on while a god is active
	sky.Parent = orb

	local skyLabel = Instance.new("TextLabel")
	skyLabel.BackgroundTransparency = 1
	skyLabel.Size = UDim2.fromScale(1, 1)
	skyLabel.Font = Enum.Font.GothamBold
	skyLabel.TextSize = 28
	skyLabel.TextStrokeTransparency = 0.3
	skyLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
	skyLabel.Text = "—"
	skyLabel.Parent = sky

	model.Parent = parent

	return {
		base        = base,
		pillar      = pillar,
		orb         = orb,
		light       = light,
		godLabel    = godLabel,
		offerLabel  = offerLabel,
		sky         = sky,
		skyLabel    = skyLabel,
	}
end

-- The walkable voting platform. Tagged with `WalkSurfaceShared = true` so
-- PlayerWalk treats it as a valid RMB target for every slot (not just one
-- podium's owner). Sits flush at PodiumOrigin.Y so the two altars rise
-- naturally out of its surface.
local function buildPlatform(parent, originCFrame)
	local disc = Instance.new("Part")
	disc.Name = "VotingPlatform"
	disc.Anchored = true
	disc.CanCollide = true
	disc.Shape = Enum.PartType.Cylinder
	-- A Cylinder is oriented along its X axis: rotate Z so the round face
	-- points up (matches CarouselRing.buildDisc).
	disc.Size = Vector3.new(PLATFORM_THICKNESS, PLATFORM_RADIUS * 2, PLATFORM_RADIUS * 2)
	disc.Material = Enum.Material.Marble
	disc.Color = Color3.fromRGB(64, 70, 92)
	disc.CFrame = originCFrame
		* CFrame.new(0, PLATFORM_THICKNESS / 2, 0)
		* CFrame.Angles(0, 0, math.rad(90))
	disc:SetAttribute("WalkSurfaceShared", true)
	disc.Parent = parent

	-- Thin neon rim for visual definition (mirrors CarouselRing's rim).
	local rim = Instance.new("Part")
	rim.Name = "PlatformRim"
	rim.Anchored = true
	rim.CanCollide = false
	rim.CanQuery = false
	rim.Shape = Enum.PartType.Cylinder
	rim.Size = Vector3.new(0.4, (PLATFORM_RADIUS + 0.6) * 2, (PLATFORM_RADIUS + 0.6) * 2)
	rim.Material = Enum.Material.Neon
	rim.Color = Color3.fromRGB(150, 130, 220)
	rim.Transparency = 0.55
	rim.CFrame = originCFrame
		* CFrame.new(0, PLATFORM_THICKNESS + 0.05, 0)
		* CFrame.Angles(0, 0, math.rad(90))
	rim.Parent = parent

	platformTopY = disc.Position.Y + PLATFORM_THICKNESS / 2
	return disc
end

-- Place 8 invisible spawn markers along a back-facing arc so all LLs land
-- looking up at the two altars (altars at ±X, players spawn at -Z).
local function buildSpawnAnchors(parent, originCFrame)
	spawnPositions = {}
	-- Arc spans from -150° to -30° (back semicircle). With 8 evenly-spaced
	-- spawns this puts the outermost LLs roughly behind each altar and the
	-- centre four lined up between them.
	for i = 1, SPAWN_COUNT do
		local t = (i - 1) / (SPAWN_COUNT - 1)
		local angle = math.rad(-150) + t * math.rad(120)
		local localX = math.cos(angle) * SPAWN_ARC_RADIUS
		local localZ = math.sin(angle) * SPAWN_ARC_RADIUS

		local marker = Instance.new("Part")
		marker.Name = "SpawnAnchor_" .. i
		marker.Anchored = true
		marker.CanCollide = false
		marker.CanQuery = false
		marker.Transparency = 1
		marker.Size = Vector3.new(0.4, 0.4, 0.4)
		marker.CFrame = originCFrame * CFrame.new(localX, PLATFORM_THICKNESS + 3, localZ)
		marker:SetAttribute("SlotIndex", i)
		marker.Parent = parent

		spawnPositions[i] = marker.Position
	end
end

-- An invisible "you have walked close enough to vote for this god" trigger
-- at the base of each altar. The client (AltarVote) polls HRP distance vs.
-- these and fires SpaceGodPick when inside ClaimRadius.
local function buildVoteAnchors(parent, originCFrame)
	voteAnchors = {}
	for index, sign in ipairs({ -1, 1 }) do
		local localX = sign * (ALTAR_X - VOTE_INSET)

		local anchor = Instance.new("Part")
		anchor.Name = "VoteAnchor_" .. index
		anchor.Anchored = true
		anchor.CanCollide = false
		anchor.CanQuery = false
		anchor.Transparency = 1
		anchor.Size = Vector3.new(0.4, 0.4, 0.4)
		anchor.CFrame = originCFrame * CFrame.new(localX, PLATFORM_THICKNESS + 2, 0)
		anchor:SetAttribute("GodAltarIndex", index)
		anchor:SetAttribute("ClaimRadius", VOTE_CLAIM_RADIUS)
		anchor.Parent = parent

		voteAnchors[index] = anchor
	end
end

function GodStage.Build(parent, originCFrame)
	-- Clean any stale build (Studio hot-reload).
	local existing = parent:FindFirstChild("GodStage")
	if existing then existing:Destroy() end

	local folder = Instance.new("Folder")
	folder.Name = "GodStage"
	folder.Parent = parent

	buildPlatform(folder, originCFrame)
	buildSpawnAnchors(folder, originCFrame)

	altars[1] = buildAltar(folder, originCFrame, -1)
	altars[2] = buildAltar(folder, originCFrame,  1)

	-- Vote anchors after altars so they're visually associated, but they're
	-- invisible Parts — order doesn't matter for rendering.
	buildVoteAnchors(folder, originCFrame)

	GodStage.Hide()
	return folder
end

-- Public: world position the player at `slotIndex` should teleport to at
-- the start of a spacegod round. Caller passes its podium index (1..N).
function GodStage.GetSpawnPosition(slotIndex)
	return spawnPositions[slotIndex]
end

local function tupleColor(t)
	if typeof(t) == "table" and #t >= 3 then
		return Color3.new(t[1], t[2], t[3])
	end
	return Color3.fromRGB(255, 255, 255)
end

-- Light up one altar in the god's identity. `entry` shape matches the
-- card payload SpaceGodService sends to clients:
--   { godId, godName, title, color = {r,g,b} (0..1), icon, offerLabel }
local function applyToAltar(altar, entry)
	if not altar then return end
	if not entry then
		-- Dim this altar (e.g. only one god rolled, second slot empty).
		altar.orb.Color = Color3.fromRGB(60, 64, 80)
		altar.orb.Material = Enum.Material.SmoothPlastic
		altar.light.Enabled = false
		altar.godLabel.Text = "—"
		altar.godLabel.TextColor3 = Color3.fromRGB(140, 144, 160)
		altar.offerLabel.Text = ""
		altar.sky.Enabled = false
		return
	end

	local color = tupleColor(entry.color)
	altar.orb.Color = color
	altar.orb.Material = Enum.Material.Neon
	altar.light.Color = color
	altar.light.Range = 26
	altar.light.Brightness = 3
	altar.light.Enabled = true

	local name = string.upper(entry.godName or "?")
	altar.godLabel.Text = (entry.icon or "★") .. "  " .. name
	altar.godLabel.TextColor3 = color
	altar.offerLabel.Text = entry.offerLabel or ""
	altar.offerLabel.TextColor3 = color

	altar.sky.Enabled = true
	altar.skyLabel.Text = name
	altar.skyLabel.TextColor3 = color
end

function GodStage.Show(entries)
	entries = entries or {}
	applyToAltar(altars[1], entries[1])
	applyToAltar(altars[2], entries[2])
end

function GodStage.Hide()
	applyToAltar(altars[1], nil)
	applyToAltar(altars[2], nil)
end

return GodStage
