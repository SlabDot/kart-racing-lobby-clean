--@title: QueueScreenController
--[[@description: Drives the queue station screens. Parses each station's pads + panels
	(shared QueueLayout), builds a SurfaceGui per panel (count on top, occupant avatar +
	name below), and updates them from the server QueueState snapshot. Per-pad capacity is
	1, so a panel reads "0/1" empty or "1/1" with the occupant — matching the screenshot. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local QueueLayout = require(Shared.QueueLayout)

local QueueScreenController = {}

type PanelRefs = { count: TextLabel, avatar: ImageLabel, name: TextLabel, holder: Frame }
-- stationName -> padIndex -> refs
local byStation: { [string]: { [number]: PanelRefs } } = {}
-- stationName -> padIndex -> the slot's teleporter Beams (lit while occupied)
local teleByStation: { [string]: { [number]: { Beam } } } = {}

local EMPTY_BG = Color3.fromRGB(18, 22, 34)
local ACCENT = Color3.fromRGB(120, 90, 255)

local function buildPanel(panelPart: BasePart, face: Enum.NormalId): PanelRefs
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

	local count = Instance.new("TextLabel")
	count.Name = "Count"
	count.AnchorPoint = Vector2.new(0.5, 0)
	count.Position = UDim2.fromScale(0.5, 0.04)
	count.Size = UDim2.fromScale(0.9, 0.26)
	count.BackgroundTransparency = 1
	count.Text = "0/1"
	count.TextColor3 = Color3.fromRGB(255, 255, 255)
	count.TextScaled = true
	count.Font = Enum.Font.GothamBold
	count.Parent = holder

	local avatar = Instance.new("ImageLabel")
	avatar.Name = "Avatar"
	avatar.AnchorPoint = Vector2.new(0.5, 0.5)
	avatar.Position = UDim2.fromScale(0.5, 0.52)
	avatar.Size = UDim2.fromScale(0.62, 0.5)
	avatar.BackgroundColor3 = Color3.fromRGB(10, 12, 20)
	avatar.BorderSizePixel = 0
	avatar.Image = ""
	avatar.Visible = false
	avatar.Parent = holder
	local ac = Instance.new("UICorner")
	ac.CornerRadius = UDim.new(0, 12)
	ac.Parent = avatar
	local stroke = Instance.new("UIStroke")
	stroke.Color = ACCENT
	stroke.Thickness = 3
	stroke.Parent = avatar

	local name = Instance.new("TextLabel")
	name.Name = "PlayerName"
	name.AnchorPoint = Vector2.new(0.5, 1)
	name.Position = UDim2.fromScale(0.5, 0.98)
	name.Size = UDim2.fromScale(0.95, 0.16)
	name.BackgroundTransparency = 1
	name.Text = ""
	name.TextColor3 = Color3.fromRGB(220, 220, 235)
	name.TextScaled = true
	name.Font = Enum.Font.GothamMedium
	name.Parent = holder

	return { count = count, avatar = avatar, name = name, holder = holder }
end

local function updatePad(refs: PanelRefs, userId: number)
	if userId and userId ~= 0 then
		refs.count.Text = "1/1"
		refs.holder.BackgroundColor3 = Color3.fromRGB(26, 32, 50)
		refs.avatar.Visible = true
		refs.avatar.Image = "rbxthumb://type=AvatarHeadShot&id=" .. userId .. "&w=150&h=150"
		local p = Players:GetPlayerByUserId(userId)
		refs.name.Text = if p then p.DisplayName else ("User " .. userId)
	else
		refs.count.Text = "0/1"
		refs.holder.BackgroundColor3 = EMPTY_BG
		refs.avatar.Visible = false
		refs.name.Text = ""
	end
end

local function setBeams(beams: { Beam }, lit: boolean)
	for _, beam in beams do
		beam.Enabled = lit
	end
end

-- Match each parsed pad to the Que slot whose teleporter sits closest to it (XZ), so the
-- beams light on the right slot regardless of "Que N" naming/order. Beams start hidden.
local function mapTeleporters(station)
	local queue = station.folder:FindFirstChild("Queque")
	if not queue then
		return
	end
	local slots: { { pos: Vector3, beams: { Beam } } } = {}
	for _, que in queue:GetChildren() do
		local tele = que:FindFirstChild("Teleporter")
		if not tele then
			continue
		end
		local beams: { Beam } = {}
		for _, d in tele:GetDescendants() do
			if d:IsA("Beam") then
				d.Enabled = false
				table.insert(beams, d)
			end
		end
		local zone = tele:FindFirstChild("ZoneVolume")
		local pos = if zone and zone:IsA("BasePart") then zone.Position else tele:GetPivot().Position
		table.insert(slots, { pos = pos, beams = beams })
	end

	local map: { [number]: { Beam } } = {}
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
			map[pad.index] = slots[bestIdx].beams
		end
	end
	teleByStation[station.name] = map
end

local function onState(payload: any)
	if type(payload) ~= "table" then
		return
	end
	for stationName, info in payload do
		local pads = info.pads or {}
		local stationPanels = byStation[stationName]
		if stationPanels then
			for padIndex, refs in stationPanels do
				updatePad(refs, pads[padIndex] or 0)
			end
		end
		local stationTele = teleByStation[stationName]
		if stationTele then
			for padIndex, beams in stationTele do
				local userId = pads[padIndex] or 0
				setBeams(beams, userId ~= 0)
			end
		end
	end
end

function QueueScreenController:Init()
	local queueRoot = workspace:WaitForChild("QUEUE 1", 30)
	local queuesFolder = queueRoot and queueRoot:WaitForChild("Queues", 10)
	local stations = QueueLayout.allStations(queuesFolder)
	for _, station in stations do
		byStation[station.name] = {}
		for _, pad in station.pads do
			if pad.panel then
				local face = QueueLayout.faceToward(pad.panel, pad.center)
				byStation[station.name][pad.index] = buildPanel(pad.panel, face)
			end
		end
		mapTeleporters(station)
	end
end

function QueueScreenController:Start()
	Network.OnClientEvent("QueueState"):Connect(onState)
end

return QueueScreenController
