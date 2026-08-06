--@title: QueueDisplay
--[[@description: Server-side renderer for the queue station screens + teleporters. Every panel is a
	clone of the AUTHORED screen (ReplicatedStorage.Assets.Templates.QueueScreen — background, title
	and one player card), with that card cloned once per team slot and painted by PlayerCard. Nothing
	here draws its own UI: without the template a station shows no screen rather than a code-built
	stand-in. Also holds a pad's beams/emitters dark until the pad is occupied.
	Server-authoritative: built once and replicated, so every client sees the same thing. Driven by
	LobbyQueueService's occupancy snapshot (QueueDisplay.apply). ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local PlayerCard = require(ReplicatedStorage.Scripts.PlayerCard)
local Import = require(script:FindFirstAncestor("Services").Import)
local ProfileInfo = Import("ProfileInfo")

local QueueDisplay = {}

type PanelRefs = { title: TextLabel, slots: { Frame } }
local byStation: { [string]: { [number]: PanelRefs } } = {}
local teleByStation: { [string]: { [number]: { Instance } } } = {}

local TEMPLATE_NAME = "QueueScreen"
local EMPTY_TITLE = "Empty"
local GRID_GAP = 0.06 -- only between cards; a one-seat pad keeps the authored rect exactly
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

local function screenTemplate(): SurfaceGui?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	local found = templates and templates:FindFirstChild(TEMPLATE_NAME)
	return if found and found:IsA("SurfaceGui") then found else nil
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

-- The authored screen ships ONE card; a 3v3 pad needs three. The card's own rect becomes the content
-- box and the clones grid inside it, so the art keeps its authored placement at every team size.
local function buildPanel(template: SurfaceGui, panelPart: BasePart, face: Enum.NormalId, teamSize: number): PanelRefs?
	local sg = template:Clone()
	local title = sg:FindFirstChild("Title")
	local card = sg:FindFirstChild("CardTemplate")
	if not (title and title:IsA("TextLabel") and card and card:IsA("Frame")) then
		sg:Destroy()
		return nil
	end

	for _, existing in panelPart:GetChildren() do
		if existing:IsA("SurfaceGui") then
			existing:Destroy()
		end
	end
	sg.Name = "QueueDisplay"
	sg.Face = face
	sg.Parent = panelPart

	local content = Instance.new("Frame")
	content.Name = "Content"
	content.AnchorPoint = (card :: Frame).AnchorPoint
	content.Position = (card :: Frame).Position
	content.Size = (card :: Frame).Size
	content.ZIndex = (card :: Frame).ZIndex
	content.BackgroundTransparency = 1
	content.Parent = sg
	card.Parent = nil

	local n = math.max(1, teamSize)
	local cols = math.ceil(math.sqrt(n))
	local rows = math.ceil(n / cols)
	local cw, ch = 1 / cols, 1 / rows
	local gap = if n > 1 then GRID_GAP else 0
	local slots: { Frame } = {}
	for i = 0, n - 1 do
		local col, row = i % cols, math.floor(i / cols)
		-- A short last row is centred: 3 seats in a 2x2 grid left a hole in the corner, which reads as a
		-- player who dropped out rather than a team of three.
		local inRow = math.min(cols, n - row * cols)
		local slot = (card :: Frame):Clone()
		slot.AnchorPoint = Vector2.new(0.5, 0.5)
		slot.Position = UDim2.fromScale(0.5 + (col + 0.5 - inRow / 2) * cw, (row + 0.5) * ch)
		slot.Size = UDim2.fromScale(cw - gap, ch - gap)
		slot.Visible = true
		slot.Parent = content
		slots[i + 1] = slot
	end
	card:Destroy()

	return { title = title :: TextLabel, slots = slots }
end

local function updatePad(refs: PanelRefs, members: { number })
	for i, slot in refs.slots do
		local userId = members[i]
		PlayerCard.fillAuthored(slot, if userId and userId ~= 0 then ProfileInfo.forUserId(userId) else nil)
	end
end

local function setEffects(effects: { Instance }, on: boolean)
	for _, fx in effects do
		if fx:IsA("Beam") or fx:IsA("ParticleEmitter") or fx:IsA("Trail") or fx:IsA("Light") or fx:IsA("Highlight") then
			(fx :: any).Enabled = on
		end
	end
end

-- Match each parsed pad to the slot whose VFX sits closest to it (XZ), so effects light on the right
-- slot regardless of naming/order. Effects start off — an unlit pad is an empty pad.
local function mapTeleporters(station)
	local pads = station.folder:FindFirstChild("Pads") or station.folder:FindFirstChild("Queque")
	if not pads then
		return
	end
	local slots: { { pos: Vector3, effects: { Instance } } } = {}
	local teleCount = 0
	for _, slotModel in pads:GetChildren() do
		-- Effects are found by CLASS anywhere in the slot, not under one blessed child name. They used to
		-- have to live under "Teleporter"; the rebuilt pads keep them in a "Neon" folder instead, and a
		-- Teleporter that is only a marker volume (no children — which is what the lobby's are) would
		-- otherwise make its whole pad look effect-less and get skipped.
		local effects: { Instance } = {}
		for _, d in slotModel:GetDescendants() do
			if isEffect(d) then
				(d :: any).Enabled = false
				table.insert(effects, d)
			end
		end
		if #effects == 0 then
			continue
		end
		teleCount += 1
		-- Tint by the slot's "Pad N" name so the runtime matches the colours authored in Workspace.
		-- ONLY that naming: the lobby's pads are named for the colour they already ARE ("GreenPad",
		-- "OrangePad", "PinkPad2"…), so tinting them would fight the art. A bare trailing digit would
		-- also read the second same-colour pad in a station as pad 2 and repaint it.
		local padNum = tonumber(slotModel.Name:match("^Pad%s*(%d+)%s*$"))
		local color = padNum and PAD_COLORS[padNum]
		if color then
			colorizeEffects(effects, color)
		end

		-- Where the pad IS, for the nearest-slot match below. The Teleporter volume is the authored
		-- answer (it is centred on the stand area); the model pivot is the fallback.
		local anchor = slotModel:FindFirstChild("Teleporter") or slotModel
		local zone = anchor:FindFirstChild("ZoneVolume")
		local pos: Vector3
		if zone and zone:IsA("BasePart") then
			pos = zone.Position
		elseif anchor:IsA("PVInstance") then
			pos = anchor:GetPivot().Position
		else
			pos = Vector3.zero
		end
		table.insert(slots, { pos = pos, effects = effects })
	end
	-- Silent when it works; a station whose slots hold no effect instance at all gets no pad VFX, and
	-- that used to look identical to a healthy build in the log.
	if teleCount == 0 then
		warn(string.format("[QueueDisplay] station %q has no beams/emitters under any pad slot — no queue pad VFX", station.name))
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
	local template = screenTemplate()
	if not template then
		warn(string.format("[QueueDisplay] ReplicatedStorage.Assets.Templates.%s missing — queue pad screens disabled", TEMPLATE_NAME))
		return
	end
	for _, station in stations do
		local ok, err = pcall(function()
			byStation[station.name] = {}
			local built = 0
			for _, pad in station.pads do
				local panel = pad.panel and buildPanel(template, pad.panel, screenFace(pad.panel, pad.center), station.teamSize)
				if panel then
					byStation[station.name][pad.index] = panel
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
				local occupied = #members > 0
				local count = `{#members}/{teamSize}`
				if starting then
					refs.title.Text = colored("STARTING", GO)
				elseif info.countdown then
					-- The wait timer keeps the count beside it: it's the seats still open that make the
					-- number mean anything ("2/3 · 31s" — fill it and you go sooner).
					refs.title.Text = `{count}  {colored(`{info.countdown}s`, WAITING)}`
				else
					refs.title.Text = if occupied then count else EMPTY_TITLE
				end
				PlayerCard.setTwoState(refs.title, occupied)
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
