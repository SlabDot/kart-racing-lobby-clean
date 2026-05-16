--[[
	PatronStatue — per-podium mini figurine of the player's chosen patron
	god. Matches TFT Set 17's "patron statue" on the corner of your board.

	A small stone pedestal is built at boot on each podium (so the spot is
	visible even before the patron ceremony). Once a player picks a patron
	(or aligns with a god at Stage 5), `SetPatron(podium, godId, opts)`
	swaps in a tinted figurine + nameplate.

	Two slots per podium:
	  • slot = "self"  — owner's patron, far-left of the board.
	  • slot = "rival" — current PvP opponent's patron, far-right of the
	                     board. Set by CombatService at combat start, cleared
	                     at combat end.

	Public:
	  Build(podium)                    — one-shot at boot.
	  SetPatron(podium, godId, opts)   — render the figurine. opts.slot is
	                                     "self" (default) or "rival".
	  ClearPatron(podium, slot)        — hide the figurine in one slot.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SpaceGods = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("SpaceGods"))
local Config    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))

local PatronStatue = {}

local PEDESTAL_SIZE = Vector3.new(3.5, 2, 3.5)
local FIG_BODY      = Vector3.new(1.6, 2.6, 1.6)
local FIG_HEAD      = Vector3.new(1.4, 1.4, 1.4)

-- Two slot offsets in podium-local coordinates. Tucked into the corners
-- of the board (just inside the hex grid, behind the back row), so both
-- figurines read together with the bench/board in the same camera frame.
local function slotLocalPos(podium, slot)
	local bounds = podium.bounds
	local halfX = (bounds and bounds.halfX) or 24
	-- Inset slightly INSIDE the board edge — was halfX+6 (outside), now
	-- ~70% of halfX so both statues sit visibly above the back hex row.
	local sideX = halfX * 0.7
	if slot ~= "rival" then sideX = -sideX end
	local z     = (bounds and bounds.minZ or -20) + 3   -- in front of the back rim
	return sideX, z
end

local function tupleColor(t)
	if typeof(t) == "table" and #t >= 3 then
		return Color3.fromRGB(t[1], t[2], t[3])
	end
	return Color3.fromRGB(220, 220, 240)
end

-- Build one empty pedestal + named slot container. The figurine + plaque
-- are spawned in `SetPatron`; the pedestal stays put across rounds.
local function buildSlot(parent, cf, podium, slot)
	local localX, localZ = slotLocalPos(podium, slot)

	local model = Instance.new("Model")
	model.Name = "PatronStatue_" .. slot

	local base = Instance.new("Part")
	base.Name = "Pedestal"
	base.Anchored = true
	base.CanCollide = false
	base.Material = Enum.Material.Slate
	base.Color = Color3.fromRGB(70, 74, 90)
	base.Size = PEDESTAL_SIZE
	base.CFrame = cf * CFrame.new(localX, Config.Board.SurfaceY + PEDESTAL_SIZE.Y / 2, localZ)
	-- Attribute so the client's drag/raycast layer can identify a patron
	-- statue click. PatronSlot is "self" / "rival"; PatronOwnerSlot is the
	-- podium index so the client knows whose data to show.
	base:SetAttribute("PatronStatue", podium.index)
	base:SetAttribute("PatronSlot", slot)
	base.Parent = model

	-- Figurine holder (we re-build the figurine on each SetPatron call so
	-- color + glow swap cleanly when a player aligns to a different god).
	local figFolder = Instance.new("Folder")
	figFolder.Name = "Figurine"
	figFolder.Parent = model

	-- Plaque: nameplate on the front of the pedestal.
	local plaque = Instance.new("Part")
	plaque.Name = "Plaque"
	plaque.Anchored = true
	plaque.CanCollide = false
	plaque.Material = Enum.Material.SmoothPlastic
	plaque.Color = Color3.fromRGB(28, 30, 40)
	plaque.Size = Vector3.new(PEDESTAL_SIZE.X * 0.9, 0.8, 0.1)
	plaque.CFrame = cf * CFrame.new(localX,
		Config.Board.SurfaceY + 0.6,
		localZ + PEDESTAL_SIZE.Z / 2 + 0.06)
	plaque.Parent = model

	local surface = Instance.new("SurfaceGui")
	surface.Face = Enum.NormalId.Front
	surface.CanvasSize = Vector2.new(220, 40)
	surface.PixelsPerStud = 60
	surface.LightInfluence = 0
	surface.Parent = plaque

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "NameLabel"
	nameLabel.BackgroundTransparency = 1
	nameLabel.Size = UDim2.fromScale(1, 1)
	nameLabel.Font = Enum.Font.GothamBold
	nameLabel.TextScaled = true
	nameLabel.TextColor3 = Color3.fromRGB(150, 154, 170)
	nameLabel.Text = "—"
	nameLabel.Parent = surface

	model:SetAttribute("Slot", slot)
	model.Parent = parent

	return { model = model, base = base, figFolder = figFolder,
	         plaque = plaque, nameLabel = nameLabel,
	         localX = localX, localZ = localZ }
end

local slotsByPodium = {}    -- [podium] = { self = entry, rival = entry }

function PatronStatue.Build(podium)
	if not podium or not podium.model then return end
	local cf = podium.boardCFrame or podium.BoardCFrame
	if not cf then return end

	local folder = Instance.new("Folder")
	folder.Name = "PatronStatues"
	folder.Parent = podium.model

	slotsByPodium[podium] = {
		self  = buildSlot(folder, cf, podium, "self"),
		rival = buildSlot(folder, cf, podium, "rival"),
	}
end

-- Build the tinted figurine on the given slot's pedestal. Re-callable —
-- destroys any previous figurine first so swapping patrons mid-match
-- (e.g. alignment shifts) reads cleanly.
local function buildFigurine(entry, cf, color, icon)
	-- Clear old figurine parts.
	for _, child in ipairs(entry.figFolder:GetChildren()) do child:Destroy() end

	local px, pz = entry.localX, entry.localZ
	local baseTopY = Config.Board.SurfaceY + PEDESTAL_SIZE.Y

	local body = Instance.new("Part")
	body.Name = "Body"
	body.Anchored = true
	body.CanCollide = false
	body.Material = Enum.Material.SmoothPlastic
	body.Color = color
	body.Size = FIG_BODY
	body.CFrame = cf * CFrame.new(px, baseTopY + FIG_BODY.Y / 2, pz)
	body.Parent = entry.figFolder

	local head = Instance.new("Part")
	head.Name = "Head"
	head.Anchored = true
	head.CanCollide = false
	head.Material = Enum.Material.Neon
	head.Color = color
	head.Size = FIG_HEAD
	head.CFrame = cf * CFrame.new(px,
		baseTopY + FIG_BODY.Y + FIG_HEAD.Y / 2 - 0.1, pz)
	head.Parent = entry.figFolder

	-- Glow halo above the head — colored point light suggests divinity.
	local light = Instance.new("PointLight")
	light.Color = color
	light.Range = 10
	light.Brightness = 2
	light.Parent = head

	-- Glyph billboard above the figurine (the god's icon char).
	if icon then
		local bb = Instance.new("BillboardGui")
		bb.Adornee = head
		bb.Size = UDim2.fromOffset(60, 60)
		bb.StudsOffset = Vector3.new(0, 1.6, 0)
		bb.AlwaysOnTop = true
		bb.LightInfluence = 0
		bb.Parent = head

		local label = Instance.new("TextLabel")
		label.BackgroundTransparency = 1
		label.Size = UDim2.fromScale(1, 1)
		label.Font = Enum.Font.GothamBold
		label.TextSize = 36
		label.TextColor3 = color
		label.TextStrokeTransparency = 0.3
		label.Text = icon
		label.Parent = bb
	end
end

function PatronStatue.SetPatron(podium, godId, opts)
	opts = opts or {}
	local slot = opts.slot or "self"
	local slots = slotsByPodium[podium]
	if not slots then return end
	local entry = slots[slot]
	if not entry then return end

	local def = SpaceGods.Get(godId)
	if not def then
		PatronStatue.ClearPatron(podium, slot)
		return
	end

	local color = tupleColor(def.color)
	local cf = podium.boardCFrame or podium.BoardCFrame
	buildFigurine(entry, cf, color, def.icon)

	entry.nameLabel.Text = string.upper(def.name or "?")
	entry.nameLabel.TextColor3 = color

	-- Stamp the god id on the pedestal so a client click can resolve it
	-- via SpaceGods.Get without round-tripping the server.
	if entry.base then
		entry.base:SetAttribute("PatronGodId", godId)
	end
end

function PatronStatue.ClearPatron(podium, slot)
	local slots = slotsByPodium[podium]
	if not slots then return end
	local entry = slots[slot or "self"]
	if not entry then return end
	for _, child in ipairs(entry.figFolder:GetChildren()) do child:Destroy() end
	entry.nameLabel.Text = "—"
	entry.nameLabel.TextColor3 = Color3.fromRGB(150, 154, 170)
	if entry.base then
		entry.base:SetAttribute("PatronGodId", nil)
	end
end

return PatronStatue
