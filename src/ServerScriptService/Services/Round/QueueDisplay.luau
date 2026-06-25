--@title: QueueDisplay
--[[@description: Server-side renderer for the queue station screens + teleporters. For each pad
	it builds a SurfaceGui on the station's Screen panel (occupant avatar + name + level, with the
	station's shared joined/needed count on top) and disables that pad's Teleporter effects until
	the pad is occupied. Server-authoritative: built once and replicated, so every client sees the
	same thing. Driven by LobbyQueueService's occupancy snapshot (QueueDisplay.apply). ]]

local Players = game:GetService("Players")
local ServerScriptService = game:GetService("ServerScriptService")

local DataService = require(ServerScriptService.Services.DataService)

local QueueDisplay = {}

type SlotRefs = { holder: Frame, avatar: ImageLabel, name: TextLabel, level: TextLabel, flame: TextLabel }
type PanelRefs = { header: TextLabel, slots: { SlotRefs } }
local byStation: { [string]: { [number]: PanelRefs } } = {}
local teleByStation: { [string]: { [number]: { Instance } } } = {}

local EMPTY_BG = Color3.fromRGB(18, 22, 34)
local FILLED_BG = Color3.fromRGB(26, 32, 50)
local ACCENT = Color3.fromRGB(120, 90, 255)
local GOLD = Color3.fromRGB(240, 210, 90)

local EFFECT_CLASSES = { "Beam", "ParticleEmitter", "PointLight", "SpotLight", "SurfaceLight", "Highlight", "Trail" }

-- Per-pad teleporter tint, keyed by pad index within a station (Pad 1/2/3).
local PAD_COLORS: { [number]: Color3 } = {
	[1] = Color3.fromRGB(120, 200, 255), -- light blue
	[2] = Color3.fromRGB(150, 240, 170), -- light green
	[3] = Color3.fromRGB(200, 150, 255), -- light purple
}

local function colorizeEffects(effects: { Instance }, color: Color3)
	for _, fx in effects do
		if fx:IsA("Beam") or fx:IsA("ParticleEmitter") or fx:IsA("Trail") then
			(fx :: any).Color = ColorSequence.new(color)
		elseif fx:IsA("Light") then
			(fx :: any).Color = color
		elseif fx:IsA("Highlight") then
			(fx :: Highlight).OutlineColor = color;
			(fx :: Highlight).FillColor = color
		end
	end
end

local function isEffect(inst: Instance): boolean
	for _, cls in EFFECT_CLASSES do
		if inst:IsA(cls) then
			return true
		end
	end
	return false
end

local function levelOf(player: Player): number?
	local ls = player:FindFirstChild("leaderstats")
	local lvl = ls and ls:FindFirstChild("Level")
	return lvl and lvl:IsA("ValueBase") and (lvl :: any).Value or nil
end

local function streakOf(player: Player): number
	return tonumber(DataService:Get(player, "WinStreak")) or 0
end

local function makeLabel(holder: Instance, name: string, posY: number, sizeY: number, color: Color3, font: Enum.Font): TextLabel
	local l = Instance.new("TextLabel")
	l.Name = name
	l.AnchorPoint = Vector2.new(0.5, 0.5)
	l.Position = UDim2.fromScale(0.5, posY)
	l.Size = UDim2.fromScale(0.95, sizeY)
	l.BackgroundTransparency = 1
	l.Text = ""
	l.TextColor3 = color
	l.TextScaled = true
	l.Font = font
	l.Parent = holder
	return l
end

-- The screen mesh is a thin flat panel: its big display face is perpendicular to the part's
-- THINNEST axis. Pick that axis's face whose normal points toward the player (pad center).
-- (The authored SurfaceGui's Face=Front sits on the thin EDGE — a sliver — so don't trust it,
-- and faceToward can pick a sliver face too.)
local function screenFace(part: BasePart, target: Vector3): Enum.NormalId
	local cf, size = part.CFrame, part.Size
	local toTarget = target - part.Position
	local a, b
	if size.X <= size.Y and size.X <= size.Z then
		a, b = { Enum.NormalId.Right, cf.RightVector }, { Enum.NormalId.Left, -cf.RightVector }
	elseif size.Y <= size.X and size.Y <= size.Z then
		a, b = { Enum.NormalId.Top, cf.UpVector }, { Enum.NormalId.Bottom, -cf.UpVector }
	else
		a, b = { Enum.NormalId.Back, cf.LookVector }, { Enum.NormalId.Front, -cf.LookVector }
	end
	return if (a[2] :: Vector3):Dot(toTarget) >= (b[2] :: Vector3):Dot(toTarget) then a[1] else b[1]
end

-- One profile cell (avatar + name + level), placed by the corner grid in buildPanel.
local function buildSlot(parent: Frame, pos: UDim2, size: UDim2): SlotRefs
	local cell = Instance.new("Frame")
	cell.Name = "Slot"
	cell.AnchorPoint = Vector2.new(0.5, 0.5)
	cell.Position = pos
	cell.Size = size
	cell.BackgroundColor3 = EMPTY_BG
	cell.BorderSizePixel = 0
	cell.Parent = parent
	local cc = Instance.new("UICorner")
	cc.CornerRadius = UDim.new(0, 10)
	cc.Parent = cell

	local avatar = Instance.new("ImageLabel")
	avatar.Name = "Avatar"
	avatar.AnchorPoint = Vector2.new(0.5, 0)
	avatar.Position = UDim2.fromScale(0.5, 0.05)
	avatar.Size = UDim2.fromScale(0.66, 0.58)
	avatar.BackgroundColor3 = Color3.fromRGB(10, 12, 20)
	avatar.BorderSizePixel = 0
	avatar.Image = ""
	avatar.Visible = false
	avatar.Parent = cell
	-- Keep the headshot square no matter the cell shape (2v2/3v3 cells are narrow).
	local ar = Instance.new("UIAspectRatioConstraint")
	ar.AspectRatio = 1
	ar.Parent = avatar
	local ac = Instance.new("UICorner")
	ac.CornerRadius = UDim.new(0, 10)
	ac.Parent = avatar
	local stroke = Instance.new("UIStroke")
	stroke.Color = ACCENT
	stroke.Thickness = 2
	stroke.Parent = avatar

	local name = makeLabel(cell, "PlayerName", 0.92, 0.14, Color3.fromRGB(225, 225, 240), Enum.Font.GothamMedium)

	-- Level badge pinned to the LEFT, streak fire count to the RIGHT.
	local level = Instance.new("TextLabel")
	level.Name = "Level"
	level.AnchorPoint = Vector2.new(0, 0)
	level.Position = UDim2.fromScale(0.04, 0.04)
	level.Size = UDim2.fromScale(0.34, 0.18)
	level.BackgroundColor3 = Color3.fromRGB(40, 120, 230)
	level.Text = ""
	level.TextColor3 = Color3.new(1, 1, 1)
	level.TextScaled = true
	level.Font = Enum.Font.GothamBold
	level.Visible = false
	level.Parent = cell
	local lc = Instance.new("UICorner")
	lc.CornerRadius = UDim.new(0, 6)
	lc.Parent = level

	local flame = Instance.new("TextLabel")
	flame.Name = "Flame"
	flame.AnchorPoint = Vector2.new(1, 0)
	flame.Position = UDim2.fromScale(0.96, 0.04)
	flame.Size = UDim2.fromScale(0.4, 0.18)
	flame.BackgroundTransparency = 1
	flame.Text = ""
	flame.TextColor3 = Color3.fromRGB(255, 170, 60)
	flame.TextScaled = true
	flame.TextXAlignment = Enum.TextXAlignment.Right
	flame.Font = Enum.Font.GothamBold
	flame.Visible = false
	flame.Parent = cell

	return { holder = cell, avatar = avatar, name = name, level = level, flame = flame }
end

-- teamSize profile cells in a near-square grid (1->full, 2->row, 4->2x2 corners, ...).
local function buildPanel(panelPart: BasePart, face: Enum.NormalId, teamSize: number): PanelRefs
	for _, existing in panelPart:GetChildren() do
		if existing:IsA("SurfaceGui") then
			existing:Destroy()
		end
	end

	local sg = Instance.new("SurfaceGui")
	sg.Name = "QueueDisplay"
	sg.Face = face
	sg.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	sg.PixelsPerStud = 50
	sg.LightInfluence = 0
	sg.Brightness = 2
	sg.AlwaysOnTop = false
	sg.Parent = panelPart

	local holder = Instance.new("Frame")
	holder.Size = UDim2.fromScale(1, 1)
	holder.BackgroundColor3 = EMPTY_BG
	holder.BorderSizePixel = 0
	holder.Parent = sg

	local header = makeLabel(holder, "Header", 0.06, 0.1, Color3.fromRGB(255, 255, 255), Enum.Font.GothamBold)
	header.Text = "0/0"

	local content = Instance.new("Frame")
	content.Name = "Content"
	content.Position = UDim2.fromScale(0.02, 0.13)
	content.Size = UDim2.fromScale(0.96, 0.85)
	content.BackgroundTransparency = 1
	content.Parent = holder

	local n = math.max(1, teamSize)
	local cols = math.ceil(math.sqrt(n))
	local rows = math.ceil(n / cols)
	local gap = 0.04
	local slots: { SlotRefs } = {}
	for i = 0, n - 1 do
		local col, row = i % cols, math.floor(i / cols)
		local cw, ch = 1 / cols, 1 / rows
		local pos = UDim2.fromScale((col + 0.5) * cw, (row + 0.5) * ch)
		local size = UDim2.fromScale(cw - gap, ch - gap)
		slots[i + 1] = buildSlot(content, pos, size)
	end

	return { header = header, slots = slots }
end

local function fillSlot(slot: SlotRefs, userId: number?)
	if userId and userId ~= 0 then
		slot.holder.BackgroundColor3 = FILLED_BG
		slot.avatar.Visible = true
		slot.avatar.Image = "rbxthumb://type=AvatarHeadShot&id=" .. userId .. "&w=150&h=150"
		local p = Players:GetPlayerByUserId(userId)
		slot.name.Text = if p then p.DisplayName else ("User " .. userId)
		local lvl = if p then levelOf(p) else nil
		slot.level.Visible = lvl ~= nil
		slot.level.Text = if lvl then tostring(lvl) else ""
		local streak = if p then streakOf(p) else 0
		slot.flame.Visible = streak > 0
		if streak > 0 then
			slot.flame.Text = "🔥" .. streak
		end
	else
		slot.holder.BackgroundColor3 = EMPTY_BG
		slot.avatar.Visible = false
		slot.name.Text = "···"
		slot.level.Visible = false
		slot.flame.Visible = false
	end
end

local function updatePad(refs: PanelRefs, members: { number })
	for i, slot in refs.slots do
		fillSlot(slot, members[i])
	end
end

local function setEffects(effects: { Instance }, on: boolean)
	for _, fx in effects do
		if fx:IsA("Beam") or fx:IsA("ParticleEmitter") or fx:IsA("Trail") or fx:IsA("Light") or fx:IsA("Highlight") then
			(fx :: any).Enabled = on
		end
	end
end

-- Match each parsed pad to the Que slot whose teleporter sits closest to it (XZ), so effects
-- light on the right slot regardless of "Pad N" naming/order. Effects start off.
local function mapTeleporters(station)
	local pads = station.folder:FindFirstChild("Pads") or station.folder:FindFirstChild("Queque")
	if not pads then
		return
	end
	local slots: { { pos: Vector3, effects: { Instance } } } = {}
	local teleCount, fxCount = 0, 0
	for _, slotModel in pads:GetChildren() do
		local tele = slotModel:FindFirstChild("Teleporter")
		if not tele then
			continue
		end
		teleCount += 1
		local effects: { Instance } = {}
		for _, d in tele:GetDescendants() do
			if isEffect(d) then
				(d :: any).Enabled = false
				fxCount += 1
				table.insert(effects, d)
			end
		end
		-- Tint by the slot's "Pad N" name so the runtime matches the colours authored in Workspace.
		local padNum = tonumber(slotModel.Name:match("(%d+)%s*$"))
		local color = padNum and PAD_COLORS[padNum]
		if color then
			colorizeEffects(effects, color)
		end

		local zone = tele:FindFirstChild("ZoneVolume")
		local pos: Vector3
		if zone and zone:IsA("BasePart") then
			pos = zone.Position
		elseif tele:IsA("PVInstance") then
			pos = tele:GetPivot().Position
		else
			pos = slotModel:IsA("PVInstance") and slotModel:GetPivot().Position or Vector3.zero
		end
		table.insert(slots, { pos = pos, effects = effects })
	end
	print(string.format("[QueueDisplay] %s: %d teleporters, %d effect(s) disabled", station.name, teleCount, fxCount))

	local map: { [number]: { Instance } } = {}
	local used: { [number]: boolean } = {}
	for _, pad in station.pads do
		local bestIdx, bestDist = nil, math.huge
		for i, slot in slots do
			if not used[i] then
				local dx, dz = slot.pos.X - pad.center.X, slot.pos.Z - pad.center.Z
				local d = dx * dx + dz * dz
				if d < bestDist then
					bestDist = d
					bestIdx = i
				end
			end
		end
		if bestIdx then
			used[bestIdx] = true
			map[pad.index] = slots[bestIdx].effects
		end
	end
	teleByStation[station.name] = map
end

-- Build the screens + teleporter map for every station (call once, server-side).
function QueueDisplay.build(stations: { any })
	print(string.format("[QueueDisplay] building %d station(s)", #stations))
	for _, station in stations do
		local ok, err = pcall(function()
			byStation[station.name] = {}
			local built = 0
			for _, pad in station.pads do
				if pad.panel then
					byStation[station.name][pad.index] = buildPanel(pad.panel, screenFace(pad.panel, pad.center), station.teamSize)
					built += 1
				end
			end
			print(string.format("[QueueDisplay] %s: %d pad(s), %d screen(s) built", station.name, #station.pads, built))
			mapTeleporters(station)
		end)
		if not ok then
			warn(string.format("[QueueDisplay] station %q failed: %s", station.name, tostring(err)))
		end
	end
end

-- Apply an occupancy snapshot ({ [stationName] = { capacity, count, countdown, pads } }).
function QueueDisplay.apply(snapshot: { [string]: any })
	for stationName, info in snapshot do
		local pads = info.pads or {}
		local stationPanels = byStation[stationName]
		if stationPanels then
			-- Per-pad header: players on THIS pad / players needed per pad (teamSize).
			local teamSize = tonumber(info.teamSize) or 1
			for padIndex, refs in stationPanels do
				local members = pads[padIndex] or {}
				refs.header.Text = if info.countdown then "Starting…" else `{#members}/{teamSize}`
				updatePad(refs, members)
			end
		end
		local stationTele = teleByStation[stationName]
		if stationTele then
			for padIndex, effects in stationTele do
				local members = pads[padIndex]
				setEffects(effects, members ~= nil and #members > 0)
			end
		end
	end
end

return QueueDisplay
