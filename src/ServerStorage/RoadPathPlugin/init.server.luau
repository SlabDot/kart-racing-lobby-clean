--!nonstrict
-- nonstrict: Studio plugin; the `plugin` global + plugin APIs aren't in Luau's strict defs.
--@title: RoadPath.plugin
--[[@description:
	Author a dense chain of linked "road nodes" (mini-checkpoints) down a track's centre. Click along
	the road; Generate resamples the clicked polyline at a fixed spacing, raycasts every node down onto
	the road surface, and drops Node1..NodeN into the selected map's GameLogic.RoadNodes — each
	oriented down-track (front/LookVector = travel dir), carrying an Index attribute (1..N). The folder
	gets a Loop attribute so the chain can close into a lap.

	The ordered, linked chain drives THREE runtime systems:
	  * respawn  -> a drowned / fallen kart reappears at the nearest node (road centre, facing fwd)
	  * progress -> node Index = how far along the lap a racer is (denser than sparse checkpoints)
	  * bots     -> the racing line the AI follows (walk Index 1..N, loop back to 1 if folder.Loop)

	Nodes live under GameLogic so they clone with the map (like Checkpoints / SpawnLocations). At
	runtime KartCollisionGroups.classifyTrackPart scrubs the RoadNode tag invisible + non-solid.
	Studio-only. Install like MapValidatorPlugin: save this folder as a local plugin, then it appears
	under a "Road Path" toolbar.
]]

local Selection = game:GetService("Selection")
local CollectionService = game:GetService("CollectionService")
local ChangeHistoryService = game:GetService("ChangeHistoryService")

local NODE_TAG = "RoadNode"
local NODES_FOLDER = "RoadNodes"
local GAME_LOGIC = "GameLogic"
local TEMP_FOLDER = "_RoadPathControls" -- transient click markers; never part of a saved map
local DEFAULT_SPACING = 4
local MIN_SPACING = 1
local LOG = "[RoadPath]"

local drawing = false
local looping = true -- race tracks are laps by default; toggle off for a point-to-point path
local controlPoints: { Vector3 } = {}
local spacing = DEFAULT_SPACING

local mouse = plugin:GetMouse()

local function log(msg: string)
	print(string.format("%s %s", LOG, msg))
end

-- Transient folder holding the bright click markers (Archivable=false so it can't be saved into a
-- map). Created on demand; `create=false` just fetches it.
local function tempFolder(create: boolean): Folder?
	local f = workspace:FindFirstChild(TEMP_FOLDER)
	if f then return f :: Folder end
	if not create then return nil end
	f = Instance.new("Folder")
	f.Name = TEMP_FOLDER
	f.Archivable = false
	f.Parent = workspace
	return f
end

local function clearControls()
	controlPoints = {}
	local f = tempFolder(false)
	if f then f:Destroy() end
end

-- The GameLogic folder nodes should live under: the selected map's (or a selected descendant's).
-- nil when nothing map-shaped is selected.
local function resolveGameLogic(): Instance?
	for _, inst in Selection:Get() do
		local node: Instance? = inst
		while node and node ~= game do
			local gl = node:FindFirstChild(GAME_LOGIC)
			if gl and gl:IsA("Folder") then return gl end
			if node.Name == GAME_LOGIC and node:IsA("Folder") then return node end
			node = node.Parent
		end
	end
	return nil
end

-- Skip our own click markers + already-built nodes so raycasts land on real road geometry.
local function roadParams(): RaycastParams
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.IgnoreWater = true
	local excludes: { Instance } = {}
	local f = tempFolder(false)
	if f then table.insert(excludes, f) end
	for _, n in CollectionService:GetTagged(NODE_TAG) do
		table.insert(excludes, n)
	end
	params.FilterDescendantsInstances = excludes
	return params
end

-- Raycast the mouse ray onto the road.
local function raycastRoad(): Vector3?
	local ray = mouse.UnitRay
	local hit = workspace:Raycast(ray.Origin, ray.Direction * 5000, roadParams())
	return hit and hit.Position or nil
end

-- Drop `pos` straight down onto the road surface so a node sits exactly on the road even between
-- clicks — straight-line interpolation otherwise floats over dips and clips rises. nil if nothing
-- solid is under it (a gap), and the caller keeps the interpolated point.
local function snapToRoad(pos: Vector3): Vector3?
	local hit = workspace:Raycast(pos + Vector3.new(0, 20, 0), Vector3.new(0, -1000, 0), roadParams())
	return hit and hit.Position or nil
end

local function addControlMarker(pos: Vector3)
	local f = tempFolder(true) :: Folder
	local m = Instance.new("Part")
	m.Name = "Ctrl" .. tostring(#controlPoints)
	m.Shape = Enum.PartType.Ball
	m.Size = Vector3.new(1.5, 1.5, 1.5)
	m.Anchored = true
	m.CanCollide = false
	m.CanQuery = false
	m.CanTouch = false
	m.Material = Enum.Material.Neon
	m.Color = Color3.fromRGB(255, 190, 40)
	m.Position = pos + Vector3.new(0, 0.75, 0)
	m.Archivable = false
	m.Parent = f
end

-- Evenly spaced points along the clicked polyline, endpoints included. Straight-line interpolation
-- between control points — click more often on tight curves (each node is snapped to the road after).
local function resample(pts: { Vector3 }, step: number): { Vector3 }
	local out: { Vector3 } = {}
	if #pts == 0 then return out end
	table.insert(out, pts[1])
	if #pts == 1 then return out end

	local seg = 1
	local cursor = pts[1]
	local remaining = step
	while seg < #pts do
		local a = cursor
		local b = pts[seg + 1]
		local delta = b - a
		local len = delta.Magnitude
		if len < 1e-4 then
			seg += 1
			cursor = pts[seg]
		elseif len >= remaining then
			local nextPos = a + (delta / len) * remaining
			table.insert(out, nextPos)
			cursor = nextPos
			remaining = step
		else
			remaining -= len
			seg += 1
			cursor = pts[seg]
		end
	end
	return out
end

-- forward declared so button handlers can reference it before its definition below
local statusLabel: TextLabel

local function buildNodes()
	if #controlPoints < 2 then
		log("need at least 2 clicked points to generate — Draw a path first.")
		return
	end
	local gameLogic = resolveGameLogic()
	if not gameLogic then
		log("select your map (its Folder/Model or GameLogic) in the Explorer first, so nodes land under GameLogic.RoadNodes.")
		return
	end

	-- Read spacing live from the box (not just on FocusLost) so the current value always applies.
	local step = math.max(MIN_SPACING, tonumber(spacing) or DEFAULT_SPACING)

	-- Close the loop for a lap track: append the first click so the chain wraps back to the start.
	local pts = table.clone(controlPoints)
	if looping then
		table.insert(pts, pts[1])
	end

	local samples = resample(pts, step)
	-- resample re-emits the start as the final sample when closed; drop that duplicate so Node1 and
	-- the last node aren't stacked on top of each other.
	if looping and #samples > 1 then
		table.remove(samples)
	end
	if #samples < 2 then
		log("path too short for the current spacing.")
		return
	end

	-- Drop every node onto the actual road surface so the chain hugs the road between clicks.
	local snapped: { Vector3 } = {}
	for _, s in samples do
		snapped[#snapped + 1] = snapToRoad(s) or s
	end
	local count = #snapped

	local recording = ChangeHistoryService:TryBeginRecording("RoadPath: Generate Nodes")

	local existing = gameLogic:FindFirstChild(NODES_FOLDER)
	if existing then existing:Destroy() end
	local folder = Instance.new("Folder")
	folder.Name = NODES_FOLDER
	folder:SetAttribute("Loop", looping)
	folder.Parent = gameLogic

	for i, pos in snapped do
		-- Down-track tangent from the snapped positions. A loop wraps to Node1; an open path's last
		-- node reuses the previous heading.
		local aheadIdx = i + 1
		if aheadIdx > count then
			aheadIdx = if looping then 1 else i
		end
		local tangent = if aheadIdx == i then (pos - snapped[i - 1]) else (snapped[aheadIdx] - pos)
		tangent = if tangent.Magnitude > 1e-4 then tangent.Unit else Vector3.new(0, 0, -1)

		local top = pos + Vector3.new(0, 0.3, 0)
		local node = Instance.new("Part")
		node.Name = "Node" .. tostring(i)
		node.Size = Vector3.new(0.6, 0.3, 1.8) -- long axis = travel dir, so heading reads at a glance
		node.Anchored = true
		node.CanCollide = false
		node.CanTouch = false
		node.CanQuery = false
		node.Material = Enum.Material.Neon
		node.Color = if i == 1 then Color3.fromRGB(80, 255, 120) else Color3.fromRGB(70, 170, 255)
		node.Transparency = 0.35
		node.CFrame = CFrame.lookAt(top, top + tangent)
		node:SetAttribute("Index", i) -- ordered linked route: follow 1..N, loop to 1 if folder.Loop
		CollectionService:AddTag(node, NODE_TAG)
		node.Parent = folder
	end

	if recording then
		ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
	end

	clearControls()
	Selection:Set({ folder })
	log(string.format("built %d nodes (spacing %g, loop %s) under %s.%s — first node is green.",
		count, step, tostring(looping), gameLogic:GetFullName(), NODES_FOLDER))
end

local function deletePath()
	local gameLogic = resolveGameLogic()
	local folder = gameLogic and gameLogic:FindFirstChild(NODES_FOLDER)
	if not folder then
		log("no RoadNodes under the selected map's GameLogic.")
		return
	end
	local recording = ChangeHistoryService:TryBeginRecording("RoadPath: Delete Nodes")
	folder:Destroy()
	if recording then
		ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
	end
	log("deleted RoadNodes.")
end

-- ===== UI =====

local widget = plugin:CreateDockWidgetPluginGui(
	"RoadPathPanel",
	DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Float, false, false, 250, 290, 220, 260)
)
widget.Title = "Road Path"

local root = Instance.new("Frame")
root.Size = UDim2.fromScale(1, 1)
root.BackgroundColor3 = Color3.fromRGB(37, 37, 37)
root.BorderSizePixel = 0
root.Parent = widget

local pad = Instance.new("UIPadding")
pad.PaddingTop = UDim.new(0, 8)
pad.PaddingLeft = UDim.new(0, 8)
pad.PaddingRight = UDim.new(0, 8)
pad.Parent = root

local list = Instance.new("UIListLayout")
list.Padding = UDim.new(0, 6)
list.SortOrder = Enum.SortOrder.LayoutOrder
list.Parent = root

local function label(text: string, order: number): TextLabel
	local l = Instance.new("TextLabel")
	l.Size = UDim2.new(1, 0, 0, 18)
	l.BackgroundTransparency = 1
	l.TextColor3 = Color3.fromRGB(220, 220, 220)
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.Font = Enum.Font.Gotham
	l.TextSize = 13
	l.Text = text
	l.LayoutOrder = order
	l.Parent = root
	return l
end

local function button(text: string, order: number): TextButton
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(1, 0, 0, 30)
	b.BackgroundColor3 = Color3.fromRGB(56, 56, 56)
	b.BorderSizePixel = 0
	b.TextColor3 = Color3.fromRGB(240, 240, 240)
	b.Font = Enum.Font.GothamMedium
	b.TextSize = 14
	b.AutoButtonColor = true
	b.Text = text
	b.LayoutOrder = order
	b.Parent = root
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 4)
	corner.Parent = b
	return b
end

label("Spacing (studs)", 1)
local spacingBox = Instance.new("TextBox")
spacingBox.Size = UDim2.new(1, 0, 0, 26)
spacingBox.BackgroundColor3 = Color3.fromRGB(25, 25, 25)
spacingBox.BorderSizePixel = 0
spacingBox.TextColor3 = Color3.fromRGB(240, 240, 240)
spacingBox.Font = Enum.Font.Code
spacingBox.TextSize = 14
spacingBox.Text = tostring(DEFAULT_SPACING)
spacingBox.ClearTextOnFocus = false
spacingBox.LayoutOrder = 2
spacingBox.Parent = root
local spacingCorner = Instance.new("UICorner")
spacingCorner.CornerRadius = UDim.new(0, 4)
spacingCorner.Parent = spacingBox
local function readSpacing()
	local n = tonumber(spacingBox.Text)
	if n and n >= MIN_SPACING then
		spacing = n
	end
	spacingBox.Text = tostring(spacing)
end
spacingBox:GetPropertyChangedSignal("Text"):Connect(function()
	local n = tonumber(spacingBox.Text)
	if n and n >= MIN_SPACING then
		spacing = n
	end
end)
spacingBox.FocusLost:Connect(readSpacing)

local drawButton = button("Draw Path", 3)
local loopButton = button("Loop: ON", 4)
local generateButton = button("Generate Nodes", 5)
local clearButton = button("Clear Points", 6)
local deleteButton = button("Delete Path", 7)
statusLabel = label("Ready.", 8)
statusLabel.TextColor3 = Color3.fromRGB(150, 200, 150)
statusLabel.Size = UDim2.new(1, 0, 0, 40)
statusLabel.TextWrapped = true

local function setDrawing(on: boolean)
	drawing = on
	if on then
		plugin:Activate(true)
		drawButton.Text = "Drawing… (click road; Stop when done)"
		drawButton.BackgroundColor3 = Color3.fromRGB(70, 120, 70)
		statusLabel.Text = "Click along the road centre. Add more points on curves."
	else
		drawButton.Text = "Draw Path"
		drawButton.BackgroundColor3 = Color3.fromRGB(56, 56, 56)
		statusLabel.Text = string.format("%d point(s) captured.", #controlPoints)
	end
end

drawButton.Activated:Connect(function()
	setDrawing(not drawing)
end)
loopButton.Activated:Connect(function()
	looping = not looping
	loopButton.Text = if looping then "Loop: ON" else "Loop: OFF"
end)
generateButton.Activated:Connect(function()
	setDrawing(false)
	buildNodes()
end)
clearButton.Activated:Connect(function()
	clearControls()
	statusLabel.Text = "Cleared."
end)
deleteButton.Activated:Connect(function()
	deletePath()
end)

mouse.Button1Down:Connect(function()
	if not drawing then return end
	local pos = raycastRoad()
	if not pos then return end
	table.insert(controlPoints, pos)
	addControlMarker(pos)
	statusLabel.Text = string.format("%d point(s). Keep clicking; Generate when done.", #controlPoints)
end)

-- Another tool grabbed the mouse (user clicked the Select tool, etc.) — leave draw mode.
plugin.Deactivation:Connect(function()
	if drawing then setDrawing(false) end
end)

-- ===== Toolbar =====

local toolbar = plugin:CreateToolbar("Road Path")
local panelButton = toolbar:CreateButton("Road Path", "Place linked road nodes (mini-checkpoints) for respawn / progress / bots", "")
panelButton.ClickableWhenViewportHidden = true
panelButton.Click:Connect(function()
	widget.Enabled = not widget.Enabled
	panelButton:SetActive(widget.Enabled)
end)
panelButton:SetActive(widget.Enabled)

log("loaded. Open the Road Path panel: set spacing, Draw along the road, Generate.")
