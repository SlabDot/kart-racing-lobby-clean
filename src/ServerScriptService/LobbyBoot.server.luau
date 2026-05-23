--!nonstrict
-- LobbyBoot: starts PartyLobby and spawns a placeholder lobby plaza with three
-- join zones. Players spawn at the origin pad, walk to a zone, and step onto
-- the join pad — server places them on the zone's interior platform.

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace         = game:GetService("Workspace")

local Packages   = ReplicatedStorage:WaitForChild("Packages")
local Lobby      = require(Packages.Lobby)
local PartyLobby = Lobby.PartyLobby

Lobby.init({
	partyLobby = {
		onLaunch = function(members)
			local names = {}
			for _, p in ipairs(members) do table.insert(names, p.Name) end
			print(("[LobbyBoot] Launching match with %d players: %s"):format(#members, table.concat(names, ", ")))
		end,
	},
})

PartyLobby.Created:Connect(function(id, leader)
	print(("[LobbyBoot] Lobby %s created by %s"):format(id, leader.Name))
end)
PartyLobby.Launched:Connect(function(id, members)
	print(("[LobbyBoot] Lobby %s launched with %d members"):format(id, #members))
end)

-- ============================================================
-- World layout
--   Spawn area at the origin (-Z).
--   Lobby plaza ~120 studs away on +Z, with three zones side-by-side on X.
-- ============================================================

local PLAZA_Z          = 120
local ZONE_SIZE        = Vector3.new(28, 1, 28)
local ZONE_SPACING     = 36
local ZONE_WALL_HEIGHT = 10
local ZONE_COLORS = {
	Color3.fromRGB(110, 180, 110),
	Color3.fromRGB(110, 160, 220),
	Color3.fromRGB(220, 170, 110),
}
local ZONE_NAMES = { "GREEN", "BLUE", "ORANGE" }

local function makePart(parent, name, size, cf, color, material)
	local p = Instance.new("Part")
	p.Name, p.Size, p.CFrame = name, size, cf
	p.Anchored = true
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.TopSurface, p.BottomSurface = Enum.SurfaceType.Smooth, Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

local function makeSign(parent, text, offset, scale)
	local gui = Instance.new("BillboardGui")
	gui.Size = UDim2.fromScale(scale or 10, (scale or 10) * 0.25)
	gui.StudsOffset = offset or Vector3.new(0, 5, 0)
	gui.AlwaysOnTop = true
	gui.LightInfluence = 0
	gui.Parent = parent
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.TextColor3 = Color3.new(1, 1, 1)
	label.TextStrokeTransparency = 0.2
	label.Font = Enum.Font.GothamBold
	label.TextScaled = true
	label.Text = text
	label.Parent = gui
	return label
end

local world = Instance.new("Folder")
world.Name = "LobbyWorld"
world.Parent = Workspace

-- Spawn area
local spawnPlaza = makePart(world, "SpawnPlaza", Vector3.new(40, 1, 40), CFrame.new(0, 0, 0), Color3.fromRGB(50, 50, 60))
local spawnLoc = Instance.new("SpawnLocation")
spawnLoc.Name = "Spawn"
spawnLoc.Size = Vector3.new(8, 1, 8)
spawnLoc.CFrame = CFrame.new(0, 1, 0)
spawnLoc.Anchored = true
spawnLoc.Material = Enum.Material.Neon
spawnLoc.Color = Color3.fromRGB(240, 240, 200)
spawnLoc.Neutral = true
spawnLoc.Parent = world
makeSign(spawnLoc, "SPAWN", Vector3.new(0, 4, 0), 8)

-- Path connecting spawn to plaza
local pathLength = PLAZA_Z - 24
makePart(world, "Path", Vector3.new(12, 1, pathLength), CFrame.new(0, 0, pathLength / 2 + 20), Color3.fromRGB(80, 80, 90))

-- Plaza floor
local plaza = makePart(world, "LobbyPlaza", Vector3.new(140, 1, 60), CFrame.new(0, 0, PLAZA_Z), Color3.fromRGB(45, 45, 55))
makeSign(plaza, "LOBBY", Vector3.new(0, 14, -22), 16)

local zoneIds = {}        -- [zoneIndex] = current lobby id (or nil)
local zoneJoinPads = {}   -- [zoneIndex] = joinPad part
local zoneInteriors = {}  -- [zoneIndex] = interior platform part (anchor for teleport-in)
local zoneCenters = {}    -- [zoneIndex] = Vector3 center

local function buildZone(i)
	local centerX = (i - 2) * ZONE_SPACING
	local centerZ = PLAZA_Z
	local center  = Vector3.new(centerX, 0, centerZ)
	zoneCenters[i] = center
	local color = ZONE_COLORS[i]

	local zoneFolder = Instance.new("Folder")
	zoneFolder.Name = "Zone" .. i
	zoneFolder.Parent = world

	-- Interior floor (raised slightly so it reads as a separate platform)
	local floor = makePart(zoneFolder, "Floor", ZONE_SIZE, CFrame.new(center + Vector3.new(0, 0.5, 0)), color)
	floor.Transparency = 0.1
	zoneInteriors[i] = floor

	-- Low walls — visual boundary, players can step over because they're short
	local wallT = 1
	local halfX = ZONE_SIZE.X / 2
	local halfZ = ZONE_SIZE.Z / 2
	local wallY = center.Y + ZONE_WALL_HEIGHT / 2 + 1
	local wallColor = color:Lerp(Color3.new(0, 0, 0), 0.5)
	makePart(zoneFolder, "WallN", Vector3.new(ZONE_SIZE.X + wallT * 2, ZONE_WALL_HEIGHT, wallT),
		CFrame.new(center.X, wallY, center.Z - halfZ), wallColor)
	makePart(zoneFolder, "WallS", Vector3.new(ZONE_SIZE.X + wallT * 2, ZONE_WALL_HEIGHT, wallT),
		CFrame.new(center.X, wallY, center.Z + halfZ), wallColor)
	makePart(zoneFolder, "WallE", Vector3.new(wallT, ZONE_WALL_HEIGHT, ZONE_SIZE.Z),
		CFrame.new(center.X + halfX, wallY, center.Z), wallColor)
	makePart(zoneFolder, "WallW", Vector3.new(wallT, ZONE_WALL_HEIGHT, ZONE_SIZE.Z),
		CFrame.new(center.X - halfX, wallY, center.Z), wallColor)

	-- Join pad in front of the zone (between spawn and the interior)
	local padCenter = center + Vector3.new(0, 0.6, -halfZ - 6)
	local joinPad = makePart(zoneFolder, "JoinPad", Vector3.new(10, 0.2, 6),
		CFrame.new(padCenter), color)
	joinPad.Material = Enum.Material.Neon
	zoneJoinPads[i] = joinPad
	makeSign(joinPad, ZONE_NAMES[i] .. " ZONE\n[touch to join]", Vector3.new(0, 4, 0), 10)

	-- Status sign above the zone (live count/leader)
	local statusGui = Instance.new("BillboardGui")
	statusGui.Name = "Status"
	statusGui.Size = UDim2.fromScale(14, 4)
	statusGui.StudsOffset = Vector3.new(0, 12, 0)
	statusGui.AlwaysOnTop = true
	statusGui.LightInfluence = 0
	statusGui.Parent = floor
	local statusLabel = Instance.new("TextLabel")
	statusLabel.Size = UDim2.fromScale(1, 1)
	statusLabel.BackgroundTransparency = 1
	statusLabel.TextColor3 = Color3.new(1, 1, 1)
	statusLabel.TextStrokeTransparency = 0.2
	statusLabel.Font = Enum.Font.GothamBold
	statusLabel.TextScaled = true
	statusLabel.Text = "OPEN"
	statusLabel.Parent = statusGui
	zoneFolder:SetAttribute("StatusLabelPath", statusLabel:GetFullName())
	zoneFolder.StatusLabel = nil
	statusLabel.Name = "StatusText"
end

for i = 1, 3 do buildZone(i) end

-- Pull players onto the interior platform when they join a zone's lobby.
local function teleportInto(player, zoneIndex)
	local char = player.Character
	if not char then return end
	local hrp = char:FindFirstChild("HumanoidRootPart")
	if not hrp then return end
	local interior = zoneInteriors[zoneIndex]
	if not interior then return end
	-- Spread out members on the platform with a small ring offset based on rank.
	local snap = PartyLobby.get(player)
	local rank = 0
	if snap then
		for i, m in ipairs(snap.members) do if m == player then rank = i; break end end
	end
	local angle = (rank - 1) * (math.pi * 2 / 4)
	local radius = (rank == 1) and 0 or 6
	local offset = Vector3.new(math.cos(angle) * radius, 4, math.sin(angle) * radius)
	hrp.CFrame = CFrame.new(interior.Position + offset)
end

local function findZoneOfPlayer(player): number?
	local snap = PartyLobby.get(player)
	if not snap then return nil end
	for i, id in ipairs(zoneIds) do if id == snap.id then return i end end
	return nil
end

local touchCooldown = {}  -- [player] = clock
local function tryJoinZone(player, zoneIndex)
	local now = os.clock()
	if (touchCooldown[player] or 0) > now then return end
	touchCooldown[player] = now + 0.5

	if PartyLobby.get(player) then return end

	local existing = zoneIds[zoneIndex]
	if existing then
		local ok = PartyLobby.join(player, existing)
		if ok then teleportInto(player, zoneIndex) end
		return
	end

	local id = PartyLobby.host(player)
	if id then
		zoneIds[zoneIndex] = id
		teleportInto(player, zoneIndex)
	end
end

for i, pad in ipairs(zoneJoinPads) do
	pad.Touched:Connect(function(hit)
		local p = Players:GetPlayerFromCharacter(hit and hit.Parent)
		if p then tryJoinZone(p, i) end
	end)
end

-- Update overhead status signs + clean zone slot on destroy.
local function statusText(snap)
	if not snap then return "OPEN" end
	if snap.phase == "counting" and snap.secsLeft then
		return ("%d/%d  •  %ds"):format(#snap.members, snap.size, snap.secsLeft)
	elseif snap.phase == "launching" then
		return "LAUNCHING"
	else
		return ("%d/%d"):format(#snap.members, snap.size)
	end
end

local function refreshZoneSign(zoneIndex)
	local floor = zoneInteriors[zoneIndex]
	if not floor then return end
	local label = floor:FindFirstChild("Status") and floor.Status:FindFirstChild("StatusText")
	if not label then return end
	local id = zoneIds[zoneIndex]
	if not id then label.Text = "OPEN"; return end
	-- Build a minimal snapshot view by inspecting any member.
	local sample
	for _, p in ipairs(Players:GetPlayers()) do
		local s = PartyLobby.get(p)
		if s and s.id == id then sample = s; break end
	end
	label.Text = statusText(sample)
end

PartyLobby.CountdownTick:Connect(function(id)
	for i, zid in pairs(zoneIds) do if zid == id then refreshZoneSign(i) end end
end)
PartyLobby.MemberJoined:Connect(function(id)
	for i, zid in pairs(zoneIds) do if zid == id then refreshZoneSign(i) end end
end)
PartyLobby.MemberLeft:Connect(function(id)
	for i, zid in pairs(zoneIds) do if zid == id then refreshZoneSign(i) end end
end)
PartyLobby.Destroyed:Connect(function(id)
	for i, zid in pairs(zoneIds) do
		if zid == id then zoneIds[i] = nil; refreshZoneSign(i) end
	end
end)
