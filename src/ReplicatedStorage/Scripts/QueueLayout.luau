--!strict
--@title: QueueLayout
--[[@description:
	Parses a "Queue <mode> <n>" station folder under Workspace.QUEUE 1.Queues into an
	ordered list of stand pads, each paired with its display panel. The mode token
	(1v1 / 1v1v1 / 2v2) gives the team COUNT; the number of pads (geometry) gives the
	total player count, so a station self-adjusts as pads are added/removed. Shared by
	LobbyQueueService (server occupancy + matchmaking) and QueueScreenController (panels).

	Geometry classifier: a PAD is flat + wide (low Y extent, both footprint sides large);
	a PANEL is thin + tall (one horizontal side small, large Y). Duplicate candidates at
	the same spot (e.g. a LOW POLY mesh under a platform Model) are clustered to one pad.
]]

local QueueLayout = {}

export type Pad = {
	index: number,
	stand: CFrame, -- where a player stands (pad top, facing the panel)
	center: Vector3,
	topY: number,
	radius: number, -- XZ stand radius, from the pad footprint (a 4v4 pad holds a whole team)
	panel: BasePart?,
}

export type Station = {
	folder: Instance,
	name: string,
	mode: string,
	teamCount: number, -- number of teams = number of pads (one pad per team)
	teamSize: number, -- players per pad/team (the "N" in NvN)
	pads: { Pad },
}

local CLUSTER_XZ = 6 -- candidates within this XZ distance are the same physical spot

local function boundsOf(inst: Instance): (CFrame?, Vector3?)
	if inst:IsA("Model") then
		local ok, cf, size = pcall(function()
			return inst:GetBoundingBox()
		end)
		if ok then
			return cf, size
		end
		return nil, nil
	elseif inst:IsA("BasePart") then
		return inst.CFrame, inst.Size
	end
	return nil, nil
end

-- Flat + wide, but not an oversized shared base slab (some stations sit both pads on one
-- long platform ~33 studs; a real single-occupant pad footprint is ~12-17).
local function isPad(size: Vector3): boolean
	return size.Y < 4 and math.min(size.X, size.Z) > 8 and math.max(size.X, size.Z) < 24
end

local function isPanel(size: Vector3): boolean
	return size.Y > 8 and math.min(size.X, size.Z) < 4
end

local SCREEN_FACE_HINTS = { "surfacegui", "screen", "display", "monitor", "glass" }

local function looksLikeScreenFace(name: string): boolean
	local lower = name:lower()
	for _, hint in SCREEN_FACE_HINTS do
		if lower:find(hint, 1, true) then
			return true
		end
	end
	return false
end

-- Representative BasePart to mount the SurfaceGui on. Prefer a part the artist named for
-- the screen face (SurfaceGUI/Screen/Display/…); otherwise the part with the largest flat
-- face (the display pane reads bigger than the bezel).
local function panelPartOf(inst: Instance): BasePart?
	if inst:IsA("BasePart") then
		return inst
	end
	local named: BasePart? = nil
	local biggestFace: BasePart? = nil
	local bestFace = -1
	for _, d in inst:GetDescendants() do
		if d:IsA("BasePart") then
			if not named and looksLikeScreenFace(d.Name) then
				named = d
			end
			local s = d.Size
			local face = math.max(s.X * s.Y, s.Y * s.Z, s.X * s.Z)
			if face > bestFace then
				bestFace = face
				biggestFace = d
			end
		end
	end
	return named or biggestFace
end

type Cand = { pos: Vector3, top: number, size: Vector3, inst: Instance }

local function cluster(cands: { Cand }): { Cand }
	local clusters: { Cand } = {}
	for _, c in cands do
		local merged = false
		for _, existing in clusters do
			local dx, dz = existing.pos.X - c.pos.X, existing.pos.Z - c.pos.Z
			if (dx * dx + dz * dz) <= CLUSTER_XZ * CLUSTER_XZ then
				-- Prefer the taller/bigger representative (the platform Model over a bare mesh).
				if c.size.Y * c.size.X * c.size.Z > existing.size.X * existing.size.Y * existing.size.Z then
					existing.inst = c.inst
					existing.top = math.max(existing.top, c.top)
				end
				merged = true
				break
			end
		end
		if not merged then
			table.insert(clusters, { pos = c.pos, top = c.top, size = c.size, inst = c.inst })
		end
	end
	return clusters
end

-- "1v1"->teams 2,size 1 ; "2v2"->teams 2,size 2 ; "2v2v2"->teams 3,size 2. teamSize is the
-- first token's value (modes are symmetric); teamCount is how many tokens (= pad count).
function QueueLayout.modeOf(folderName: string): (string, number, number)
	local mode = folderName:match("^Queue%s+(.-)%s+%d+$") or folderName:match("^Queue%s+(.+)$") or folderName
	-- TRIMMED, because the token is a MatchModes id: `Queue 2v2 ` (one trailing space, invisible in the
	-- explorer) resolved to "2v2 ", which byId does not know -- so that pad launched a match with no
	-- mode at all, taking the global race clock and the fallback payout instead of the 2v2's own.
	mode = mode:match("^%s*(.-)%s*$") or mode
	local teamCount = 0
	local teamSize = 0
	for num in string.gmatch(mode, "%d+") do
		teamCount += 1
		if teamSize == 0 then
			teamSize = tonumber(num) or 1
		end
	end
	return mode, math.max(1, teamCount), math.max(1, teamSize)
end

function QueueLayout.parseStation(folder: Instance): Station
	local mode, teamCount, teamSize = QueueLayout.modeOf(folder.Name)

	local padCands: { Cand } = {}
	local panelCands: { Cand } = {}

	local function consider(inst: Instance)
		local cf, size = boundsOf(inst)
		if not cf or not size then
			return
		end
		if isPad(size) then
			table.insert(padCands, { pos = cf.Position, top = cf.Position.Y + size.Y / 2, size = size, inst = inst })
		elseif isPanel(size) then
			table.insert(panelCands, { pos = cf.Position, top = cf.Position.Y, size = size, inst = inst })
		end
	end

	-- One level down as well as the top: the stands live in a "Pads" FOLDER, and a Folder has no
	-- bounds of its own, so scanning only direct children saw no pads at all — a station was parsed
	-- off whatever loose Platform meshes it happened to also carry (two stations had two, one had
	-- one, five had none and were dead).
	for _, child in folder:GetChildren() do
		if child:IsA("Folder") or (child.Name == "Screen" and child:IsA("Model")) then
			for _, sub in child:GetChildren() do
				consider(sub)
			end
		else
			consider(child)
		end
	end

	-- A marked pad beats a measured one. The size heuristic can only GUESS which slab is a stand, and
	-- it guessed off the Platform meshes that have since been deleted from the art — which is what
	-- killed five stations at once. A "Teleporter" volume is the artist saying "a player stands here",
	-- so wherever they exist they ARE the pad list and the geometry pass is ignored.
	local marked: { Cand } = {}
	for _, d in folder:GetDescendants() do
		if d.Name == "Teleporter" and d:IsA("BasePart") then
			table.insert(marked, {
				pos = d.Position,
				-- The stand surface is the pad UNDER the marker, not the marker's own lid.
				top = d.Position.Y - d.Size.Y / 2,
				size = d.Size,
				inst = d,
			})
		end
	end
	if #marked > 0 then
		padCands = marked
	end

	local padClusters = cluster(padCands)
	local panelClusters = cluster(panelCands)

	-- Stable order: by Z then X.
	table.sort(padClusters, function(a, b)
		if math.abs(a.pos.Z - b.pos.Z) > 1 then
			return a.pos.Z < b.pos.Z
		end
		return a.pos.X < b.pos.X
	end)

	local pads: { Pad } = {}
	for i, pc in padClusters do
		-- Nearest panel by XZ.
		local panelInst: Instance? = nil
		local best = math.huge
		for _, pn in panelClusters do
			local dx, dz = pn.pos.X - pc.pos.X, pn.pos.Z - pc.pos.Z
			local d = dx * dx + dz * dz
			if d < best then
				best = d
				panelInst = pn.inst
			end
		end
		local panelPart = panelInst and panelPartOf(panelInst)
		local center = Vector3.new(pc.pos.X, pc.top, pc.pos.Z)
		local stand: CFrame
		if panelPart then
			local look = Vector3.new(panelPart.Position.X, center.Y, panelPart.Position.Z)
			stand = CFrame.lookAt(center, look)
		else
			stand = CFrame.new(center)
		end
		table.insert(pads, {
			index = i,
			stand = stand,
			center = center,
			topY = pc.top,
			radius = math.max(pc.size.X, pc.size.Z) / 2 + 1,
			panel = panelPart,
		})
	end

	return {
		folder = folder,
		name = folder.Name,
		mode = mode,
		teamCount = teamCount,
		teamSize = teamSize,
		pads = pads,
	}
end

-- All stations under the queues folder, or {} if it's missing.
function QueueLayout.allStations(queuesFolder: Instance?): { Station }
	local out: { Station } = {}
	if not queuesFolder then
		return out
	end
	for _, folder in queuesFolder:GetChildren() do
		if folder.Name:match("^Queue") then
			table.insert(out, QueueLayout.parseStation(folder))
		end
	end
	return out
end

-- Which face of `panel` points toward `target` (so a SurfaceGui shows on the pad side).
function QueueLayout.faceToward(panel: BasePart, target: Vector3): Enum.NormalId
	local toTarget = (target - panel.Position)
	local cf = panel.CFrame
	local faces = {
		{ Enum.NormalId.Right, cf.RightVector },
		{ Enum.NormalId.Left, -cf.RightVector },
		{ Enum.NormalId.Top, cf.UpVector },
		{ Enum.NormalId.Bottom, -cf.UpVector },
		{ Enum.NormalId.Back, cf.LookVector },
		{ Enum.NormalId.Front, -cf.LookVector },
	}
	local best = faces[1][1]
	local bestDot = -math.huge
	for _, f in faces do
		local d = (f[2] :: Vector3):Dot(toTarget)
		if d > bestDot then
			bestDot = d
			best = f[1] :: Enum.NormalId
		end
	end
	return best
end

-- Split N ordered pad indices across teamCount teams as evenly as possible (block layout:
-- pads [1..k] team 1, next k team 2, …). Returns { [padIndex] = teamId }.
function QueueLayout.teamAssignment(padCount: number, teamCount: number): { [number]: number }
	local map: { [number]: number } = {}
	if teamCount <= 1 then
		for i = 1, padCount do
			map[i] = i -- FFA: each pad its own team
		end
		return map
	end
	local perTeam = math.ceil(padCount / teamCount)
	for i = 1, padCount do
		map[i] = math.min(teamCount, math.floor((i - 1) / perTeam) + 1)
	end
	return map
end

return QueueLayout
