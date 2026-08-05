--!strict
--@title: VoltDropService
--[[@description:
	Volts lying on the track. Scatters pickup models along a map's racing line (RoadPath nodes, so
	they land ON the road instead of in the scenery) and pays the first driver to sweep one up.

	Two doors in: /voltdrop scatters on demand, and VoltDropConfig.rushActive() — the "volt day"
	switch, live attribute or calendar — scatters every race as it starts (onRaceStart).

	Server-authoritative, like every other volt source: pickups are anchored, non-query decor, and a
	claim is a proximity test against the kart position KartRegistry already tracks. The pop / spin /
	collect animation belongs to the client (VoltPickupController) and can't move what's paid.

	A map drop is parented under the map instance, so a match teardown sweeps it. A lobby drop goes
	in Workspace.<LooseFolder> and is collected on foot as well as on a kart.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")
local Debris = game:GetService("Debris")

local Config = require(ReplicatedStorage.Config.VoltDropConfig)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local RoadPath = require(ServerScriptService.Services.Round.Race.RoadPath)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
local Import = require(script:FindFirstAncestor("Services").Import)

local VoltDropService = {}

local CHECK_INTERVAL = 0.1
local RAY_UP = 25 -- start the ground ray this far above the node, so an uphill node still finds floor
local RAY_DOWN = 400
-- Arena slots sit tens of thousands of studs apart, so "which map is this kart in" is decided by
-- distance to the nearest road node and nothing finer.
local ARENA_RADIUS = 2000

type Pickup = {
	model: Model,
	position: Vector3,
	amount: number,
	layer: string,
	armAt: number, -- claimable from here on; a drop taken mid-pop never gets to play its animation
}

local pickups: { Pickup } = {}
-- Where each claimer was on the previous tick, so collection is a SWEPT test: at race speed a kart
-- covers more than a pickup's radius between ticks and a point test would drive straight through.
local lastSeen: { [string]: Vector3 } = {}
local looseFolder: Folder? = nil

local function template(): Model?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	local model = templates and templates:FindFirstChild(Config.Template)
	if model and model:IsA("Model") then
		return model
	end
	warn(`[VoltDropService] no Assets.Templates.{Config.Template} — nothing to drop`)
	return nil
end

local function holder(): Folder
	if looseFolder and looseFolder.Parent then
		return looseFolder
	end
	local existing = workspace:FindFirstChild(Config.LooseFolder)
	if existing and existing:IsA("Folder") then
		looseFolder = existing
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = Config.LooseFolder
	folder.Parent = workspace
	looseFolder = folder
	return folder
end

-- Every live map root: one per running match (Workspace.Arenas), plus the legacy single map.
local function liveMaps(): { Instance }
	local out: { Instance } = {}
	for _, name in { "Arenas", "CurrentMap" } do
		local parent = workspace:FindFirstChild(name)
		if parent then
			for _, child in parent:GetChildren() do
				if child:FindFirstChild("GameLogic") then
					table.insert(out, child)
				end
			end
		end
	end
	return out
end

-- The match whose karts are racing on `path`. "" means "anyone may collect", which is what a lobby
-- drop wants and what an arena nobody is in yet degrades to.
local function layerOf(path: RoadPath.Path): string
	for _, kart in MatchScene.eachKart() do
		local id = kart:GetAttribute("MatchId")
		local userId = kart:GetAttribute("OwnerUserId")
		if type(id) == "string" and id ~= "" and type(userId) == "number" then
			local pos = KartRegistry.positionByUserId(userId)
			if pos and (path.positions[RoadPath.nearestIndex(path, pos)] - pos).Magnitude < ARENA_RADIUS then
				return id
			end
		end
	end
	return ""
end

-- Karts and other pickups are excluded so a drop lands on the ROAD rather than on whatever happened
-- to be parked under it.
local function groundAt(position: Vector3): Vector3
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local skip: { Instance } = {}
	for _, name in { MatchScene.MATCHES_ROOT, Config.LooseFolder } do
		local folder = workspace:FindFirstChild(name)
		if folder then
			table.insert(skip, folder)
		end
	end
	params.FilterDescendantsInstances = skip
	local hit = workspace:Raycast(position + Vector3.new(0, RAY_UP, 0), Vector3.new(0, -RAY_DOWN, 0), params)
	return if hit then hit.Position else position
end

local function spawnOne(position: Vector3, amount: number, parent: Instance, layer: string, source: Model)
	local model = source:Clone()
	model:ScaleTo(Config.Scale)
	local half = if model.PrimaryPart then model.PrimaryPart.Size.Y * 0.5 else 0
	local at = position + Vector3.new(0, Config.Hover + half, 0)
	model:PivotTo(CFrame.new(at))
	model:SetAttribute(Config.ValueAttr, amount)
	model:SetAttribute(Config.LayerAttr, layer)
	CollectionService:AddTag(model, Config.Tag)
	model.Parent = parent
	table.insert(pickups, {
		model = model,
		position = at,
		amount = amount,
		layer = layer,
		armAt = os.clock() + Config.ArmTime,
	})
end

local function rollAmount(min: number, max: number): number
	return math.random(math.floor(min), math.floor(max))
end

-- Scatter along a map's racing line: nodes evenly spaced round the lap, each pickup pushed a random
-- distance off the line so a lap doesn't read as a single file of bolts down the centre.
local function scatterOnMap(root: Instance, count: number, min: number, max: number, source: Model): number
	local path = RoadPath.read(root:FindFirstChild("GameLogic"))
	if not path then
		return 0
	end
	local layer = layerOf(path)
	local nodes = #path.positions
	for i = 1, count do
		local idx = math.clamp(math.floor((i - 1) / count * nodes) + 1, 1, nodes)
		local node = path.positions[idx]
		local heading = RoadPath.headingAt(path, node) or Vector3.new(0, 0, 1)
		local side = Vector3.new(-heading.Z, 0, heading.X)
		local offset = side * (math.random() * 2 - 1) * Config.Spread
		spawnOne(groundAt(node + offset), rollAmount(min, max), root, layer, source)
	end
	return count
end

-- Scatter in a ring around a point — the lobby / training drop, and the fallback when an admin runs
-- the command with no race in progress.
local function scatterAround(center: Vector3, count: number, min: number, max: number, source: Model): number
	local parent = holder()
	for _ = 1, count do
		local angle = math.random() * math.pi * 2
		local radius = 12 + math.random() * (12 + count * 1.5)
		local at = center + Vector3.new(math.cos(angle) * radius, 0, math.sin(angle) * radius)
		spawnOne(groundAt(at), rollAmount(min, max), parent, "", source)
	end
	return count
end

-- Where the caller is looking from: their kart if they're driving (forward is -RightVector on these
-- models, not LookVector), else their character. nil when they're neither.
local function facing(player: Player): CFrame?
	local kart = MatchScene.findByOwner(player.UserId)
	local body = kart and MatchScene.bodyOf(kart)
	if body then
		local live = KartRegistry.positionByUserId(player.UserId) or body.Position
		return CFrame.lookAt(live, live - body.CFrame.RightVector)
	end
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		return root.CFrame
	end
	return nil
end

-- Distance from `point` to the segment a claimer swept this tick.
local function distanceToSweep(point: Vector3, from: Vector3, to: Vector3): number
	local seg = to - from
	local lenSq = seg:Dot(seg)
	if lenSq < 1e-6 then
		return (point - from).Magnitude
	end
	local t = math.clamp((point - from):Dot(seg) / lenSq, 0, 1)
	return (point - (from + seg * t)).Magnitude
end

local function pay(player: Player, pickup: Pickup)
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return
	end
	DataService:Increment(player, "Coins", pickup.amount)
	Import("Analytics").earnedVolts(player, pickup.amount, AnalyticsConfig.Transaction.VoltPickup)
	-- Claimed, not destroyed: the client needs the beat to play the collect animation, and the
	-- attribute is what tells it who took it. Untagged so nothing re-animates it as a fresh drop.
	pickup.model:SetAttribute(Config.ClaimedAttr, player.UserId)
	CollectionService:RemoveTag(pickup.model, Config.Tag)
	Debris:AddItem(pickup.model, Config.CollectTime + 0.2)
end

type Claimer = { player: Player, position: Vector3, layer: string, key: string }

local function claimers(): { Claimer }
	local out: { Claimer } = {}
	local seen: { [Player]: boolean } = {}
	for _, kart in MatchScene.eachKart() do
		local userId = kart:GetAttribute("OwnerUserId")
		local player = if type(userId) == "number" then Players:GetPlayerByUserId(userId) else nil
		local position = if player then KartRegistry.positionByUserId(userId :: number) else nil
		if player and position then
			seen[player] = true
			local layer = kart:GetAttribute(Config.LayerAttr)
			table.insert(out, {
				player = player,
				position = position,
				layer = if type(layer) == "string" then layer else "",
				key = `kart:{userId}`,
			})
		end
	end
	-- On foot as well, so a lobby drop can be walked into. Anyone driving is already listed above.
	for _, player in Players:GetPlayers() do
		if seen[player] then
			continue
		end
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") then
			table.insert(out, { player = player, position = root.Position, layer = "", key = `foot:{player.UserId}` })
		end
	end
	return out
end

local function collectTick()
	if #pickups == 0 then
		return
	end
	local who = claimers()
	local now = os.clock()
	local live: { Pickup } = {}
	local taken: { [Pickup]: boolean } = {}

	for _, claimer in who do
		local from = lastSeen[claimer.key] or claimer.position
		lastSeen[claimer.key] = claimer.position
		for _, pickup in pickups do
			if taken[pickup] or not pickup.model.Parent or now < pickup.armAt then
				continue
			end
			-- A match drop belongs to that match; an unlayered one is fair game for anybody.
			if pickup.layer ~= "" and pickup.layer ~= claimer.layer then
				continue
			end
			if distanceToSweep(pickup.position, from, claimer.position) <= Config.CollectRadius then
				taken[pickup] = true
				pay(claimer.player, pickup)
			end
		end
	end

	for _, pickup in pickups do
		if not taken[pickup] and pickup.model.Parent then
			table.insert(live, pickup)
		end
	end
	pickups = live
end

-- ===== API =====

-- Scatter `count` pickups on EVERY live map, each worth `min`..`max` Volts. With no race running
-- (or a map with no racing line) it falls back to a ring around `fallback`, if one was given.
-- Returns how many landed and how many maps were used.
function VoltDropService.scatter(count: number?, min: number?, max: number?, fallback: Vector3?): (number, number)
	local source = template()
	if not source then
		return 0, 0
	end
	local n = math.clamp(math.floor(count or Config.Count), 1, Config.MaxCount)
	local lo = math.clamp(math.floor(min or Config.MinVolts), 1, Config.MaxVoltsPerPickup)
	local hi = math.clamp(math.floor(max or Config.MaxVolts), lo, Config.MaxVoltsPerPickup)

	local placed, maps = 0, 0
	for _, root in liveMaps() do
		local landed = scatterOnMap(root, n, lo, hi, source)
		if landed > 0 then
			placed += landed
			maps += 1
		end
	end
	if placed == 0 and fallback then
		placed = scatterAround(fallback, n, lo, hi, source)
	end
	return placed, maps
end

-- Drop them right in front of the caller, hanging at eye level in a small arc — the command for
-- WATCHING one: the pop, the spin, the bob, and then the collect when you step into it. Placed just
-- outside the collect radius (and armed on the same delay every drop gets) so standing still doesn't
-- swallow it before the pop has played. Returns how many landed.
function VoltDropService.dropInFront(player: Player, count: number?, min: number?, max: number?): number
	local source = template()
	local from = facing(player)
	if not source or not from then
		return 0
	end
	local n = math.clamp(math.floor(count or 3), 1, 24)
	local lo = math.clamp(math.floor(min or Config.MinVolts), 1, Config.MaxVoltsPerPickup)
	local hi = math.clamp(math.floor(max or Config.MaxVolts), lo, Config.MaxVoltsPerPickup)
	local parent = holder()

	for i = 1, n do
		local spread = if n > 1 then (i - 1) / (n - 1) - 0.5 else 0
		local at = from * CFrame.Angles(0, -spread * Config.PreviewArc, 0)
		local point = at.Position + at.LookVector * Config.PreviewDistance
		-- No ground ray: this one hangs where you can see it, not where the floor is.
		spawnOne(point + Vector3.new(0, Config.PreviewHeight - Config.Hover, 0), rollAmount(lo, hi), parent, "", source)
	end
	return n
end

-- One map, as its race starts. Silent unless the rush event is on — this is the hook every match
-- calls, not a drop request.
function VoltDropService.onRaceStart(mapRoot: Instance?)
	if not mapRoot or not Config.rushActive() then
		return
	end
	local source = template()
	if source then
		scatterOnMap(mapRoot, Config.Rush.Count, Config.Rush.MinVolts, Config.Rush.MaxVolts, source)
	end
end

function VoltDropService.clear(): number
	local n = 0
	for _, model in CollectionService:GetTagged(Config.Tag) do
		model:Destroy()
		n += 1
	end
	pickups = {}
	return n
end

function VoltDropService.count(): number
	return #pickups
end

function VoltDropService:Init() end

function VoltDropService:Start()
	if not RunService:IsServer() then
		return
	end
	local since = 0
	RunService.Heartbeat:Connect(function(dt)
		since += dt
		if since >= CHECK_INTERVAL then
			since = 0
			collectTick()
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		lastSeen[`kart:{player.UserId}`] = nil
		lastSeen[`foot:{player.UserId}`] = nil
	end)
end

return VoltDropService
