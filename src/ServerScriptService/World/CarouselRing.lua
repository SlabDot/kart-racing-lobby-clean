--[[
	CarouselRing — physical ring + pedestals at the centre of the lobby.

	The ring is a flat disc at `Config.Arena.PodiumOrigin` with N pedestal
	anchors evenly spaced around its rim. The disc stays visible
	permanently as decoration; pedestal contents (champion stand-ins +
	item icons + claim labels) appear during `kind = "carousel"` rounds
	and clear afterwards.

	Today no rounds are scheduled as `kind = "carousel"` (every X-4 became
	a Space God round — see `docs/tft/space-gods.md`), so the ring sits
	dormant. It's kept ready for future modes that re-enable carousels and
	for the design captured in `docs/tft/carousel.md`.

	Public:
	  Build(parent, originCFrame)         — one-shot at boot.
	  Show(pedestalData)                  — populate pedestals. Each entry:
	      { championId, componentId, displayName? }
	  MarkClaimed(index, claimerName)     — grey out one pedestal + label.
	  Hide()                              — clear all pedestal contents.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Items     = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))

local CarouselRing = {}

local RING_RADIUS    = 28
local DISC_THICKNESS = 1.5
local PEDESTAL_COUNT = 9     -- max alive players + 1; sized for full lobby
local PEDESTAL_SIZE  = Vector3.new(4, 2, 4)

local discPart                 -- the floor disc
local pedestalAnchors = {}     -- 1..N: { pedestal, slotFolder } — slotFolder is parent for spawned content

local function buildDisc(parent, originCFrame)
	local disc = Instance.new("Part")
	disc.Name = "RingDisc"
	disc.Anchored = true
	disc.CanCollide = true
	disc.Shape = Enum.PartType.Cylinder
	-- A Cylinder part orients along its X axis. Rotate so the round face
	-- points up (Y) — i.e. it's a flat disc on the ground.
	disc.Size = Vector3.new(DISC_THICKNESS, RING_RADIUS * 2, RING_RADIUS * 2)
	disc.Material = Enum.Material.Marble
	disc.Color = Color3.fromRGB(78, 86, 110)
	disc.CFrame = originCFrame
		* CFrame.new(0, DISC_THICKNESS / 2, 0)
		* CFrame.Angles(0, 0, math.rad(90))
	disc.Parent = parent

	-- Decorative gold rim — a thin Neon torus stand-in (cylinder shell).
	local rim = Instance.new("Part")
	rim.Name = "RingRim"
	rim.Anchored = true
	rim.CanCollide = false
	rim.Shape = Enum.PartType.Cylinder
	rim.Size = Vector3.new(0.4, (RING_RADIUS + 0.4) * 2, (RING_RADIUS + 0.4) * 2)
	rim.Material = Enum.Material.Neon
	rim.Color = Color3.fromRGB(255, 196, 64)
	rim.Transparency = 0.4
	rim.CFrame = originCFrame
		* CFrame.new(0, DISC_THICKNESS + 0.05, 0)
		* CFrame.Angles(0, 0, math.rad(90))
	rim.Parent = parent

	return disc
end

local function buildPedestal(parent, originCFrame, index)
	-- Even angular spacing around the rim. Offset by half-step so the
	-- pedestals sit between the cardinal axes (looks nicer than one
	-- straight in front of every podium).
	local angle = (index - 1) / PEDESTAL_COUNT * math.pi * 2 + math.pi / PEDESTAL_COUNT
	local r = RING_RADIUS - 4    -- pull in 4 studs from rim

	local pedestal = Instance.new("Part")
	pedestal.Name = "Pedestal_" .. index
	pedestal.Anchored = true
	pedestal.CanCollide = true
	pedestal.Shape = Enum.PartType.Cylinder
	pedestal.Size = Vector3.new(PEDESTAL_SIZE.Y, PEDESTAL_SIZE.X, PEDESTAL_SIZE.Z)
	pedestal.Material = Enum.Material.Marble
	pedestal.Color = Color3.fromRGB(54, 60, 80)
	pedestal.CFrame = originCFrame
		* CFrame.new(math.cos(angle) * r, DISC_THICKNESS + PEDESTAL_SIZE.Y / 2, math.sin(angle) * r)
		* CFrame.Angles(0, 0, math.rad(90))
	pedestal:SetAttribute("Index", index)
	pedestal:SetAttribute("Angle", angle)
	pedestal.Parent = parent

	-- Content slot: a Folder + invisible anchor part above the pedestal
	-- top where the champion model and item billboard get parented.
	local slotFolder = Instance.new("Folder")
	slotFolder.Name = "Slot"
	slotFolder.Parent = pedestal

	local anchor = Instance.new("Part")
	anchor.Name = "Anchor"
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.Transparency = 1
	anchor.Size = Vector3.new(0.4, 0.4, 0.4)
	anchor.CFrame = originCFrame * CFrame.new(
		math.cos(angle) * r,
		DISC_THICKNESS + PEDESTAL_SIZE.Y + 0.3,
		math.sin(angle) * r
	)
	anchor.Parent = pedestal

	return { pedestal = pedestal, slotFolder = slotFolder, anchor = anchor }
end

function CarouselRing.Build(parent, originCFrame)
	local existing = parent:FindFirstChild("CarouselRing")
	if existing then existing:Destroy() end
	local folder = Instance.new("Folder")
	folder.Name = "CarouselRing"
	folder.Parent = parent

	discPart = buildDisc(folder, originCFrame)
	pedestalAnchors = {}
	for i = 1, PEDESTAL_COUNT do
		pedestalAnchors[i] = buildPedestal(folder, originCFrame, i)
	end
	return folder
end

-- Build a placeholder champion stand-in for a pedestal: a small coloured
-- block with the champion name overhead. Replace with real models later;
-- the slot anchor + naming convention stay the same.
local function buildChampionPlaceholder(parent, anchor, championId)
	local def = Champions.Get(championId)
	local color = (def and def.color) or Color3.fromRGB(180, 180, 200)
	local name  = (def and def.name) or championId or "?"

	local model = Instance.new("Model")
	model.Name = "Champion"

	local body = Instance.new("Part")
	body.Name = "Body"
	body.Anchored = true
	body.CanCollide = false
	body.Size = Vector3.new(2.4, 4, 2.4)
	body.Color = color
	body.Material = Enum.Material.SmoothPlastic
	body.CFrame = anchor.CFrame + Vector3.new(0, body.Size.Y / 2, 0)
	body.Parent = model
	model.PrimaryPart = body

	local head = Instance.new("Part")
	head.Anchored = true
	head.CanCollide = false
	head.Shape = Enum.PartType.Ball
	head.Size = Vector3.new(1.6, 1.6, 1.6)
	head.Color = color:Lerp(Color3.new(1, 1, 1), 0.25)
	head.Material = Enum.Material.SmoothPlastic
	head.CFrame = body.CFrame + Vector3.new(0, body.Size.Y / 2 + head.Size.Y / 2, 0)
	head.Parent = model

	-- Name billboard.
	local bb = Instance.new("BillboardGui")
	bb.Adornee = head
	bb.Size = UDim2.fromOffset(140, 28)
	bb.StudsOffset = Vector3.new(0, 1.6, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Parent = head

	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = Enum.Font.GothamBold
	label.TextSize = 16
	label.TextColor3 = Color3.fromRGB(255, 235, 170)
	label.TextStrokeTransparency = 0.3
	label.Text = name
	label.Parent = bb

	model.Parent = parent
	return model
end

-- Build a small floating item icon above the champion: a coloured cube +
-- name label. Visual stand-in; replace with real item icons later.
local function buildItemFloater(parent, anchor, componentId)
	local def = Items.Get(componentId)
	local color = (def and def.color) or Color3.fromRGB(200, 200, 220)
	local name  = (def and def.name)  or componentId or "?"

	local cube = Instance.new("Part")
	cube.Name = "ItemFloater"
	cube.Anchored = true
	cube.CanCollide = false
	cube.CanQuery = false
	cube.Size = Vector3.new(1.2, 1.2, 1.2)
	cube.Material = Enum.Material.Neon
	cube.Color = color
	cube.Transparency = 0.2
	cube.CFrame = anchor.CFrame + Vector3.new(0, 7.4, 0)
	cube.Parent = parent

	local bb = Instance.new("BillboardGui")
	bb.Adornee = cube
	bb.Size = UDim2.fromOffset(120, 22)
	bb.StudsOffset = Vector3.new(0, 1.4, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Parent = cube

	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = Enum.Font.GothamMedium
	label.TextSize = 14
	label.TextColor3 = Color3.fromRGB(220, 230, 255)
	label.TextStrokeTransparency = 0.4
	label.Text = name
	label.Parent = bb

	return cube
end

local function buildClaimBanner(parent, anchor)
	local bb = Instance.new("BillboardGui")
	bb.Name = "ClaimBanner"
	bb.Adornee = anchor
	bb.Size = UDim2.fromOffset(180, 26)
	bb.StudsOffset = Vector3.new(0, -2.2, 0)   -- below the pedestal top
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Enabled = false
	bb.Parent = anchor

	local label = Instance.new("TextLabel")
	label.Name = "Label"
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = Enum.Font.GothamBold
	label.TextSize = 16
	label.TextColor3 = Color3.fromRGB(120, 220, 140)
	label.TextStrokeTransparency = 0.3
	label.Text = ""
	label.Parent = bb

	return bb
end

local function clearSlot(entry)
	if not entry then return end
	for _, child in ipairs(entry.slotFolder:GetChildren()) do
		child:Destroy()
	end
	-- Restore default pedestal colour (in case it was greyed by MarkClaimed).
	entry.pedestal.Color = Color3.fromRGB(54, 60, 80)
	local banner = entry.anchor:FindFirstChild("ClaimBanner")
	if banner then banner:Destroy() end
end

-- Populate pedestals with placeholder champion + item visuals. Pedestal i
-- comes from pedestalData[i] = { championId, componentId }.
function CarouselRing.Show(pedestalData)
	pedestalData = pedestalData or {}
	for i = 1, PEDESTAL_COUNT do
		local entry = pedestalAnchors[i]
		clearSlot(entry)
		local data = pedestalData[i]
		if entry and data then
			buildChampionPlaceholder(entry.slotFolder, entry.anchor, data.championId)
			buildItemFloater(entry.slotFolder, entry.anchor, data.componentId)
			buildClaimBanner(entry.slotFolder, entry.anchor)
		end
	end
end

function CarouselRing.MarkClaimed(index, claimerName)
	local entry = pedestalAnchors[index]
	if not entry then return end
	entry.pedestal.Color = Color3.fromRGB(36, 38, 50)
	-- Dim the model (placeholder fade).
	for _, m in ipairs(entry.slotFolder:GetChildren()) do
		if m:IsA("Model") and m.PrimaryPart then
			for _, p in ipairs(m:GetDescendants()) do
				if p:IsA("BasePart") then p.Transparency = math.max(p.Transparency, 0.5) end
			end
		end
	end
	local banner = entry.anchor:FindFirstChild("ClaimBanner")
	if banner then
		banner.Enabled = true
		banner.Label.Text = "TAKEN — " .. (claimerName or "?")
	end
end

function CarouselRing.Hide()
	for i = 1, PEDESTAL_COUNT do clearSlot(pedestalAnchors[i]) end
end

return CarouselRing
