--@title: PodiumShowcase
--[[@description:
	World victory showcase for the in-lobby Match. Poses the winning karts on AUTHORED markers
	(GameLogic.Showcase.Spot1..SpotN — each part's position + facing is the pose, dropped onto the floor
	measured beneath it) and hands the client a FIXED camera (GameLogic.Showcase.Camera) so the shot
	never moves. FFA → the top finishers fill
	the spots in order; team → the winning team's members. The full result rows ride along in the
	payload so the client can fill the authored WinPanel from them. Nil-safe: no Showcase or no Spot
	markers → nil, and Match skips straight to the results.
]]

local Import = require(script:FindFirstAncestor("Services").Import)
local BotDriver = Import("BotDriver")

local PodiumShowcase = {}

local GROUND_CLEARANCE = 0.05

-- FFA = no team has more than one member (each racer their own team). Mirrors WinStatsController.
local function isFFA(results: { any }): boolean
	local sizes: { [any]: number } = {}
	local maxSize = 0
	for _, e in results do
		local key = if e.teamId ~= nil then e.teamId else e.userId
		sizes[key] = (sizes[key] or 0) + 1
		maxSize = math.max(maxSize, sizes[key])
	end
	return maxSize <= 1
end

local function sortedByPosition(results: { any }): { any }
	local out: { any } = {}
	for _, e in results do
		table.insert(out, e)
	end
	table.sort(out, function(a, b)
		return (tonumber(a.position) or 99) < (tonumber(b.position) or 99)
	end)
	return out
end

local function kartsByOwner(folder: Folder?): { [number]: Model }
	local out: { [number]: Model } = {}
	if folder then
		for _, k in folder:GetChildren() do
			if k:IsA("Model") then
				local owner = k:GetAttribute("OwnerUserId")
				if typeof(owner) == "number" then
					out[owner] = k
				end
			end
		end
	end
	return out
end

-- Spot1..SpotN parts under the Showcase marker, in numeric order (gaps skipped).
local function spotsOf(showcase: Instance): { BasePart }
	local byIndex: { [number]: BasePart } = {}
	local maxN = 0
	for _, c in showcase:GetChildren() do
		local n = tonumber(string.match(c.Name, "^Spot(%d+)$"))
		if n and c:IsA("BasePart") then
			byIndex[n] = c
			maxN = math.max(maxN, n)
		end
	end
	local out: { BasePart } = {}
	for i = 1, maxN do
		if byIndex[i] then
			table.insert(out, byIndex[i])
		end
	end
	return out
end

-- Model:GetBoundingBox is pivot-oriented, so this is the true lowest point only once the kart is
-- level — which poseKart guarantees before it reads it.
local function bottomY(model: Model): number
	local cf, size = model:GetBoundingBox()
	return cf.Position.Y - size.Y * 0.5
end

-- Pivot-to-wheel drop. The server kart is THIN — the wheels only exist on the client — so its
-- bounding box bottoms out at the Body and fitting THAT to the floor buries the wheels by up to a
-- stud and a half. Spawn stamps the ride height it measured off the full model.
local function restLift(model: Model): number
	local rest = model:GetAttribute("RestingYOffset")
	if type(rest) == "number" then
		return rest
	end
	return model:GetPivot().Position.Y - bottomY(model)
end

-- Floor under a marker. The Spot parts are authored at chassis height rather than on the ground, and
-- the pivot-to-wheel drop runs from 0.07 (a hover shell) to 4.9 (a monster-truck skin), so the rest
-- height has to be measured per kart. Markers are CanQuery=false and skip themselves.
local function floorUnder(spot: BasePart, kartFolder: Folder?): number?
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = if kartFolder then { kartFolder } else {}
	params.IgnoreWater = true
	local hit = workspace:Raycast(spot.Position + Vector3.new(0, 6, 0), Vector3.new(0, -300, 0), params)
	return hit and hit.Position.Y or nil
end

-- Stand a kart flat on `ground` with its VISUAL front (kart forward = -Body.RightVector, the repo
-- convention) turned toward `dir`. Whatever pitch/roll it ended the race with is dropped: a tilted
-- kart both looks wrong on a podium and breaks the ground fit.
local function poseKart(model: Model, ground: Vector3, dir: Vector3)
	local body = model:FindFirstChild("Body")
	if not (body and body:IsA("BasePart")) then
		body = model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart")
	end
	if not body then
		return
	end
	model.PrimaryPart = body
	local target = Vector3.new(dir.X, 0, dir.Z)
	target = if target.Magnitude > 1e-3 then target.Unit else Vector3.new(0, 0, 1)
	model:PivotTo(CFrame.lookAlong(ground, Vector3.yAxis:Cross(-target), Vector3.yAxis))
	model:PivotTo(model:GetPivot() + Vector3.new(0, restLift(model) + GROUND_CLEARANCE, 0))
end

export type Showcase = {
	placements: { { entry: any, kart: Model?, ground: Vector3, pos: Vector3, dir: Vector3, rank: number } },
	anchorCFrame: CFrame,
	payload: any,
}

-- Build the showcase plan (does NOT move karts yet — Match freezes clients first). `duration` rides in
-- the client payload. nil when the map has no Showcase/Spot markers or nobody finished.
function PodiumShowcase.build(results: { any }, kartFolder: Folder?, gameLogic: Instance?, duration: number): Showcase?
	local showcase = gameLogic and gameLogic:FindFirstChild("Showcase")
	if not showcase then
		return nil
	end
	local spots = spotsOf(showcase)
	if #spots == 0 then
		return nil
	end
	local sorted = sortedByPosition(results)
	if #sorted == 0 then
		return nil
	end
	-- The first finisher is not always on the winning side: a team down a member scores its laps
	-- scaled up, so `won` (set by the payout) is the authority and position only orders the podium.
	local champion = sorted[1]
	for _, e in sorted do
		if e.won then
			champion = e
			break
		end
	end
	local ffa = isFFA(results)

	local podium: { any } = {}
	if ffa then
		for i = 1, math.min(#spots, #sorted) do
			podium[i] = sorted[i]
		end
	else
		for _, e in sorted do
			if e.teamId == champion.teamId and #podium < #spots then
				table.insert(podium, e)
			end
		end
	end

	local kartOf = kartsByOwner(kartFolder)
	-- Only kart-bearing entries take a spot. A winner who disconnected mid-race (payout skips them) or
	-- whose grid spawn failed still reaches `podium`, and present() would skip it -- leaving an empty
	-- riser in the middle of the formation while hideNonWinners has dimmed everyone else.
	local placements = {}
	for _, e in podium do
		local kart = kartOf[tonumber(e.userId) or 0]
		if kart then
			local spot = spots[#placements + 1]
			local lift = restLift(kart)
			local groundY = floorUnder(spot, kartFolder) or (spot.Position.Y - lift)
			table.insert(placements, {
				entry = e,
				kart = kart,
				ground = Vector3.new(spot.Position.X, groundY, spot.Position.Z),
				pos = Vector3.new(spot.Position.X, groundY + lift + GROUND_CLEARANCE, spot.Position.Z),
				dir = spot.CFrame.LookVector,
				rank = #placements + 1,
			})
		end
	end
	if #placements == 0 then
		return nil
	end

	-- Full result rows (with rank) so the client can fill the AUTHORED WinPanel stat cards, not a
	-- code-built card. The banner still reads winners[i].name.
	local winners = {}
	for _, pl in placements do
		local row = table.clone(pl.entry)
		row.rank = pl.rank
		table.insert(winners, row)
	end

	-- Centroid of the posed karts — the camera looks HERE (from the marker), so the marker's rotation
	-- is irrelevant and the shot always frames the karts.
	local center = Vector3.zero
	for _, pl in placements do
		center += pl.pos
	end
	center /= #placements

	-- Which side EVERY racer was on. The showcase is one broadcast to all viewers, so the banner can
	-- only say "your team" / "enemy team" if each client can look its own userId up here. String keys:
	-- a bot's id is negative, and sparse numeric keys are a worse thing to hand a remote.
	local teams: { [string]: any } = {}
	for _, e in results do
		local uid = tonumber(e.userId)
		if uid then
			teams[tostring(uid)] = e.teamId
		end
	end

	local cameraPart = showcase:FindFirstChild("Camera")
	local cameraCFrame = (cameraPart and cameraPart:IsA("BasePart")) and (cameraPart :: BasePart).CFrame or nil

	-- BOT KARTS ARE DRAWN BY THE CLIENT. A bot's kart has no server bodywork at all (thin
	-- replication) and its probe is parked off the arena, so present()'s PivotTo below moves nothing
	-- anyone can see — the winning bot stayed out on the track while the human karts posed. The spots
	-- travel instead, and each viewer plants its own copy (WinnerShowcaseController.poseKarts).
	local camPos = if cameraCFrame then cameraCFrame.Position else nil
	local poses = {}
	for _, pl in placements do
		table.insert(poses, {
			userId = pl.entry.userId,
			ground = pl.ground,
			look = if camPos then camPos - pl.pos else pl.dir,
		})
	end
	local fov = cameraPart and cameraPart:GetAttribute("FOV")
	local anchorCFrame = if showcase:IsA("BasePart") then (showcase :: BasePart).CFrame else CFrame.new(center)

	return {
		placements = placements,
		anchorCFrame = anchorCFrame,
		payload = {
			anchorCFrame = anchorCFrame,
			cameraCFrame = cameraCFrame,
			cameraFOV = if type(fov) == "number" then fov else nil,
			focusPosition = center,
			winners = winners,
			poses = poses,
			teamId = champion.teamId,
			teams = teams,
			isTeam = not ffa,
			duration = duration,
		},
	}
end

-- Plant the poses. Bodies are anchored/authoritative, so after the clients freeze their local kart
-- views (KartController.freezeAll) these CFrames are what everyone sees. The stat panels are the
-- client's job (the authored WinPanel, drawn along the bottom so these karts stay in frame).
function PodiumShowcase.present(showcase: Showcase, lift: number?)
	local cam = showcase.payload and showcase.payload.cameraCFrame
	local camPos: Vector3? = if typeof(cam) == "CFrame" then (cam :: CFrame).Position else nil
	local bump = Vector3.new(0, lift or 0, 0)
	for _, pl in showcase.placements do
		if pl.kart and pl.kart.Parent then
			-- Turn each kart to LOOK AT the camera (fallback: the Spot's own facing).
			local dir = if camPos then camPos - pl.pos else pl.dir
			poseKart(pl.kart, pl.ground + bump, dir)
			-- A BOT is still being simulated: its next step rewrites this CFrame from the sim state and
			-- the kart is back on the track. Hand the pose to the sim instead. No-op for a human.
			local owner = tonumber(pl.kart:GetAttribute("OwnerUserId"))
			local body = pl.kart.PrimaryPart
			if owner and body then
				BotDriver.parkAt(owner, body.CFrame)
			end
		end
	end
end

-- Re-assert the poses (no new cards) — a client that froze a beat slow overwrote present()'s pose
-- with its own last local frame (the view rewrites Body every frame and always beats replication).
-- The lift alternates because it is the whole point: a PivotTo back to the CFrame the parts already
-- hold writes no property and REPLICATES NOTHING, so the one client that needed the re-assert is
-- exactly the one it could never reach. A hair of height makes every restage a real delta.
local RESTAGE_LIFT = 0.005
local restageLifted = false
function PodiumShowcase.restage(showcase: Showcase)
	restageLifted = not restageLifted
	PodiumShowcase.present(showcase, if restageLifted then RESTAGE_LIFT else 0)
end

return PodiumShowcase
