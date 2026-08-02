--@title: QueueDisplay
--[[@description: Server-side renderer for the queue station screens + teleporters. For each pad it
	builds a SurfaceGui on the station's Screen panel — one cell per team slot, each the same authored
	card the training board uses (headshot, level, win streak, device), with the pad's joined/needed
	count on top — and disables that pad's Teleporter effects until the pad is occupied.
	Server-authoritative: built once and replicated, so every client sees the same thing. Driven by
	LobbyQueueService's occupancy snapshot (QueueDisplay.apply). ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local PlayerCard = require(ReplicatedStorage.Scripts.PlayerCard)
local Import = require(script:FindFirstAncestor("Services").Import)
local ProfileInfo = Import("ProfileInfo")

local QueueDisplay = {}

-- A slot is either a clone of the authored card or, if that prefab isn't in the place, the
-- code-drawn cell PlayerCard falls back to.
type SlotRefs = { card: Frame?, refs: PlayerCard.Refs? }
type HeaderRefs = { title: TextLabel, shadow: TextLabel }
type PanelRefs = { header: HeaderRefs, slots: { SlotRefs } }
local byStation: { [string]: { [number]: PanelRefs } } = {}
local teleByStation: { [string]: { [number]: { Instance } } } = {}

local EMPTY_BG = Color3.fromRGB(18, 22, 34)
local ACCENT = Color3.fromRGB(120, 90, 255)
local WAITING = Color3.fromRGB(255, 190, 80) -- the seats can still fill
local GO = Color3.fromRGB(130, 245, 160) -- committed, the match is leaving

local function colored(text: string, color: Color3): string
	return string.format('<font color="rgb(%d,%d,%d)">%s</font>',
		math.round(color.R * 255), math.round(color.G * 255), math.round(color.B * 255), text)
end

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

-- The header is drawn twice like every authored string in this game (docs: shadow twins) — a dark
-- copy a hair below the white one — so the count reads as part of the card art instead of a debug
-- label floating over it. The twin carries the PLAIN text: the colour on the timer is a rich-text
-- tag, and a coloured shadow is just a second word.
local function buildHeader(holder: Frame): HeaderRefs
	local shadow = makeLabel(holder, "HeaderShadow", 0.085, 0.13, Color3.fromRGB(6, 8, 14), Enum.Font.GothamBlack)
	local title = makeLabel(holder, "Header", 0.075, 0.13, Color3.fromRGB(255, 255, 255), Enum.Font.GothamBlack)
	title.RichText = true
	title.ZIndex = 2
	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(6, 8, 14)
	stroke.Thickness = 3
	stroke.Parent = title
	return { title = title, shadow = shadow }
end

local function setHeader(refs: HeaderRefs, plain: string, rich: string)
	refs.title.Text = rich
	refs.shadow.Text = plain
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

-- One profile cell — the shared authored card, placed by the grid in buildPanel. The card carries
-- its own UIAspectRatioConstraint, so a scale size gives it the cell to fit inside rather than a
-- shape to stretch to.
local function buildSlot(parent: Frame, pos: UDim2, size: UDim2): SlotRefs
	local template = PlayerCard.template()
	if template then
		local card = template:Clone()
		local ratio = card:FindFirstChildOfClass("UIAspectRatioConstraint")
		if ratio then
			-- The card was authored at a fixed pixel size on the training board. Here it is given a grid
			-- cell instead, and only FitWithinMaxSize reads that cell as a box to fit inside.
			ratio.AspectType = Enum.AspectType.FitWithinMaxSize
		end
		card.AnchorPoint = Vector2.new(0.5, 0.5)
		card.Position = pos
		card.Size = size
		card.Visible = true
		card.Parent = parent
		return { card = card }
	end
	return { refs = PlayerCard.build(parent, { position = pos, size = size, accent = ACCENT }) }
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

	local header = buildHeader(holder)

	local content = Instance.new("Frame")
	content.Name = "Content"
	content.Position = UDim2.fromScale(0.02, 0.17)
	content.Size = UDim2.fromScale(0.96, 0.81)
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
	local info = if userId and userId ~= 0 then ProfileInfo.forUserId(userId) else nil
	if slot.card then
		PlayerCard.fillAuthored(slot.card :: Frame, info)
	elseif slot.refs then
		PlayerCard.fill(slot.refs :: PlayerCard.Refs, info)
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
	local teleCount = 0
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
	-- Silent when it works; a station whose slots have no Teleporter child gets no pad VFX at all, and
	-- that used to look identical to a healthy build in the log.
	if teleCount == 0 then
		warn(string.format("[QueueDisplay] station %q has no Teleporter under any pad slot — no queue pad VFX", station.name))
	end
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
			if built < #station.pads then
				warn(string.format("[QueueDisplay] station %q: only %d of %d pad(s) have a panel — those pads show no queue screen",
					station.name, built, #station.pads))
			end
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
			-- `launching` outlives the countdown: the party is committed and off the pads the moment the
			-- match is handed over, and without it the panel snaps back to 0/N while they are still
			-- walking away, which reads as the match having evaporated.
			local starting = info.launching or (info.countdown and info.starting)
			for padIndex, refs in stationPanels do
				local members = pads[padIndex] or {}
				local count = `{#members}/{teamSize}`
				local plain, rich
				if starting then
					plain = "STARTING"
					rich = colored(plain, GO)
				elseif info.countdown then
					-- The wait timer keeps the count beside it: it's the seats still open that make the
					-- number mean anything ("2/3 · 31s" — fill it and you go sooner).
					plain = `{count}  {info.countdown}s`
					rich = `{count}  {colored(`{info.countdown}s`, WAITING)}`
				else
					plain, rich = count, count
				end
				setHeader(refs.header, plain, rich)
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
