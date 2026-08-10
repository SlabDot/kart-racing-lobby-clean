--!nonstrict
-- nonstrict: Studio plugin; `plugin` + plugin APIs aren't in Luau's strict defs.
--@title: MapValidator.plugin
--[[@description:
	Studio plugin to check / build / validate a race MAP against the contract
	the round system reads at runtime:
	  Map (Folder, preferred — or Model; name == a MapConfig key)
	    GameLogic (Folder)
	      LapDetection   (BasePart)  -- finish-line .Touched trigger
	      SpawnLocations (Folder) -> Spawn1..SpawnN (BaseParts, up to MaxSpawns)
	    <drivable ground geometry + decor anywhere in the map>
	GOTCHA: maps are cloned AS-IS at their baked world coordinates - there is no
	re-pivot at load, so build/position the map where it should live. Buttons: Check
	Map, Build Starter, Send to Maps, Full Report. Names/sizes -> MapNames.config.
	Studio-only.
]]

local Selection = game:GetService("Selection")
local ChangeHistoryService = game:GetService("ChangeHistoryService")

local configModule = script:FindFirstChild("MapNames.config")
if not configModule or not configModule:IsA("ModuleScript") then
	error(
		"[MapValidator] Could not find the child ModuleScript \"MapNames.config\". "
			.. "Keep MapNames.config as a child of the MapValidatorPlugin script. (See README -> Install.)"
	)
end
local config = require(configModule)

local PLUGIN_NAME = "Map Validator"
local LOG_PREFIX = "[MapValidator]"
local TICK = "\u{2713}" -- ✓
local CROSS = "\u{2717}" -- ✗
local WARN = "\u{26A0}" -- ⚠
local DASH = "\u{2022}" -- •

-- Output helpers + a per-run tally

type Tally = { pass: number, warn: number, fail: number }

local function newTally(): Tally
	return { pass = 0, warn = 0, fail = 0 }
end

local function line(msg: string)
	print(string.format("%s %s", LOG_PREFIX, msg))
end

local function header(title: string)
	print("")
	print(string.format("%s ===== %s =====", LOG_PREFIX, title))
end

-- A hard requirement. pass=false is a FAIL (map will not work).
local function must(t: Tally, label: string, pass: boolean, detail: string?): boolean
	local mark = if pass then TICK else CROSS
	if pass then t.pass += 1 else t.fail += 1 end
	if detail and detail ~= "" then
		print(string.format("%s  %s  %s -- %s", LOG_PREFIX, mark, label, detail))
	else
		print(string.format("%s  %s  %s", LOG_PREFIX, mark, label))
	end
	return pass
end

-- A soft requirement. ok=false is a WARN (map loads but something is off).
local function should(t: Tally, label: string, ok: boolean, detail: string?): boolean
	local mark = if ok then TICK else WARN
	if ok then t.pass += 1 else t.warn += 1 end
	if detail and detail ~= "" then
		print(string.format("%s  %s  %s -- %s", LOG_PREFIX, mark, label, detail))
	else
		print(string.format("%s  %s  %s", LOG_PREFIX, mark, label))
	end
	return ok
end

local function infoRow(label: string, detail: string)
	print(string.format("%s  %s  %s: %s", LOG_PREFIX, DASH, label, detail))
end

local function vecStr(v: Vector3): string
	return string.format("(%.1f, %.1f, %.1f)", v.X, v.Y, v.Z)
end

-- Selection resolution

-- A map root is a Folder (preferred) or a Model — anything that can carry the
-- GameLogic contract. (Resolved by the GameLogic child, not the class, so a
-- decorative inner Model never gets mistaken for the map root.)
local function isMapRoot(inst: Instance): boolean
	return (inst:IsA("Folder") or inst:IsA("Model")) and inst:FindFirstChild("GameLogic") ~= nil
end

local function resolveModel(): (Instance?, string?)
	local sel = Selection:Get()
	if #sel == 0 then
		return nil, "nothing selected -- select the map Folder in the Explorer"
	end
	if #sel > 1 then
		return nil, string.format("%d items selected -- select exactly ONE map Folder/Model", #sel)
	end
	local inst = sel[1]
	-- Direct hit: a Folder/Model that owns GameLogic.
	if isMapRoot(inst) then
		return inst, nil
	end
	-- Adopt the nearest ancestor that owns GameLogic (selected a child part/folder).
	local ancestor = inst.Parent
	while ancestor and ancestor ~= game do
		if isMapRoot(ancestor) then
			return ancestor, string.format("(adopted map \"%s\" from selected \"%s\")", ancestor.Name, inst.Name)
		end
		ancestor = ancestor.Parent
	end
	-- Fall back to a bare Folder/Model so Check can report the missing GameLogic.
	if inst:IsA("Folder") or inst:IsA("Model") then
		return inst, nil
	end
	return nil, string.format("selected \"%s\" is a %s, not a map Folder/Model", inst.Name, inst.ClassName)
end

-- Spawn collection

type SpawnEntry = { index: number, part: BasePart }

-- Collect Spawn<n> parts + structural issues (non-BasePart, dupes, 1..N gaps).
local function collectSpawns(spawnFolder: Instance): ({ SpawnEntry }, { string })
	local prefix = config.SpawnPrefix
	local pattern = "^" .. prefix .. "(%d+)$"
	local byIndex: { [number]: BasePart } = {}
	local issues: { string } = {}

	for _, child in spawnFolder:GetChildren() do
		local m = child.Name:match(pattern)
		if m then
			if not child:IsA("BasePart") then
				table.insert(issues, string.format("'%s' is a %s, not a BasePart", child.Name, child.ClassName))
			else
				local idx = tonumber(m)
				if byIndex[idx] then
					table.insert(issues, string.format("duplicate %s%d", prefix, idx))
				else
					byIndex[idx] = child
				end
			end
		end
	end

	local entries: { SpawnEntry } = {}
	for idx, part in byIndex do
		table.insert(entries, { index = idx, part = part })
	end
	table.sort(entries, function(a, b)
		return a.index < b.index
	end)

	-- Indices must run 1..N with no gaps; RoundService walks them in order.
	for expected = 1, #entries do
		if not byIndex[expected] then
			table.insert(issues, string.format("missing %s%d (sequence must be 1..N with no gaps)", prefix, expected))
		end
	end

	return entries, issues
end

-- Raycast down from a pad's centre (ignoring pads + finish trigger) for solid
-- ground. Returns the drop distance to the first hit, or nil if nothing in reach.
local function groundDropBelow(pad: BasePart, ignore: { Instance }): number?
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	params.IgnoreWater = true
	local from = pad.Position
	local result = workspace:Raycast(from, Vector3.new(0, -(config.GroundProbeStuds + pad.Size.Y), 0), params)
	if result then
		return from.Y - result.Position.Y
	end
	return nil
end

-- CHECK

-- Kart visual forward is Body local -X, so after PivotTo(pad) it faces
-- -pad.RightVector. Reported so designers can confirm the grid aims down-track.
local function kartFacing(pad: BasePart): Vector3
	return -pad.CFrame.RightVector
end

-- Manual AABB over every BasePart (a Folder has no GetBoundingBox). Returns
-- (centerCFrame, size); zero-size at origin when the map has no parts.
local function mapBoundingBox(root: Instance): (CFrame, Vector3)
	local minV = Vector3.new(math.huge, math.huge, math.huge)
	local maxV = Vector3.new(-math.huge, -math.huge, -math.huge)
	local any = false
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			any = true
			local half = d.Size * 0.5
			minV = minV:Min(d.Position - half)
			maxV = maxV:Max(d.Position + half)
		end
	end
	if not any then
		return CFrame.new(), Vector3.zero
	end
	return CFrame.new((minV + maxV) * 0.5), (maxV - minV)
end

local function checkMap(model: Instance, t: Tally): { SpawnEntry }
	header("CHECK  " .. model.Name)

	-- GameLogic
	local gameLogic = model:FindFirstChild(config.GameLogicFolder)
	if not must(t, "has " .. config.GameLogicFolder .. " folder", gameLogic ~= nil and gameLogic:IsA("Folder")) then
		line("  -> cannot validate further without GameLogic; aborting check.")
		return {}
	end

	-- LapDetection
	local lap = gameLogic:FindFirstChild(config.LapDetectionName)
	local lapIsPart = lap ~= nil and lap:IsA("BasePart")
	must(t, config.LapDetectionName .. " is a BasePart", lapIsPart, if lap then nil else "missing")
	if lapIsPart then
		must(t, "  " .. config.LapDetectionName .. ".CanTouch = true", lap.CanTouch == true,
			if lap.CanTouch then nil else "Touched never fires -> ZERO laps will count")
		if config.WarnIfLapCollidable then
			should(t, "  " .. config.LapDetectionName .. " is non-colliding", lap.CanCollide == false,
				if lap.CanCollide then "CanCollide=true -> karts bump the finish line instead of driving through" else nil)
		end
		should(t, "  " .. config.LapDetectionName .. " is Anchored", lap.Anchored == true,
			if lap.Anchored then nil else "unanchored trigger will fall")
		-- biggest face area; a sliver lets fast karts tunnel through between frames
		local s = lap.Size
		local biggestFace = math.max(s.X * s.Y, s.X * s.Z, s.Y * s.Z)
		should(t, "  " .. config.LapDetectionName .. " face is wide enough", biggestFace >= config.MinLapDetectionArea,
			string.format("face area %.0f (min %d)", biggestFace, config.MinLapDetectionArea))
	end

	-- SpawnLocations
	local spawnFolder = gameLogic:FindFirstChild(config.SpawnLocationsFolder)
	if not must(t, "has " .. config.SpawnLocationsFolder .. " folder", spawnFolder ~= nil and spawnFolder:IsA("Folder")) then
		return {}
	end

	local spawns, issues = collectSpawns(spawnFolder)
	must(t, string.format("has at least %d %s pad", config.MinSpawns, config.SpawnPrefix), #spawns >= config.MinSpawns,
		string.format("%d found", #spawns))
	should(t, string.format("within the %d-player cap", config.MaxSpawns), #spawns <= config.MaxSpawns,
		string.format("%d pads > MaxSpawns %d", #spawns, config.MaxSpawns))
	must(t, "spawn numbering is clean (1..N, no gaps/dupes/non-parts)", #issues == 0)
	for _, issue in issues do
		line("      " .. CROSS .. " " .. issue)
	end

	if #spawns == 0 then
		return spawns
	end

	-- Placement: grounded, spaced, consistently aimed.
	local ignore: { Instance } = { spawnFolder }
	if lapIsPart then
		table.insert(ignore, lap)
	end

	local floating = 0
	for _, e in spawns do
		local drop = groundDropBelow(e.part, ignore)
		if not drop or drop > config.GroundProbeStuds then
			floating += 1
		end
	end
	should(t, "every pad sits over solid ground", floating == 0,
		if floating > 0 then string.format("%d pad(s) float / have no ground within %d studs", floating, config.GroundProbeStuds) else nil)

	-- Overlap: nearest centre-to-centre distance.
	local tooClose = 0
	for i = 1, #spawns do
		for j = i + 1, #spawns do
			if (spawns[i].part.Position - spawns[j].part.Position).Magnitude < config.MinSpawnSpacingStuds then
				tooClose += 1
			end
		end
	end
	should(t, "pads are not overlapping", tooClose == 0,
		if tooClose > 0 then string.format("%d pad pair(s) closer than %d studs", tooClose, config.MinSpawnSpacingStuds) else nil)

	-- Facing consistency (start line should be aligned).
	local ref = kartFacing(spawns[1].part)
	local maxOff = 0
	for _, e in spawns do
		local dot = math.clamp(kartFacing(e.part):Dot(ref), -1, 1)
		maxOff = math.max(maxOff, math.deg(math.acos(dot)))
	end
	should(t, "pads face a consistent direction", maxOff <= config.FacingToleranceDeg,
		string.format("max spread %.0f° (tolerance %d°)", maxOff, config.FacingToleranceDeg))

	-- Finish line near the grid.
	if lapIsPart then
		local gridCentre = Vector3.zero
		for _, e in spawns do
			gridCentre += e.part.Position
		end
		gridCentre /= #spawns
		local dist = (Vector3.new(lap.Position.X, 0, lap.Position.Z) - Vector3.new(gridCentre.X, 0, gridCentre.Z)).Magnitude
		should(t, "finish line is near the grid", dist <= config.LapNearSpawnStuds,
			string.format("%.0f studs from grid centre", dist))
	end

	-- Drivable ground present (something big + collidable to race on).
	local hasGround = false
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") and d.CanCollide and d.Size.X * d.Size.Z >= 400 then
			hasGround = true
			break
		end
	end
	should(t, "map has drivable ground", hasGround,
		if hasGround then nil else "no large collidable surface found -- karts may fall through")

	return spawns
end

-- BUILD STARTER MAP

local function newPart(name: string, size: Vector3, cframe: CFrame, color: Color3, parent: Instance): BasePart
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.CFrame = cframe
	p.Color = color
	p.Anchored = true
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

local function buildStarterMap()
	local b = config.Build
	local recording = ChangeHistoryService:TryBeginRecording("MapValidator: Build Starter Map")

	-- Maps are Folders (cloned as-is at baked coordinates — no pivot needed, so
	-- no PrimaryPart). A Model still validates, but Folder is the house style.
	local map = Instance.new("Folder")
	map.Name = b.MapName

	-- Ground (top face at y = GroundSize.Y/2). Built at origin; reposition after.
	local groundTopY = b.GroundSize.Y / 2
	local ground = newPart("Ground", b.GroundSize, CFrame.new(0, 0, 0), b.GroundColor, map)
	ground.Material = b.GroundMaterial

	local gameLogic = Instance.new("Folder")
	gameLogic.Name = config.GameLogicFolder
	gameLogic.Parent = map

	-- Spawn grid: N columns wide, ceil(N/cols) deep, behind the finish line.
	-- Karts face -X (toward the line); pads are identity-oriented so -RightVector = -X.
	local n = config.MaxSpawns
	local cols = math.max(1, b.SpawnColumns)
	local padY = groundTopY + b.SpawnSize.Y / 2

	local spawnFolder = Instance.new("Folder")
	spawnFolder.Name = config.SpawnLocationsFolder
	spawnFolder.Parent = gameLogic

	for i = 1, n do
		local row = math.floor((i - 1) / cols) -- 0-based, front to back (+X)
		local col = (i - 1) % cols
		local x = b.StartLineGapStuds + row * b.SpawnRowGapStuds
		local z = (col - (cols - 1) / 2) * b.SpawnColGapStuds
		newPart(config.SpawnPrefix .. i, b.SpawnSize, CFrame.new(x, padY, z), b.SpawnColor, spawnFolder)
	end

	-- Finish line in front of the front row (smaller X), spanning the grid width.
	local lap = newPart(config.LapDetectionName, b.LapSize, CFrame.new(0, groundTopY + b.LapSize.Y / 2, 0), b.LapColor, gameLogic)
	lap.Material = Enum.Material.Neon
	lap.Transparency = 0.5
	lap.CanCollide = false
	lap.CanTouch = true
	lap.CanQuery = false

	map.Parent = workspace
	Selection:Set({ map })

	if recording then
		ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
	end

	header("BUILD")
	line(string.format("%s built '%s' at the origin with %d spawn pads + a finish line.", TICK, b.MapName, n))
	infoRow("next", "position/dress the map, then run Check Map. When happy, move it into ServerStorage.Maps")
	infoRow("note", "name the Folder to match a MapConfig key (Default / Blue / Yellow / Ocean / your own)")
	infoRow("karts face", "-X (toward the finish line). To aim the grid down YOUR track, select the Folder's CONTENTS and rotate (a Folder can't be dragged as a unit like a Model).")
end

-- SEND TO MAPS  (publish into ServerStorage.Maps so it's playable)
--
-- ServerStorage, not ReplicatedStorage: MapService clones the map on the SERVER and the clone
-- replicates from Workspace by itself, so a client-visible copy is a full extra download at join for
-- something no client reads -- and ReplicatedStorage is never streamed, so it also opts the map out
-- of StreamingEnabled. An existing ReplicatedStorage.Assets.Maps is still honoured (MapService falls
-- back to it) but nothing new should be published there.

local function ensureMapsFolder(): Folder
	local ss = game:GetService("ServerStorage")
	local maps = ss:FindFirstChild("Maps")
	if not (maps and maps:IsA("Folder")) then
		maps = Instance.new("Folder")
		maps.Name = "Maps"
		maps.Parent = ss
	end
	return maps
end

local function sendToMaps()
	local model, reason = resolveModel()
	if not model then
		line(CROSS .. " " .. tostring(reason))
		return
	end
	-- Min-viable gate so we never publish a map the round system can't read.
	local gl = model:FindFirstChild(config.GameLogicFolder)
	local spawns = gl and gl:FindFirstChild(config.SpawnLocationsFolder)
	if not (gl and gl:IsA("Folder") and spawns) then
		line(string.format("%s '%s' is missing %s/%s -- run Check Map and fix the failures first.",
			CROSS, model.Name, config.GameLogicFolder, config.SpawnLocationsFolder))
		return
	end

	local recording = ChangeHistoryService:TryBeginRecording("MapValidator: Send to Maps")
	local maps = ensureMapsFolder()
	local existing = maps:FindFirstChild(model.Name)
	if existing then
		existing:Destroy()
	end
	local clone = model:Clone()
	clone.Parent = maps
	if recording then
		ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
	end

	header("SEND TO MAPS")
	line(string.format("%s published '%s' to ServerStorage.Maps (%s).",
		TICK, model.Name, if existing then "replaced existing" else "new"))
	infoRow("ballot", "the Folder name must match a MapConfig key to appear on the vote")
	infoRow("iterate", "keep editing the workspace copy, then Send to Maps again to re-publish")
end

-- FULL REPORT

local function fullReport(model: Instance, t: Tally, spawns: { SpawnEntry })
	header("REPORT  " .. model.Name)

	local cf, size = mapBoundingBox(model)
	infoRow("bounding box", string.format("%s centred at %s", vecStr(size), vecStr(cf.Position)))

	local partCount = 0
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			partCount += 1
		end
	end
	infoRow("BasePart count", tostring(partCount))
	infoRow("spawn pads", string.format("%d (cap %d)", #spawns, config.MaxSpawns))

	for _, e in spawns do
		local f = kartFacing(e.part)
		infoRow(string.format("%s%d", config.SpawnPrefix, e.index),
			string.format("pos %s  top %s  kart-faces %s", vecStr(e.part.Position),
				vecStr(e.part.Position + Vector3.new(0, e.part.Size.Y / 2, 0)), vecStr(f)))
	end
end

-- Button entrypoints

local function runCheck()
	local model, reason = resolveModel()
	if not model then
		line(CROSS .. " " .. tostring(reason))
		return
	end
	if reason then
		line(reason)
	end
	local t = newTally()
	checkMap(model, t)
	header("RESULT")
	line(string.format("%d passed, %d warning(s), %d failure(s)", t.pass, t.warn, t.fail))
	if t.fail == 0 and t.warn == 0 then
		line(TICK .. " map satisfies the round-system contract.")
	elseif t.fail == 0 then
		line(WARN .. " map will load, but review the warnings above.")
	else
		line(CROSS .. " map will NOT work until the failures above are fixed.")
	end
end

local function runReport()
	local model, reason = resolveModel()
	if not model then
		line(CROSS .. " " .. tostring(reason))
		return
	end
	if reason then
		line(reason)
	end
	local t = newTally()
	local spawns = checkMap(model, t)
	fullReport(model, t, spawns)
	header("RESULT")
	line(string.format("%d passed, %d warning(s), %d failure(s)", t.pass, t.warn, t.fail))
end

-- Toolbar

local toolbar = plugin:CreateToolbar(PLUGIN_NAME)

local checkButton = toolbar:CreateButton("Check Map", "Validate the selected map Folder against the round-system contract", "")
checkButton.ClickableWhenViewportHidden = true
checkButton.Click:Connect(function()
	checkButton:SetActive(false)
	runCheck()
end)

local buildButton = toolbar:CreateButton("Build Starter", "Drop a ready, valid starter map (ground + finish line + spawn pads)", "")
buildButton.ClickableWhenViewportHidden = true
buildButton.Click:Connect(function()
	buildButton:SetActive(false)
	buildStarterMap()
end)

local sendButton = toolbar:CreateButton("Send to Maps", "Publish the selected map into ServerStorage.Maps so it can load in a round", "")
sendButton.ClickableWhenViewportHidden = true
sendButton.Click:Connect(function()
	sendButton:SetActive(false)
	sendToMaps()
end)

local reportButton = toolbar:CreateButton("Full Report", "Check + spawn world poses, kart facings, bounds and counts", "")
reportButton.ClickableWhenViewportHidden = true
reportButton.Click:Connect(function()
	reportButton:SetActive(false)
	runReport()
end)

line("loaded. Buttons: Check Map | Build Starter | Send to Maps | Full Report. Names/sizes -> MapNames.config.")
