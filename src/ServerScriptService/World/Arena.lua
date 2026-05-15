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

local TweenService = game:GetService("TweenService")

local Config = require(ReplicatedStorage:WaitForChild("Config"))
local Hex = require(ReplicatedStorage:WaitForChild("Hex"))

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

-- Flat sign on the podium floor (behind the enemy zone) that prints the
-- current "stage-round". Updated by Arena.SetRoundLabel as the round advances.
local function buildRoundSign(parent, cf, bounds)
	local sign = Instance.new("Part")
	sign.Name = "RoundSign"
	sign.Anchored = true
	sign.CanCollide = false
	sign.Size = Vector3.new(16, 0.3, 6)
	sign.CFrame = cf * CFrame.new(0, Config.Board.SurfaceY + 0.05, bounds.minZ - 5)
	sign.Material = Enum.Material.SmoothPlastic
	sign.Color = Color3.fromRGB(28, 32, 46)
	sign.Parent = parent

	local surfGui = Instance.new("SurfaceGui")
	surfGui.Name = "Display"
	surfGui.Face = Enum.NormalId.Top
	surfGui.CanvasSize = Vector2.new(400, 150)
	surfGui.PixelsPerStud = 50
	surfGui.LightInfluence = 0
	surfGui.AlwaysOnTop = true
	surfGui.Parent = sign

	local title = Instance.new("TextLabel")
	title.Name = "Caption"
	title.Size = UDim2.new(1, 0, 0.3, 0)
	title.BackgroundTransparency = 1
	title.Text = "ROUND"
	title.Font = Enum.Font.GothamBold
	title.TextScaled = true
	title.TextColor3 = Color3.fromRGB(160, 175, 200)
	title.TextStrokeTransparency = 0.4
	title.Parent = surfGui

	local label = Instance.new("TextLabel")
	label.Name = "RoundLabel"
	label.Position = UDim2.new(0, 0, 0.28, 0)
	label.Size = UDim2.new(1, 0, 0.72, 0)
	label.BackgroundTransparency = 1
	label.Text = "1-1"
	label.Font = Enum.Font.GothamBold
	label.TextScaled = true
	label.TextColor3 = Color3.fromRGB(255, 220, 120)
	label.TextStrokeTransparency = 0.2
	label.Parent = surfGui

	return sign
end

-- Permanent podium fixtures for the player's character to stand on. The
-- character itself is loaded into `Avatar/` later by Arena.SeatPlayerCharacter.
--
--   Stand   : collidable platform (the floor the character walks on)
--   Walls   : 4 invisible collidable perimeter walls (keep the character on
--             the Stand — Humanoid can pathfind around them but can't fall off)
--   Pad     : neon disc on top of the Stand (visual spawn marker)
--   Marker  : invisible part at head height — hosts PlayerOverhead + is the
--             anchor for damage / win popups. Stable across character respawns.
--
-- The Stand is tagged with attribute `WalkSurface` = slotIndex so PlayerWalk
-- on the client can validate RMB hits as "my own podium" vs. "someone else's".
local STAND_SIZE = Vector3.new(14, 4, 14)
local STAND_HALF = Vector3.new(STAND_SIZE.X / 2, 0, STAND_SIZE.Z / 2)
local WALL_HEIGHT = 8

local function buildPlayerStand(parent, cf, bounds, slotIndex)
	local model = Instance.new("Model")
	model.Name = "PlayerAvatar"

	-- Off the board: LEFT of the content (-X) and pulled toward the player
	-- (+Z, near the bench/sell row).
	local sideX = -bounds.halfX - 8
	local frontZ = bounds.sellCenterZ

	local stand = Instance.new("Part")
	stand.Name = "Stand"
	stand.Anchored = true
	stand.CanCollide = true
	stand.Size = STAND_SIZE
	stand.CFrame = cf * CFrame.new(sideX, Config.Board.SurfaceY - STAND_SIZE.Y / 2 + 0.1, frontZ)
	stand.Material = Enum.Material.SmoothPlastic
	stand.Color = Color3.fromRGB(40, 44, 52)
	stand:SetAttribute("WalkSurface", slotIndex)
	stand.Parent = model

	-- (Stand-perimeter walls removed: the whole podium base is now walkable —
	-- the Little Legend roams the entire arena. The Stand stays as a visual
	-- "home spot" the prefab can step on and off freely.)

	local pad = Instance.new("Part")
	pad.Name = "Pad"
	pad.Anchored = true
	pad.CanCollide = false
	pad.Shape = Enum.PartType.Cylinder
	pad.Size = Vector3.new(0.5, 6, 6)
	pad.CFrame = cf * CFrame.new(sideX, Config.Board.SurfaceY + 0.15, frontZ)
		* CFrame.Angles(0, 0, math.rad(90))
	pad.Material = Enum.Material.Neon
	pad.Color = Color3.fromRGB(80, 120, 180)
	pad.Transparency = 0.5
	pad.CanQuery = false   -- click should hit the Stand (WalkSurface), not the disc on top
	pad.Parent = model

	-- Invisible Marker. PrimaryPart for the model so SetAvatar /
	-- ShowDamagePopup / ShowWinPopup can find it after the character respawns
	-- (the character model is parented elsewhere and has its own lifecycle).
	local marker = Instance.new("Part")
	marker.Name = "Marker"
	marker.Anchored = true
	marker.CanCollide = false
	marker.CanQuery = false
	marker.Transparency = 1
	marker.Size = Vector3.new(0.4, 0.4, 0.4)
	marker.CFrame = cf * CFrame.new(sideX, Config.Board.SurfaceY + 6, frontZ)
	marker.Parent = model
	model.PrimaryPart = marker

	-- Folder the loaded player character will be parented into.
	local avatarFolder = Instance.new("Folder")
	avatarFolder.Name = "Avatar"
	avatarFolder.Parent = model

	-- Save the Stand-top spawn CFrame on the model so SeatPlayerCharacter
	-- can position the character without re-deriving these numbers.
	model:SetAttribute("SpawnX", stand.Position.X)
	model:SetAttribute("SpawnY", stand.Position.Y + STAND_SIZE.Y / 2 + 3)
	model:SetAttribute("SpawnZ", stand.Position.Z)
	-- Face the board (look toward +X in podium-local space → world dir = cf.LookVector rotated).
	local faceDir = (cf * CFrame.Angles(0, math.rad(90), 0)).LookVector
	model:SetAttribute("FaceX", faceDir.X)
	model:SetAttribute("FaceZ", faceDir.Z)

	model.Parent = parent

	-- Overhead lives on the Marker. Bigger gold-stroked HP bar, no item slots
	-- (the character is not a troop and cannot be equipped).
	local bb = Instance.new("BillboardGui")
	bb.Name = "PlayerOverhead"
	bb.Size = UDim2.fromOffset(180, 64)
	bb.StudsOffset = Vector3.new(0, 2.5, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Parent = marker

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "NameLabel"
	nameLabel.Size = UDim2.new(1, 0, 0, 20)
	nameLabel.BackgroundTransparency = 1
	nameLabel.Font = Enum.Font.GothamBold
	nameLabel.TextSize = 18
	nameLabel.TextColor3 = Color3.fromRGB(255, 235, 170)
	nameLabel.TextStrokeTransparency = 0.2
	nameLabel.Text = "PLAYER"
	nameLabel.Parent = bb

	local hpBg = Instance.new("Frame")
	hpBg.Name = "HpBg"
	hpBg.Position = UDim2.new(0.05, 0, 0, 24)
	hpBg.Size = UDim2.new(0.9, 0, 0, 14)
	hpBg.BackgroundColor3 = Color3.fromRGB(18, 18, 22)
	hpBg.BorderSizePixel = 0
	hpBg.Parent = bb

	local hpStroke = Instance.new("UIStroke")
	hpStroke.Color = Color3.fromRGB(255, 220, 120)
	hpStroke.Thickness = 1.5
	hpStroke.Parent = hpBg

	local hpFill = Instance.new("Frame")
	hpFill.Name = "HpFill"
	hpFill.Size = UDim2.fromScale(1, 1)
	hpFill.BackgroundColor3 = Color3.fromRGB(90, 220, 110)
	hpFill.BorderSizePixel = 0
	hpFill.Parent = hpBg

	local hpText = Instance.new("TextLabel")
	hpText.Name = "HpText"
	hpText.Size = UDim2.fromScale(1, 1)
	hpText.BackgroundTransparency = 1
	hpText.Font = Enum.Font.GothamBold
	hpText.TextSize = 12
	hpText.TextColor3 = Color3.fromRGB(255, 255, 255)
	hpText.TextStrokeTransparency = 0.3
	hpText.Text = "100 / 100"
	hpText.Parent = hpBg

	return model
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
	local roundSign = buildRoundSign(model, cf, bounds)
	local avatar = buildPlayerStand(model, cf, bounds, index)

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
		bounds = bounds,
	}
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
		podiums[i] = p
	end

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

-- Update the floor sign for one podium.
function Arena.SetRoundLabel(podium, stage, round)
	if not podium or not podium.roundSign then return end
	local gui = podium.roundSign:FindFirstChildOfClass("SurfaceGui")
	local label = gui and gui:FindFirstChild("RoundLabel")
	if label then
		label.Text = string.format("%d-%d", stage or 1, round or 1)
	end
end

-- Update the player avatar's name and HP. Color tiers when HP drops.
function Arena.SetAvatar(podium, opts)
	if not podium or not podium.avatar then return end
	local body = podium.avatar.PrimaryPart
	local bb = body and body:FindFirstChild("PlayerOverhead")
	if not bb then return end
	if opts.displayName then
		local n = bb:FindFirstChild("NameLabel")
		if n then n.Text = opts.displayName end
	end
	if opts.hp and opts.maxHp and opts.maxHp > 0 then
		local frac = math.clamp(opts.hp / opts.maxHp, 0, 1)
		local color
		if     frac > 0.60 then color = Color3.fromRGB( 90, 220, 110)
		elseif frac > 0.30 then color = Color3.fromRGB(240, 200,  80)
		else                    color = Color3.fromRGB(220,  80,  80) end
		local hpBg = bb:FindFirstChild("HpBg")
		local fill = hpBg and hpBg:FindFirstChild("HpFill")
		local text = hpBg and hpBg:FindFirstChild("HpText")
		if fill then
			fill.Size = UDim2.fromScale(frac, 1)
			fill.BackgroundColor3 = color
		end
		if text then
			text.Text = string.format("%d / %d", math.max(0, math.floor(opts.hp + 0.5)), opts.maxHp)
		end
	end
end

-- Floating "-N HP" tween above the avatar. Used after a lost round.
function Arena.ShowDamagePopup(podium, amount)
	if not podium or not podium.avatar then return end
	local body = podium.avatar.PrimaryPart
	if not body or amount <= 0 then return end

	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(110, 32)
	bb.StudsOffset = Vector3.new(0, body.Size.Y / 2 + 5, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Parent = body

	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Text = string.format("-%d HP", amount)
	label.Font = Enum.Font.GothamBold
	label.TextSize = 24
	label.TextColor3 = Color3.fromRGB(255, 90, 90)
	label.TextStrokeTransparency = 0.2
	label.Parent = bb

	local rise = TweenService:Create(bb,
		TweenInfo.new(1.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ StudsOffset = Vector3.new(0, body.Size.Y / 2 + 10, 0) })
	local fade = TweenService:Create(label,
		TweenInfo.new(1.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ TextTransparency = 1, TextStrokeTransparency = 1 })
	rise:Play()
	fade:Play()
	task.delay(1.4, function() if bb.Parent then bb:Destroy() end end)
end

-- Brief flash + popup when a round is won. Visual sugar only.
function Arena.ShowWinPopup(podium)
	if not podium or not podium.avatar then return end
	local body = podium.avatar.PrimaryPart
	if not body then return end

	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(110, 32)
	bb.StudsOffset = Vector3.new(0, body.Size.Y / 2 + 5, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Parent = body

	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Text = "WIN!"
	label.Font = Enum.Font.GothamBold
	label.TextSize = 24
	label.TextColor3 = Color3.fromRGB(120, 240, 140)
	label.TextStrokeTransparency = 0.2
	label.Parent = bb

	local rise = TweenService:Create(bb,
		TweenInfo.new(1.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ StudsOffset = Vector3.new(0, body.Size.Y / 2 + 10, 0) })
	local fade = TweenService:Create(label,
		TweenInfo.new(1.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ TextTransparency = 1, TextStrokeTransparency = 1 })
	rise:Play()
	fade:Play()
	task.delay(1.4, function() if bb.Parent then bb:Destroy() end end)
end

-- ─── Little Legend prefab ────────────────────────────────────────────────
--
-- A custom Humanoid model per podium — the on-podium avatar. NOT the
-- player's Roblox character. CharacterAutoLoads stays false in Main.server;
-- this prefab is what the player sees and right-clicks to move.
--
-- Source priority:
--   1. ReplicatedStorage.LittleLegend (if a Model is present, clone it).
--   2. Built inline by buildDefaultPrefab (cube body + head + Humanoid +
--      HumanoidRootPart).
--
-- Walking: each prefab has a Humanoid. The server hands network ownership of
-- the HumanoidRootPart to the assigned player so the client can call
-- Humanoid:MoveTo with no replication round-trip. PlayerWalk on the client
-- finds its prefab by attribute (OwnerSlot = slotIndex) and walks it.

local function buildDefaultPrefab()
	local model = Instance.new("Model")
	model.Name = "LittleLegend"

	-- HumanoidRootPart: ANCHORED. Movement is a client-side CFrame tween in
	-- PlayerWalk (no Roblox Humanoid:MoveTo, no physics, no jiggle) — TFT
	-- Little Legend style. The Humanoid still exists below for animation
	-- hooks later but we drive position ourselves.
	local hrp = Instance.new("Part")
	hrp.Name = "HumanoidRootPart"
	hrp.Size = Vector3.new(2, 2, 1)
	hrp.Transparency = 1
	hrp.Anchored = true
	hrp.CanCollide = false
	hrp.CanQuery = false
	hrp.TopSurface = Enum.SurfaceType.Smooth
	hrp.BottomSurface = Enum.SurfaceType.Smooth
	hrp.Parent = model
	model.PrimaryPart = hrp

	local body = Instance.new("Part")
	body.Name = "Body"
	body.Size = Vector3.new(3, 4, 3)
	body.Color = Color3.fromRGB(120, 160, 220)
	body.Material = Enum.Material.SmoothPlastic
	body.CanCollide = true
	body.CanQuery = false
	body.Parent = model

	local bodyWeld = Instance.new("Weld")
	bodyWeld.Part0 = hrp
	bodyWeld.Part1 = body
	bodyWeld.C0 = CFrame.new(0, -1, 0)   -- body sits a touch below HRP
	bodyWeld.Parent = hrp

	local head = Instance.new("Part")
	head.Name = "Head"
	head.Size = Vector3.new(2, 1.6, 2)
	head.Color = Color3.fromRGB(220, 195, 165)
	head.Material = Enum.Material.SmoothPlastic
	head.CanCollide = false
	head.CanQuery = false
	head.Parent = model

	local headWeld = Instance.new("Weld")
	headWeld.Part0 = body
	headWeld.Part1 = head
	headWeld.C0 = CFrame.new(0, body.Size.Y / 2 + head.Size.Y / 2, 0)
	headWeld.Parent = body

	-- Humanoid is kept so we can hook animations later (idle / walk / emote),
	-- but we drive position ourselves — AutoRotate off, PlatformStand on so
	-- the humanoid state machine doesn't try to push the (anchored) HRP.
	local humanoid = Instance.new("Humanoid")
	humanoid.RigType = Enum.HumanoidRigType.R15
	humanoid.AutoRotate = false
	humanoid.WalkSpeed = 0
	humanoid.JumpHeight = 0
	humanoid.BreakJointsOnDeath = false
	humanoid.PlatformStand = true
	humanoid.Parent = model

	return model
end

local function getPrefab()
	local stored = ReplicatedStorage:FindFirstChild("LittleLegend")
	if stored and stored:IsA("Model") then
		return stored:Clone()
	end
	return buildDefaultPrefab()
end

local seatState = {}   -- [player] = { prefab, podium }

function Arena.SeatPlayerCharacter(podium, player)
	if not podium or not podium.avatar or not player then return end

	-- Idempotent: tear down any prior prefab for this player.
	Arena.UnseatPlayerCharacter(player)

	local avatarFolder = podium.avatar:FindFirstChild("Avatar") or podium.avatar
	local prefab = getPrefab()
	local hrp = prefab:FindFirstChild("HumanoidRootPart")
	local humanoid = prefab:FindFirstChildOfClass("Humanoid")
	if not hrp or not humanoid then
		warn("[Arena] LittleLegend prefab missing HumanoidRootPart or Humanoid")
		prefab:Destroy()
		return
	end

	-- Position on the Stand top, facing the board.
	local sx = podium.avatar:GetAttribute("SpawnX") or 0
	local sy = podium.avatar:GetAttribute("SpawnY") or 0
	local sz = podium.avatar:GetAttribute("SpawnZ") or 0
	local fx = podium.avatar:GetAttribute("FaceX") or 1
	local fz = podium.avatar:GetAttribute("FaceZ") or 0
	prefab:PivotTo(CFrame.lookAt(Vector3.new(sx, sy, sz), Vector3.new(sx + fx, sy, sz + fz)))

	-- Tag for the client. PlayerWalk finds its prefab by walking workspace
	-- once on Init and matching this attribute. Also written on the HRP so
	-- the client can locate the part directly without descending the model.
	prefab:SetAttribute("OwnerSlot", podium.index)
	hrp:SetAttribute("OwnerSlot", podium.index)

	prefab.Parent = avatarFolder

	-- HRP is anchored — no network-owner needed. PlayerWalk on the client
	-- writes HRP.CFrame directly; since the part is anchored, replication
	-- treats the client as the position authority and replicates back to
	-- the server.

	seatState[player] = { prefab = prefab, podium = podium }
end

function Arena.UnseatPlayerCharacter(player)
	local entry = seatState[player]
	if not entry then return end
	seatState[player] = nil
	if entry.prefab then entry.prefab:Destroy() end
end

return Arena
