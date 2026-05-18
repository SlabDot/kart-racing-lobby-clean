--[[
	Studio Plugin — Map Builder

	Visualises the runtime arena layout inside Studio so you can build the
	world to scale without launching the game. Everything it spawns lives
	under workspace.MapBuilderGuides and can be wiped with one click.

	Buttons
	  • Show Layout        — 8 podium markers + central arena ring
	  • Show Full Detail   — full hex grid, bench, sell zone, walk surface
	                         for every podium (heavy, but read-only)
	  • Snap to Podium…    — moves the current Explorer selection onto a
	                         specific podium center (asks for slot N).
	  • Print Layout       — dumps stud measurements / spacings to Output.
	  • Clear Guides       — removes every guide part.

	Constants are mirrored from ReplicatedStorage/Scripts/Configs/Config.lua.
	If you change the runtime config, update the CONFIG block below to keep
	the preview in sync (or click Reload Config to re-read from the synced
	module if available).
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Selection         = game:GetService("Selection")
local ChangeHistory     = game:GetService("ChangeHistoryService")

local toolbar = plugin:CreateToolbar("Map Builder")
local btnLayout    = toolbar:CreateButton("Show Layout",      "Podium markers + center arena",          "rbxasset://textures/AnimationEditor/button_keyframe.png")
local btnDetail    = toolbar:CreateButton("Show Full Detail", "Every podium with full hex/bench grid",  "rbxasset://textures/AnimationEditor/button_keyframe_pose.png")
local btnSnap      = toolbar:CreateButton("Snap to Podium",   "Move selection to a podium center",      "rbxasset://textures/AnimationEditor/button_control_play.png")
local btnInfo      = toolbar:CreateButton("Print Layout",     "Dump measurements to Output",            "rbxasset://textures/AnimationEditor/button_keyframe_inbetween.png")
local btnClear     = toolbar:CreateButton("Clear Guides",     "Delete all map-builder guide parts",     "rbxasset://textures/AnimationEditor/button_control_pause.png")
local btnReload    = toolbar:CreateButton("Reload Config",    "Re-read Config.lua from the synced tree", "rbxasset://textures/StudioSharedUI/refresh.png")

--------------------------------------------------------------------------
-- CONFIG mirror. Live values from Config.lua are loaded on demand; if the
-- module can't be reached (e.g. Studio opened without sync), these
-- defaults are used.
--------------------------------------------------------------------------
local CONFIG = {
	MaxPlayers = 8,
	Arena = {
		GridCols      = 4,
		GridRows      = 2,
		PodiumSpacing = Vector3.new(420, 0, 420),
		PodiumOrigin  = Vector3.new(0, 50, 0),
	},
	Board = {
		Rows           = 8,
		Cols           = 7,
		PlayerRowStart = 4,
		HexSize        = 5,
		HexGap         = 0.4,
		SurfaceY       = 2.2,
	},
	Bench = {
		Slots         = 9,
		SlotSize      = 6,
		SlotGap       = 1,
		ZOffset       = 38,
		SellZoneGap   = 3,
		SellZoneDepth = 4,
	},
}

local function loadConfigFromTree()
	local ok, mod = pcall(function()
		local scripts = ReplicatedStorage:FindFirstChild("Scripts")
		local configs = scripts and scripts:FindFirstChild("Configs")
		local cfg     = configs and configs:FindFirstChild("Config")
		return cfg and require(cfg)
	end)
	if ok and type(mod) == "table" and mod.Arena and mod.Board and mod.Bench then
		CONFIG.MaxPlayers = mod.MaxPlayers or CONFIG.MaxPlayers
		for k, v in pairs(mod.Arena) do CONFIG.Arena[k] = v end
		for k, v in pairs(mod.Board) do CONFIG.Board[k] = v end
		for k, v in pairs(mod.Bench) do CONFIG.Bench[k] = v end
		print("[MapBuilder] Reloaded Config from ReplicatedStorage")
		return true
	end
	warn("[MapBuilder] Could not load Config — using defaults baked into the plugin")
	return false
end

loadConfigFromTree()

--------------------------------------------------------------------------
-- Geometry helpers (mirror Arena/init.lua + Hex.lua exactly)
--------------------------------------------------------------------------
local SQRT3 = math.sqrt(3)

local function podiumCFrame(index)
	local cols    = CONFIG.Arena.GridCols
	local col     = (index - 1) % cols
	local row     = math.floor((index - 1) / cols)
	local spacing = CONFIG.Arena.PodiumSpacing
	local origin  = CONFIG.Arena.PodiumOrigin
	local x = (col - (cols - 1) / 2) * spacing.X
	local z = (row - (CONFIG.Arena.GridRows - 1) / 2) * spacing.Z
	return CFrame.new(origin + Vector3.new(x, 0, z))
end

local function hexDims()
	local s = CONFIG.Board.HexSize
	return s, SQRT3 * s, 2 * s
end

local function hexGridToLocal(col, row)
	local _, w, h = hexDims()
	local rowOffset = (row % 2) * (w / 2)
	local x = col * w + rowOffset
	local z = row * (0.75 * h)
	local cols, rows = CONFIG.Board.Cols, CONFIG.Board.Rows
	local extentX = (cols - 1) * w + (w / 2)
	local extentZ = (rows - 1) * (0.75 * h)
	return Vector3.new(x - extentX / 2, 0, z - extentZ / 2)
end

--------------------------------------------------------------------------
-- Guide folder
--------------------------------------------------------------------------
local function getGuidesFolder()
	local existing = workspace:FindFirstChild("MapBuilderGuides")
	if existing then return existing end
	local f = Instance.new("Folder")
	f.Name = "MapBuilderGuides"
	f.Parent = workspace
	return f
end

local function clearGuides()
	local f = workspace:FindFirstChild("MapBuilderGuides")
	if f then f:Destroy() end
	print("[MapBuilder] Cleared guides")
end

--------------------------------------------------------------------------
-- Part factory
--------------------------------------------------------------------------
local function makePart(parent, opts)
	local p = Instance.new("Part")
	p.Anchored        = true
	p.CanCollide      = false
	p.CanQuery        = false
	p.CanTouch        = false
	p.Material        = opts.material or Enum.Material.SmoothPlastic
	p.Color           = opts.color or Color3.fromRGB(160, 200, 255)
	p.Transparency    = opts.transparency or 0.55
	p.Size            = opts.size or Vector3.new(2, 2, 2)
	p.CFrame          = opts.cframe or CFrame.new()
	p.Name            = opts.name or "Guide"
	p.Parent          = parent
	if opts.shape then p.Shape = opts.shape end
	return p
end

local function makeLabel(parent, cf, text, size, color)
	local anchor = Instance.new("Part")
	anchor.Anchored        = true
	anchor.CanCollide      = false
	anchor.CanQuery        = false
	anchor.CanTouch        = false
	anchor.Transparency    = 1
	anchor.Size            = Vector3.new(0.1, 0.1, 0.1)
	anchor.CFrame          = cf
	anchor.Name            = "Label"
	anchor.Parent          = parent

	local gui = Instance.new("BillboardGui")
	gui.AlwaysOnTop = true
	gui.Size = UDim2.new(0, size or 240, 0, 60)
	gui.StudsOffset = Vector3.new(0, 4, 0)
	gui.Parent = anchor

	local lbl = Instance.new("TextLabel")
	lbl.BackgroundTransparency = 1
	lbl.Size = UDim2.fromScale(1, 1)
	lbl.Font = Enum.Font.GothamBold
	lbl.TextScaled = true
	lbl.TextColor3 = color or Color3.fromRGB(240, 245, 255)
	lbl.TextStrokeTransparency = 0.3
	lbl.Text = text
	lbl.Parent = gui
	return anchor
end

--------------------------------------------------------------------------
-- Build the podium base (lightweight) — matches Arena.buildBase enough to
-- show footprint, without rim / signs / pedestals etc.
--------------------------------------------------------------------------
local function podiumBounds()
	local _, hexW, hexH = hexDims()
	local hexExtentX = (CONFIG.Board.Cols - 1) * hexW + hexW * 0.5
	local hexBackZ   = (CONFIG.Board.Rows - 1) * 0.75 * hexH * 0.5 + CONFIG.Board.HexSize

	local benchTotalW = CONFIG.Bench.Slots * CONFIG.Bench.SlotSize
		+ (CONFIG.Bench.Slots - 1) * CONFIG.Bench.SlotGap
	local sellCenterZ = CONFIG.Bench.ZOffset + CONFIG.Bench.SlotSize / 2 + CONFIG.Bench.SellZoneGap
	local sellHalfZ   = CONFIG.Bench.SellZoneDepth / 2
	local sellW       = benchTotalW + 6

	local maxX = math.max(hexExtentX, benchTotalW, sellW) / 2
	local minZ = -hexBackZ
	local maxZ = sellCenterZ + sellHalfZ

	return {
		halfX = maxX, minZ = minZ, maxZ = maxZ,
		hexBackZ = hexBackZ, benchTotalW = benchTotalW,
		sellCenterZ = sellCenterZ, sellHalfZ = sellHalfZ,
	}
end

--------------------------------------------------------------------------
-- Layout (simple): podium base outlines + center arena ring
--------------------------------------------------------------------------
local function showLayout()
	clearGuides()
	local folder = getGuidesFolder()
	local b = podiumBounds()
	local margin = 6
	local sizeX = (b.halfX * 2) + margin * 2
	local sizeZ = (b.maxZ - b.minZ) + margin * 2
	local centerZ = (b.minZ + b.maxZ) / 2

	for i = 1, CONFIG.MaxPlayers do
		local cf = podiumCFrame(i)
		makePart(folder, {
			name = string.format("PodiumBase_%d", i),
			cframe = cf * CFrame.new(0, 0, centerZ),
			size = Vector3.new(sizeX, 1, sizeZ),
			color = Color3.fromRGB(70, 90, 130),
			transparency = 0.4,
		})
		makeLabel(folder, cf * CFrame.new(0, 8, centerZ),
			string.format("Podium %d\n(%.0f, %.0f, %.0f)", i, cf.X, cf.Y, cf.Z),
			280, Color3.fromRGB(255, 220, 140))
	end

	-- Center arena disc
	local center = CONFIG.Arena.PodiumOrigin
	local centerCF = CFrame.new(center)
	makePart(folder, {
		name = "CenterArena",
		shape = Enum.PartType.Cylinder,
		cframe = centerCF * CFrame.Angles(0, 0, math.pi / 2),
		size = Vector3.new(2, 90, 90),
		color = Color3.fromRGB(220, 180, 100),
		transparency = 0.5,
	})
	makeLabel(folder, centerCF + Vector3.new(0, 14, 0),
		"Center Arena\n(Carousel + GodStage)", 320,
		Color3.fromRGB(255, 220, 140))

	print(string.format("[MapBuilder] Layout shown — %d podiums  ·  podium %.0fx%.0f studs  ·  spacing %.0fx%.0f",
		CONFIG.MaxPlayers, sizeX, sizeZ,
		CONFIG.Arena.PodiumSpacing.X, CONFIG.Arena.PodiumSpacing.Z))
end

--------------------------------------------------------------------------
-- Detail: full hex grid + bench + sell zone + statues for each podium
--------------------------------------------------------------------------

-- Build a stylised humanoid figure (head + body) for player/enemy markers
-- and statue silhouettes. `tint` is the body color.
local function buildFigurine(parent, name, worldCF, tint, scale)
	scale = scale or 1
	local bodySize = Vector3.new(1.8, 3.2, 1.8) * scale
	local headSize = Vector3.new(1.5, 1.5, 1.5) * scale

	local body = makePart(parent, {
		name = name .. "_Body",
		cframe = worldCF * CFrame.new(0, bodySize.Y / 2, 0),
		size = bodySize,
		color = tint,
		transparency = 0.05,
		material = Enum.Material.SmoothPlastic,
	})
	makePart(parent, {
		name = name .. "_Head",
		cframe = worldCF * CFrame.new(0, bodySize.Y + headSize.Y / 2, 0),
		size = headSize,
		color = tint:Lerp(Color3.new(1, 1, 1), 0.35),
		transparency = 0.05,
		material = Enum.Material.SmoothPlastic,
	})
	return body
end

local function drawPodiumDetail(folder, slotIndex)
	local cf = podiumCFrame(slotIndex)
	local podFolder = Instance.new("Folder")
	podFolder.Name = string.format("Podium_%d", slotIndex)
	podFolder.Parent = folder

	local _, hexW, hexH = hexDims()
	local surfY = CONFIG.Board.SurfaceY
	local b = podiumBounds()

	-- Podium base footprint (so the player can see the "owned floor").
	local margin = 6
	local sizeX = (b.halfX * 2) + margin * 2
	local sizeZ = (b.maxZ - b.minZ) + margin * 2
	makePart(podFolder, {
		name = "Base",
		cframe = cf * CFrame.new(0, surfY - 2.5, (b.minZ + b.maxZ) / 2),
		size = Vector3.new(sizeX, 1, sizeZ),
		color = Color3.fromRGB(40, 44, 52),
		transparency = 0.25,
	})

	-- Hex tiles — player (blue) / enemy (red)
	for col = 0, CONFIG.Board.Cols - 1 do
		for row = 0, CONFIG.Board.Rows - 1 do
			local local_ = hexGridToLocal(col, row)
			local worldCF = cf * CFrame.new(local_.X, surfY, local_.Z)
			local isPlayer = row >= CONFIG.Board.PlayerRowStart
			makePart(podFolder, {
				name = string.format("Hex_%d_%d", col, row),
				shape = Enum.PartType.Cylinder,
				cframe = worldCF * CFrame.Angles(0, 0, math.pi / 2),
				size = Vector3.new(0.4, hexW * 0.95, hexH * 0.95),
				color = isPlayer and Color3.fromRGB(120, 160, 220) or Color3.fromRGB(220, 100, 100),
				transparency = 0.5,
			})
		end
	end

	-- Bench slots
	local slotPitch  = CONFIG.Bench.SlotSize + CONFIG.Bench.SlotGap
	local benchStartX = -b.benchTotalW / 2 + CONFIG.Bench.SlotSize / 2
	for i = 0, CONFIG.Bench.Slots - 1 do
		local x = benchStartX + i * slotPitch
		makePart(podFolder, {
			name = string.format("BenchSlot_%d", i + 1),
			cframe = cf * CFrame.new(x, surfY, CONFIG.Bench.ZOffset),
			size = Vector3.new(CONFIG.Bench.SlotSize, 0.4, CONFIG.Bench.SlotSize),
			color = Color3.fromRGB(180, 200, 220),
			transparency = 0.4,
		})
	end

	-- Sell zone (the red strip in front of the bench)
	makePart(podFolder, {
		name = "SellZone",
		cframe = cf * CFrame.new(0, surfY, b.sellCenterZ),
		size = Vector3.new(b.benchTotalW + 4, 0.4, CONFIG.Bench.SellZoneDepth),
		color = Color3.fromRGB(220, 80, 80),
		transparency = 0.45,
	})

	-- ── Patron statues (self LEFT, rival RIGHT, both at back of board) ──
	local patronSideX = b.halfX * 0.7
	local patronZ     = b.minZ + 3
	local pedSize     = Vector3.new(3.5, 2, 3.5)
	for _, conf in ipairs({
		{ slot = "self",  sideX = -patronSideX, color = Color3.fromRGB(120, 200, 255), label = "PATRON\n(self)" },
		{ slot = "rival", sideX =  patronSideX, color = Color3.fromRGB(255, 130, 130), label = "PATRON\n(rival)" },
	}) do
		makePart(podFolder, {
			name = "PatronPedestal_" .. conf.slot,
			cframe = cf * CFrame.new(conf.sideX, surfY + pedSize.Y / 2, patronZ),
			size = pedSize,
			color = Color3.fromRGB(60, 70, 90),
			transparency = 0.25,
		})
		buildFigurine(podFolder, "PatronFig_" .. conf.slot,
			cf * CFrame.new(conf.sideX, surfY + pedSize.Y, patronZ),
			conf.color, 0.9)
		makeLabel(podFolder, cf * CFrame.new(conf.sideX, surfY + pedSize.Y + 6, patronZ),
			conf.label, 140, Color3.fromRGB(255, 230, 140))
	end

	-- ── Augment statue (right edge of podium, in front of bench) ──
	local augSideX = b.halfX + 6
	local augZ     = b.sellCenterZ
	makePart(podFolder, {
		name = "AugmentPedestal",
		cframe = cf * CFrame.new(augSideX, surfY + 1.5, augZ),
		size = Vector3.new(5, 3, 5),
		color = Color3.fromRGB(40, 44, 52),
		transparency = 0.25,
	})
	makePart(podFolder, {
		name = "AugmentOrb",
		shape = Enum.PartType.Ball,
		cframe = cf * CFrame.new(augSideX, surfY + 5.5, augZ),
		size = Vector3.new(3.5, 3.5, 3.5),
		color = Color3.fromRGB(255, 200, 120),
		transparency = 0.3,
		material = Enum.Material.Neon,
	})
	makeLabel(podFolder, cf * CFrame.new(augSideX, surfY + 10, augZ),
		"AUGMENTS", 140, Color3.fromRGB(255, 200, 120))

	-- ── Player avatar marker (left edge, symmetric to augment statue) ──
	local avSideX = -augSideX
	local avZ     = augZ
	makePart(podFolder, {
		name = "AvatarStand",
		cframe = cf * CFrame.new(avSideX, surfY + 1, avZ),
		size = Vector3.new(5, 2, 5),
		color = Color3.fromRGB(60, 70, 90),
		transparency = 0.25,
	})
	buildFigurine(podFolder, "PlayerAvatar",
		cf * CFrame.new(avSideX, surfY + 2, avZ),
		Color3.fromRGB(255, 230, 120), 1.1)
	makeLabel(podFolder, cf * CFrame.new(avSideX, surfY + 11, avZ),
		"YOU", 100, Color3.fromRGB(255, 230, 120))

	-- ── Enemy reference figure (so you see who fights on the front line) ──
	-- Sits at the front-center of the ENEMY hex zone (rows 0..PlayerRowStart-1).
	local enemyAnchor = hexGridToLocal(math.floor(CONFIG.Board.Cols / 2), 0)
	buildFigurine(podFolder, "EnemySample",
		cf * CFrame.new(enemyAnchor.X, surfY + 0.4, enemyAnchor.Z),
		Color3.fromRGB(220, 60, 60), 1)
	makeLabel(podFolder, cf * CFrame.new(enemyAnchor.X, surfY + 8, enemyAnchor.Z),
		"OPPONENT ARMY\n(mirrors PvP rival)", 220, Color3.fromRGB(255, 140, 140))

	-- Heading
	makeLabel(podFolder, cf * CFrame.new(0, 14, b.minZ - 4),
		string.format("PODIUM %d", slotIndex), 220, Color3.fromRGB(255, 230, 120))
end

--------------------------------------------------------------------------
-- Center stage: CarouselRing + GodStage (platform + 2 altars + 8 spawn arc)
--------------------------------------------------------------------------
local function drawCenterStage(folder)
	local center = CONFIG.Arena.PodiumOrigin
	local centerCF = CFrame.new(center)
	local centerFolder = Instance.new("Folder")
	centerFolder.Name = "CenterStage"
	centerFolder.Parent = folder

	-- God platform disc (radius 80, 1.5 thick).
	local PLATFORM_RADIUS = 80
	local PLATFORM_THICK  = 1.5
	makePart(centerFolder, {
		name = "GodPlatform",
		shape = Enum.PartType.Cylinder,
		cframe = centerCF * CFrame.new(0, PLATFORM_THICK / 2, 0)
			* CFrame.Angles(0, 0, math.pi / 2),
		size = Vector3.new(PLATFORM_THICK, PLATFORM_RADIUS * 2, PLATFORM_RADIUS * 2),
		color = Color3.fromRGB(60, 65, 85),
		transparency = 0.35,
	})

	-- 8 spawn arc markers (where LLs teleport to during spacegod rounds).
	local SPAWN_ARC_RADIUS = 30
	local SPAWN_COUNT = 8
	for i = 1, SPAWN_COUNT do
		local angle = (i - 0.5) / SPAWN_COUNT * math.pi * 2
		local x = math.cos(angle) * SPAWN_ARC_RADIUS
		local z = math.sin(angle) * SPAWN_ARC_RADIUS
		makePart(centerFolder, {
			name = string.format("SpawnArc_%d", i),
			shape = Enum.PartType.Cylinder,
			cframe = centerCF * CFrame.new(x, PLATFORM_THICK + 0.2, z)
				* CFrame.Angles(0, 0, math.pi / 2),
			size = Vector3.new(0.4, 4, 4),
			color = Color3.fromRGB(180, 220, 255),
			transparency = 0.4,
		})
	end

	-- Two god altars (X = ±60).  Base 14x4x14, pillar 6x22x6, orb 8 ball.
	local ALTAR_X = 60
	for _, sign in ipairs({ -1, 1 }) do
		local x = sign * ALTAR_X
		local label = sign < 0 and "GOD ALTAR A\n(left)" or "GOD ALTAR B\n(right)"
		makePart(centerFolder, {
			name = "AltarBase_" .. (sign < 0 and "A" or "B"),
			cframe = centerCF * CFrame.new(x, PLATFORM_THICK + 2, 0),
			size = Vector3.new(14, 4, 14),
			color = Color3.fromRGB(70, 72, 88),
			transparency = 0.2,
			material = Enum.Material.Slate,
		})
		makePart(centerFolder, {
			name = "AltarPillar_" .. (sign < 0 and "A" or "B"),
			cframe = centerCF * CFrame.new(x, PLATFORM_THICK + 4 + 11, 0),
			size = Vector3.new(6, 22, 6),
			color = Color3.fromRGB(120, 124, 144),
			transparency = 0.2,
			material = Enum.Material.Marble,
		})
		makePart(centerFolder, {
			name = "AltarOrb_" .. (sign < 0 and "A" or "B"),
			shape = Enum.PartType.Ball,
			cframe = centerCF * CFrame.new(x, PLATFORM_THICK + 4 + 22 + 4, 0),
			size = Vector3.new(8, 8, 8),
			color = sign < 0 and Color3.fromRGB(120, 200, 255) or Color3.fromRGB(255, 180, 120),
			transparency = 0.15,
			material = Enum.Material.Neon,
		})
		makeLabel(centerFolder, centerCF * CFrame.new(x, PLATFORM_THICK + 4 + 22 + 12, 0),
			label, 200, Color3.fromRGB(255, 220, 140))
	end

	-- CarouselRing — 28 radius disc with 9 pedestals around inner rim (r-4).
	local RING_RADIUS = 28
	local DISC_THICK  = 1.5
	makePart(centerFolder, {
		name = "CarouselDisc",
		shape = Enum.PartType.Cylinder,
		cframe = centerCF * CFrame.new(0, PLATFORM_THICK + DISC_THICK / 2 + 0.1, 0)
			* CFrame.Angles(0, 0, math.pi / 2),
		size = Vector3.new(DISC_THICK, RING_RADIUS * 2, RING_RADIUS * 2),
		color = Color3.fromRGB(180, 140, 80),
		transparency = 0.3,
		material = Enum.Material.WoodPlanks,
	})
	local PEDESTAL_COUNT = 9
	local PED_R = RING_RADIUS - 4
	for i = 1, PEDESTAL_COUNT do
		local angle = (i - 1) / PEDESTAL_COUNT * math.pi * 2 + math.pi / PEDESTAL_COUNT
		local x = math.cos(angle) * PED_R
		local z = math.sin(angle) * PED_R
		makePart(centerFolder, {
			name = string.format("CarouselPedestal_%d", i),
			cframe = centerCF * CFrame.new(x, PLATFORM_THICK + DISC_THICK + 1, z),
			size = Vector3.new(4, 2, 4),
			color = Color3.fromRGB(220, 170, 110),
			transparency = 0.2,
		})
	end
	makeLabel(centerFolder, centerCF * CFrame.new(0, PLATFORM_THICK + 8, 0),
		"CAROUSEL", 200, Color3.fromRGB(255, 220, 140))
end

local function showFullDetail()
	clearGuides()
	local folder = getGuidesFolder()
	for i = 1, CONFIG.MaxPlayers do
		drawPodiumDetail(folder, i)
	end
	drawCenterStage(folder)

	print(string.format("[MapBuilder] Full detail rendered — %d podiums × (%d hexes + bench + statues) + center stage",
		CONFIG.MaxPlayers, CONFIG.Board.Cols * CONFIG.Board.Rows))
end

--------------------------------------------------------------------------
-- Snap selection to a podium
--------------------------------------------------------------------------
local function snapToPodium()
	local sel = Selection:Get()
	if #sel == 0 then
		warn("[MapBuilder] Select a Model/Part first, then click Snap.")
		return
	end

	-- Pick the next podium index based on existing snapped instances. The
	-- attribute lets users re-run the snap to re-position the same object.
	local takenSlots = {}
	for _, child in ipairs(workspace:GetDescendants()) do
		local s = child:GetAttribute("MapBuilderSlot")
		if s then takenSlots[s] = true end
	end

	local slot = 1
	while takenSlots[slot] and slot <= CONFIG.MaxPlayers do slot += 1 end
	if slot > CONFIG.MaxPlayers then slot = 1 end

	local cf = podiumCFrame(slot)
	ChangeHistory:SetWaypoint("Snap to podium — before")

	for _, inst in ipairs(sel) do
		if inst:IsA("Model") then
			inst:PivotTo(cf)
		elseif inst:IsA("BasePart") then
			inst.CFrame = cf
		end
		inst:SetAttribute("MapBuilderSlot", slot)
	end

	ChangeHistory:SetWaypoint("Snap to podium — after")
	print(string.format("[MapBuilder] Snapped %d instance(s) to podium %d at (%.0f, %.0f, %.0f).",
		#sel, slot, cf.X, cf.Y, cf.Z))
end

--------------------------------------------------------------------------
-- Print info
--------------------------------------------------------------------------
local function printInfo()
	print(string.rep("─", 60))
	print("[MapBuilder] Layout summary")
	print(string.rep("─", 60))
	print(string.format("  Players          : %d   (grid %dx%d)",
		CONFIG.MaxPlayers, CONFIG.Arena.GridCols, CONFIG.Arena.GridRows))
	print(string.format("  Podium spacing   : %.0f x %.0f studs",
		CONFIG.Arena.PodiumSpacing.X, CONFIG.Arena.PodiumSpacing.Z))
	print(string.format("  Arena origin     : (%.0f, %.0f, %.0f)",
		CONFIG.Arena.PodiumOrigin.X, CONFIG.Arena.PodiumOrigin.Y, CONFIG.Arena.PodiumOrigin.Z))
	print("")
	print(string.format("  Board grid       : %d cols × %d rows  (hex size %.1f, gap %.1f)",
		CONFIG.Board.Cols, CONFIG.Board.Rows, CONFIG.Board.HexSize, CONFIG.Board.HexGap))
	print(string.format("  Player rows      : %d..%d   Enemy rows: 0..%d",
		CONFIG.Board.PlayerRowStart, CONFIG.Board.Rows - 1, CONFIG.Board.PlayerRowStart - 1))
	print(string.format("  Bench            : %d slots × %.1f studs (+%.1f gap)  z=%.0f",
		CONFIG.Bench.Slots, CONFIG.Bench.SlotSize, CONFIG.Bench.SlotGap, CONFIG.Bench.ZOffset))
	print("")
	local b = podiumBounds()
	print(string.format("  Podium footprint : %.0f x %.0f studs   (z [%.0f, %.0f])",
		b.halfX * 2, b.maxZ - b.minZ, b.minZ, b.maxZ))
	print("")
	print("  Podium centers:")
	for i = 1, CONFIG.MaxPlayers do
		local cf = podiumCFrame(i)
		print(string.format("    %d  →  (%6.0f, %4.0f, %6.0f)", i, cf.X, cf.Y, cf.Z))
	end
end

--------------------------------------------------------------------------
-- Wire buttons
--------------------------------------------------------------------------
btnLayout.Click:Connect(showLayout)
btnDetail.Click:Connect(showFullDetail)
btnSnap.Click:Connect(snapToPodium)
btnInfo.Click:Connect(printInfo)
btnClear.Click:Connect(clearGuides)
btnReload.Click:Connect(loadConfigFromTree)
