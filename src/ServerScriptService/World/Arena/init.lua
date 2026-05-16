--[[
	Arena: builds 8 player podiums laid out in a grid. Each podium contains:
	  • Base       -- the platform you stand on (size derived from content)
	  • Tiles/     -- the hex grid (Rows × Cols cylinder tiles)
	  • Bench/     -- 9 square slot parts in front of the board
	  • SellZone   -- red strip in front of the bench
	  • Units/     -- folder where UnitService parents spawned unit models

	Layout (board-local, +Z = toward player):
	  Z = -hexBack ........ 0 ........ +benchZ ... +sellZ
	     (back row)     (board center)  (bench)    (sell)

	Everything is sized off Config so changing hex size / rows / bench slots
	keeps the base proportional. The base is centered on the *content* (not on
	the podium origin) so there's no lopsided empty space.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))
local Hex = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Hex"))

-- Children of the Arena folder-module (this script's siblings inside Arena/).
local ArenaSign          = require(script:WaitForChild("ArenaSign"))
local ArenaAvatar        = require(script:WaitForChild("ArenaAvatar"))
local ArenaPopups        = require(script:WaitForChild("ArenaPopups"))
local ArenaSeats         = require(script:WaitForChild("ArenaSeats"))
local ArenaAugmentStatue = require(script:WaitForChild("ArenaAugmentStatue"))

-- Standalone landmark modules under World/.
local CarouselRing       = require(script.Parent:WaitForChild("CarouselRing"))
local GodStage           = require(script.Parent:WaitForChild("GodStage"))
local PatronStatue       = require(script.Parent:WaitForChild("PatronStatue"))

local Arena = {}

local function podiumCFrame(index)
	local cols = Config.Arena.GridCols
	local col = (index - 1) % cols
	local row = math.floor((index - 1) / cols)
	local spacing = Config.Arena.PodiumSpacing
	local origin = Config.Arena.PodiumOrigin
	local x = (col - (cols - 1) / 2) * spacing.X
	local z = (row - (Config.Arena.GridRows - 1) / 2) * spacing.Z
	return CFrame.new(origin + Vector3.new(x, 0, z))
end

-- Returns half-extents of the content in board-local space so the base can
-- be sized + positioned to cover it with a uniform margin.
local function contentBounds()
	local hexW = Hex.TileWidth()
	local hexH = Hex.TileHeight()
	local hexExtentX = (Config.Board.Cols - 1) * hexW + hexW * 0.5  -- last row offset
	local hexBackZ   = (Config.Board.Rows - 1) * 0.75 * hexH * 0.5 + Config.Board.HexSize
	local hexFrontZ  = -hexBackZ + (Config.Board.Rows - 1) * 0.75 * hexH  -- not needed; symmetric

	local benchTotalW = Config.Bench.Slots * Config.Bench.SlotSize
		+ (Config.Bench.Slots - 1) * Config.Bench.SlotGap
	local sellCenterZ = Config.Bench.ZOffset + Config.Bench.SlotSize / 2 + Config.Bench.SellZoneGap
	local sellHalfZ   = Config.Bench.SellZoneDepth / 2
	local sellW       = benchTotalW + 6

	local maxX = math.max(hexExtentX, benchTotalW, sellW) / 2
	local minZ = -hexBackZ
	local maxZ = sellCenterZ + sellHalfZ

	return {
		halfX = maxX,
		minZ = minZ,
		maxZ = maxZ,
		hexBackZ = hexBackZ,
		benchTotalW = benchTotalW,
		sellCenterZ = sellCenterZ,
	}
end

local function buildBase(parent, cf, bounds, slotIndex)
	local margin = 6
	local sizeX = (bounds.halfX * 2) + margin * 2
	local sizeZ = (bounds.maxZ - bounds.minZ) + margin * 2
	local centerZ = (bounds.minZ + bounds.maxZ) / 2

	local base = Instance.new("Part")
	base.Name = "Base"
	base.Anchored = true
	base.CanCollide = true
	base.Size = Vector3.new(sizeX, 4, sizeZ)
	base.CFrame = cf * CFrame.new(0, 0, centerZ)
	base.Material = Enum.Material.SmoothPlastic
	base.Color = Color3.fromRGB(40, 44, 52)
	-- The entire podium base is a walkable surface for the owner's Little
	-- Legend. PlayerWalk validates RMB hits against this attribute so the
	-- prefab can wander the whole arena (around the board, over the bench
	-- area) — not just the small Stand.
	base:SetAttribute("WalkSurface", slotIndex)
	base.Parent = parent

	-- Subtle rim line at the back to ground the camera view.
	local rim = Instance.new("Part")
	rim.Name = "Rim"
	rim.Anchored = true
	rim.CanCollide = false
	rim.Size = Vector3.new(sizeX, 0.4, 0.6)
	rim.CFrame = cf * CFrame.new(0, Config.Board.SurfaceY - 0.1, bounds.minZ - margin / 2)
	rim.Material = Enum.Material.Neon
	rim.Color = Color3.fromRGB(80, 120, 180)
	rim.Transparency = 0.6
	rim.Parent = parent

	return base
end

local PLAYER_TILE_COLOR = Color3.fromRGB(120, 200, 255)
local ENEMY_TILE_COLOR  = Color3.fromRGB(150, 60, 70)
local HEX_EDGE_THICKNESS = 0.18

-- Pointy-top hex: 6 vertices at 60° steps starting from "north" (+Z). Returned
-- as Vector3 offsets in the tile's local space (Y = 0).
local function hexVertices(side)
	local verts = table.create(6)
	for i = 0, 5 do
		local a = math.pi / 2 - i * math.pi / 3
		verts[i + 1] = Vector3.new(math.cos(a) * side, 0, math.sin(a) * side)
	end
	return verts
end

-- Tiles are hexagonal outlines: a transparent cylinder underneath carries the
-- Col/Row/PlayerRow attributes (raycast target + snap anchor), and 6 thin
-- edge parts above it form the visible hex border. Edges start hidden — the
-- client (DragController) un-hides only the player-row tiles when a unit is
-- picked up.
local function buildHexTile(parent, cf, col, row)
	local localPos = Hex.GridToLocal(col, row)
	local tile = Instance.new("Part")
	tile.Name = "Tile_" .. Hex.Key(col, row)
	tile.Shape = Enum.PartType.Cylinder
	tile.Anchored = true
	tile.CanCollide = false
	local diameter = Hex.TileWidth() - Config.Board.HexGap
	tile.Size = Vector3.new(0.4, diameter, diameter)
	tile.CFrame = cf
		* CFrame.new(localPos.X, Config.Board.SurfaceY, localPos.Z)
		* CFrame.Angles(0, 0, math.rad(90))
	tile.Transparency = 1     -- invisible; edges below carry the visual
	tile.Material = Enum.Material.SmoothPlastic

	local isPlayer = Hex.IsPlayerRow(row)
	local edgeColor = isPlayer and PLAYER_TILE_COLOR or ENEMY_TILE_COLOR
	tile:SetAttribute("Col", col)
	tile:SetAttribute("Row", row)
	tile:SetAttribute("PlayerRow", isPlayer)
	-- Remember the resting color so the client can restore it after a hover
	-- tints the edges some other shade.
	tile:SetAttribute("EdgeColor", edgeColor)
	tile.Parent = parent

	-- Build 6 hex edges in the podium's local frame so they inherit any
	-- podium rotation. They're anchored, so parenting them to the tile is
	-- just for grouping.
	local side = Config.Board.HexSize - Config.Board.HexGap * 0.5
	local verts = hexVertices(side)
	local tileLocalNoRot = CFrame.new(localPos.X, Config.Board.SurfaceY + 0.05, localPos.Z)
	for i = 1, 6 do
		local v1 = verts[i]
		local v2 = verts[i % 6 + 1]
		local mid = (v1 + v2) / 2
		local edgeLen = (v2 - v1).Magnitude
		local edge = Instance.new("Part")
		edge.Name = "Edge" .. i
		edge.Anchored = true
		edge.CanCollide = false
		edge.CanQuery = false        -- raycast passes through; hit lands on tile
		edge.Material = Enum.Material.Neon
		edge.Color = edgeColor
		edge.Transparency = 1
		edge.Size = Vector3.new(HEX_EDGE_THICKNESS, HEX_EDGE_THICKNESS, edgeLen)
		edge.CFrame = cf * tileLocalNoRot * CFrame.lookAt(mid, mid + (v2 - v1).Unit)
		edge:SetAttribute("HexEdge", true)
		edge.Parent = tile
	end

	return tile
end

local function buildBenchSlot(parent, cf, index)
	local size = Config.Bench.SlotSize
	local gap = Config.Bench.SlotGap
	local n = Config.Bench.Slots
	local stride = size + gap
	local totalWidth = n * size + (n - 1) * gap
	local startX = -totalWidth / 2 + size / 2
	local localX = startX + (index - 1) * stride
	local localZ = Config.Bench.ZOffset

	local slot = Instance.new("Part")
	slot.Name = "Bench_" .. index
	slot.Anchored = true
	slot.CanCollide = false
	slot.Size = Vector3.new(size, 0.4, size)
	slot.CFrame = cf * CFrame.new(localX, Config.Board.SurfaceY, localZ)
	slot.Material = Enum.Material.SmoothPlastic
	slot.Color = Color3.fromRGB(60, 66, 80)
	slot.Transparency = 0.15
	slot:SetAttribute("BenchIndex", index)
	-- Resting color the drag controller restores to after a tint (hover/swap).
	slot:SetAttribute("RestColor", slot.Color)
	slot.Parent = parent
	return slot
end

local function buildSellZone(parent, cf, bounds)
	local sell = Instance.new("Part")
	sell.Name = "SellZone"
	sell.Anchored = true
	sell.CanCollide = false
	sell.Size = Vector3.new(bounds.benchTotalW + 6, 0.4, Config.Bench.SellZoneDepth)
	sell.CFrame = cf * CFrame.new(0, Config.Board.SurfaceY, bounds.sellCenterZ)
	sell.Material = Enum.Material.Neon
	sell.Color = Color3.fromRGB(180, 50, 50)
	sell.Transparency = 0.55
	sell:SetAttribute("SellZone", true)
	sell.Parent = parent

	-- "SELL" label so it reads at a glance.
	local surfaceGui = Instance.new("SurfaceGui")
	surfaceGui.Face = Enum.NormalId.Top
	surfaceGui.CanvasSize = Vector2.new(400, 80)
	surfaceGui.PixelsPerStud = 50
	surfaceGui.LightInfluence = 0
	surfaceGui.Parent = sell

	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Text = "DRAG TO SELL"
	label.Font = Enum.Font.GothamBold
	label.TextColor3 = Color3.fromRGB(255, 230, 230)
	label.TextStrokeTransparency = 0.4
	label.TextScaled = true
	label.Parent = surfaceGui

	return sell
end


local function buildPodium(index, parent)
	local model = Instance.new("Model")
	model.Name = "Podium_" .. index

	local cf = podiumCFrame(index)
	local bounds = contentBounds()
	buildBase(model, cf, bounds, index)

	local tilesFolder = Instance.new("Folder")
	tilesFolder.Name = "Tiles"
	tilesFolder.Parent = model

	local tiles = {}
	for r = 0, Config.Board.Rows - 1 do
		for c = 0, Config.Board.Cols - 1 do
			tiles[Hex.Key(c, r)] = buildHexTile(tilesFolder, cf, c, r)
		end
	end

	local benchFolder = Instance.new("Folder")
	benchFolder.Name = "Bench"
	benchFolder.Parent = model

	local benchSlots = {}
	for i = 1, Config.Bench.Slots do
		benchSlots[i] = buildBenchSlot(benchFolder, cf, i)
	end

	buildSellZone(model, cf, bounds)
	local roundSign = ArenaSign.Build(model, cf, bounds)
	local avatar = ArenaAvatar.Build(model, cf, bounds, index)

	-- Per-podium hierarchy. Each kind of object gets its own folder so they
	-- never share a namespace:
	--   Units    — the owning player's troops (long-lived; persist across rounds)
	--   Enemies  — round-only enemies (built by CombatService.StartCombat,
	--              destroyed by EndCombat; never mixed with player troops)
	--   Effects  — transient combat visuals (beams, AoE bursts) so they don't
	--              leak into workspace.Children
	local unitsFolder = Instance.new("Folder")
	unitsFolder.Name = "Units"
	unitsFolder.Parent = model

	local enemiesFolder = Instance.new("Folder")
	enemiesFolder.Name = "Enemies"
	enemiesFolder.Parent = model

	local effectsFolder = Instance.new("Folder")
	effectsFolder.Name = "Effects"
	effectsFolder.Parent = model

	local boardCF = cf * CFrame.new(0, Config.Board.SurfaceY, 0)
	local augmentStatue = ArenaAugmentStatue.Build(model, boardCF, bounds, index)

	model:SetAttribute("Index", index)
	model.Parent = parent

	return {
		index = index,
		model = model,
		boardCFrame = boardCF,
		tiles = tiles,
		benchSlots = benchSlots,
		unitsFolder = unitsFolder,
		enemiesFolder = enemiesFolder,
		effectsFolder = effectsFolder,
		roundSign = roundSign,
		avatar = avatar,
		augmentStatue = augmentStatue,
		bounds = bounds,
	}
end

local builtPodiums = {}

function Arena.GetPodium(slotIndex)
	return builtPodiums[slotIndex]
end

function Arena.Build()
	local container = workspace:FindFirstChild("Arena")
	if container then container:Destroy() end
	container = Instance.new("Folder")
	container.Name = "Arena"
	container.Parent = workspace

	local podiums = {}
	for i = 1, Config.MaxPlayers do
		local p = buildPodium(i, container)
		p.BoardCFrame = p.boardCFrame
		-- Empty patron pedestals (self + rival slots). Filled in once a
		-- player picks a patron / when a PvP rival is set.
		PatronStatue.Build(p)
		podiums[i] = p
		builtPodiums[i] = p
	end

	-- Shared central stage. Two structures share the world centre:
	--   • CarouselRing — decorative disc + 9 pedestals (dormant for now;
	--     populates when a `kind = "carousel"` round runs).
	--   • GodStage — two altars flanking the ring, light up during
	--     `kind = "spacegod"` rounds.
	local centerCFrame = CFrame.new(Config.Arena.PodiumOrigin)
	CarouselRing.Build(container, centerCFrame)
	GodStage.Build(container, centerCFrame)

	local b = podiums[1].bounds
	print(("[Arena] Built %d podiums  ·  hex %dx%d (size %.1f)  ·  bench %d slots"):format(
		#podiums, Config.Board.Cols, Config.Board.Rows, Config.Board.HexSize, Config.Bench.Slots))
	print(("    Content bounds: X±%.1f  Z[%.1f, %.1f]"):format(b.halfX, b.minZ, b.maxZ))
	for i, p in ipairs(podiums) do
		local pos = p.boardCFrame.Position
		print(("    Podium %d  origin=(%.1f, %.1f, %.1f)"):format(i, pos.X, pos.Y, pos.Z))
	end
	return podiums
end

-- ─── Public per-podium UI helpers ─────────────────────────────────────────
-- Thin delegations into the sibling modules; kept on Arena.* so existing
-- call sites don't move.

function Arena.SetRoundLabel(podium, stage, round)
	ArenaSign.SetLabel(podium, stage, round)
end

function Arena.SetAvatar(podium, opts)
	ArenaAvatar.Set(podium, opts)
end

function Arena.ShowDamagePopup(podium, amount)
	ArenaPopups.ShowDamage(podium, amount)
end

function Arena.ShowWinPopup(podium)
	ArenaPopups.ShowWin(podium)
end

function Arena.SeatPlayerCharacter(podium, player)
	ArenaSeats.Seat(podium, player)
end

function Arena.UnseatPlayerCharacter(player)
	ArenaSeats.Unseat(player)
end

-- Server-authoritative prefab moves — for bots only (humans drive their
-- own prefab from the client, so calling these on a human would fight
-- PlayerWalk).
function Arena.PivotSeatedTo(player, worldPos, lookDir)
	ArenaSeats.PivotTo(player, worldPos, lookDir)
end

function Arena.PivotSeatedHome(player)
	ArenaSeats.PivotHome(player)
end

function Arena.StartWander(player, opts)
	ArenaSeats.StartWander(player, opts)
end

function Arena.StopWander(player)
	ArenaSeats.StopWander(player)
end

-- Central stage hooks. Thin delegations so services don't reach into the
-- World/ folder directly.
function Arena.ShowGods(entries)       GodStage.Show(entries) end
function Arena.HideGods()              GodStage.Hide() end

-- Patron statues — one figurine per podium per slot ("self" / "rival").
function Arena.SetPatronStatue(podium, godId, opts) PatronStatue.SetPatron(podium, godId, opts) end
function Arena.ClearPatronStatue(podium, slot)      PatronStatue.ClearPatron(podium, slot) end
function Arena.ShowCarousel(pedestals) CarouselRing.Show(pedestals) end
function Arena.MarkCarouselClaimed(i, n) CarouselRing.MarkClaimed(i, n) end
function Arena.HideCarousel()          CarouselRing.Hide() end

return Arena
