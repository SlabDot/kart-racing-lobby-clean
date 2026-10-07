--@title: InGameHud.TrackProgress
--[[@description:
	The RaceInfoHud `SpeedBar`: every racer in the match as a headshot sliding toward the finish flag,
	read client-side off the map's RoadNodes line. With a lap goal the bar is the WHOLE race and each
	marker rides its side's combined progress; without one it is the current lap. The followed racer
	drives the fill and the metres left; the rest ride smaller, ringed ally-blue / rival-red.
]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Enums = require(game:GetService("ReplicatedStorage").Scripts.Enums)
local RoadPath = Import("Scripts/RoadPath")
local MatchLayer = Import("Scripts/MatchLayer")
local MatchScene = Import("Scripts/MatchScene")
local DisplayName = Import("Scripts/DisplayName")
local KartPoseCache = Import("KartPoseCache")
local Loop = Import("Loop")
local UIAnim = Import("UIAnim")
local PlayerState = Import("PlayerState")

local TrackProgress = {}

local STUDS_PER_METRE = 1 -- the HUD's convention: the speed readouts show 1 stud/s as 1 km/h
local FOLLOW = 14 -- how hard a marker chases its kart; the samples are exact, this only hides the frame-to-frame noise
local REFRESH = 1 -- nodes stream in after the race starts, so the line and roster are re-read until they settle
local NODE_WINDOW = 12
local OTHER_SCALE = 0.75
local START_RADIUS = 20
local ALLY = Color3.fromRGB(70, 160, 255)
local RIVAL = Color3.fromRGB(255, 72, 72)
local NEUTRAL = Color3.fromRGB(255, 255, 255)
local GOLD = Color3.fromRGB(255, 214, 92)
local BEAT_PRESET = { 1, 2.6 }

local player = Players.LocalPlayer

type Racer = {
	kart: Model,
	marker: GuiObject,
	stroke: UIStroke,
	seamPos: Vector3?, -- where the racer started, which is where the server credits its laps
	seamS: number?, -- seamPos on the current line; re-derived whenever the line is re-read
	nodeIdx: number,
	lastRel: number?,
	side: any,
	mult: number, -- the server's outnumbered lap credit (Match.teamMultiplier), off the kart count
	laps: number?, -- laps done as drawn: counted at the local crossing, corrected to the server's mid-lap
	disp: number?, -- the drawn lap fraction; below 0 while it glides the last stretch into the flag after a crossing
	shownX: number?,
}

local bar: GuiObject? = nil
local template: GuiObject? = nil
local distanceLabel: TextLabel? = nil
local flag: GuiObject? = nil
local group: GuiObject? = nil
local innerStroke: UIStroke? = nil
local innerBase = NEUTRAL
local shownFill: number? = nil
local lastFrame = os.clock()
local finishX = 1 -- the flag's authored left edge, in the bar's scale; the fill and markers end there

local racing = false
local path: RoadPath.Path? = nil
local pathFrom: Instance? = nil
local cum: { number } = {} -- cum[i] = studs along the line from node 1 to node i; cum[n + 1] closes the loop
local lapLength = 0
local refreshedAt = -math.huge
local racers: { [number]: Racer } = {}
local subjectId: number? = nil
local shownMetres: number? = nil
local sideGoal: number? = nil
local sideCount: { [any]: number } = {}
local sideRun: { [any]: number } = {}

local function myGameLogic(): Instance?
	local arena = MatchLayer.arenaFor(MatchLayer.viewLayer(player))
	local gl = arena and arena:FindFirstChild("GameLogic")
	if gl then
		return gl
	end
	local current = Workspace:FindFirstChild("CurrentMap")
	return current and current:FindFirstChild("GameLogic", true)
end

local function loadPath()
	local gl = myGameLogic()
	local fresh = RoadPath.read(gl)
	if gl == pathFrom and fresh and path and #fresh.positions == #path.positions then
		return
	end
	pathFrom = gl
	path = fresh
	-- Node indices shift with the streamed set, so every seam is re-read against the new line.
	for _, r in racers do
		r.nodeIdx = 0
		r.seamS = nil
	end
	table.clear(cum)
	lapLength = 0
	if not fresh then
		return
	end
	local positions = fresh.positions
	local n = #positions
	cum[1] = 0
	for i = 1, n do
		local nextPos = if i < n then positions[i + 1] elseif fresh.loop then positions[1] else positions[i]
		local d = nextPos - positions[i]
		cum[i + 1] = cum[i] + math.sqrt(d.X * d.X + d.Z * d.Z)
	end
	lapLength = cum[n + 1]
end

local function studsAt(p: number): number
	local i = math.floor(p)
	if i >= #cum then
		return cum[#cum]
	end
	return cum[i] + (p - i) * (cum[i + 1] - cum[i])
end

-- progress() only projects onto the segment AHEAD of the tracked node, and a kart tracks the next node
-- before it reaches it, so that stretch read as a stall then a jump; the segment behind covers it.
local function along(p: RoadPath.Path, pos: Vector3, idx: number): number
	local at = RoadPath.progress(p, pos, idx)
	local prevIdx = if idx > 1 then idx - 1 elseif p.loop then #p.positions else nil
	if at > idx or not prevIdx then
		return studsAt(at)
	end
	return studsAt(RoadPath.progress(p, pos, prevIdx))
end

local function style(uid: number, r: Racer, subjectTeam: any)
	local tpl = template :: GuiObject
	local isSubject = uid == subjectId
	local team = r.kart:GetAttribute("TeamId")
	local teamMatch = typeof(team) == "string" and team ~= "" and team ~= "FFA"
	r.stroke.Color = if not teamMatch then NEUTRAL elseif team == subjectTeam then ALLY else RIVAL
	local scale = if isSubject then 1 else OTHER_SCALE
	r.marker.Size = UDim2.new(tpl.Size.X.Scale * scale, tpl.Size.X.Offset * scale, tpl.Size.Y.Scale * scale, tpl.Size.Y.Offset * scale)
	r.marker.ZIndex = if isSubject then tpl.ZIndex + 1 else tpl.ZIndex
end

local function dropRacer(uid: number)
	local r = racers[uid]
	if r then
		r.marker:Destroy()
		racers[uid] = nil
	end
end

local function clearRacers()
	for uid in racers do
		dropRacer(uid)
	end
end

local function addRacer(uid: number, kart: Model): Racer
	local tpl = template :: GuiObject
	local marker = tpl:Clone()
	marker.Name = `Racer_{uid}`
	marker.Visible = false -- shown on its first real sample, so nobody flashes at the start line
	local stroke = marker:FindFirstChildOfClass("UIStroke")
	if not stroke then
		local made = Instance.new("UIStroke")
		made.Thickness = 2
		made.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		made.Parent = marker
		stroke = made
	end
	local avatarId = DisplayName.avatarIdFor(kart)
	if marker:IsA("ImageLabel") then
		marker.Image = if avatarId > 0 then `rbxthumb://type=AvatarHeadShot&id={avatarId}&w=150&h=150` else ""
	end
	marker.Parent = tpl.Parent
	local r: Racer = { kart = kart, marker = marker, stroke = stroke :: UIStroke, nodeIdx = 0, mult = 1 }
	racers[uid] = r
	return r
end

local function refreshRoster()
	local folder = MatchScene.kartsFolder(MatchLayer.perceivedLayer(player))
	local seen: { [number]: boolean } = {}
	if folder then
		for _, kart in folder:GetChildren() do
			local uid = if kart:IsA("Model") then kart:GetAttribute("OwnerUserId") else nil
			if typeof(uid) == "number" then
				seen[uid] = true
				local r = racers[uid]
				if r and r.kart ~= kart then
					dropRacer(uid) -- a respawned kart is a new model with its own LapStart
					r = nil
				end
				if not r then
					addRacer(uid, kart)
				end
			end
		end
	end
	for uid in racers do
		if not seen[uid] then
			dropRacer(uid)
		end
	end
	local subject = subjectId and racers[subjectId]
	local subjectTeam = subject and subject.kart:GetAttribute("TeamId")
	table.clear(sideCount)
	for uid, r in racers do
		style(uid, r, subjectTeam)
		r.side = r.kart:GetAttribute("SideId") or uid
		sideCount[r.side] = (sideCount[r.side] or 0) + 1
	end
	for _, r in racers do
		local biggest = 0
		for side, n in sideCount do
			if side ~= r.side then
				biggest = math.max(biggest, n)
			end
		end
		r.mult = math.max(1, biggest / sideCount[r.side])
	end
	local goal = subject and subject.kart:GetAttribute("SideLapGoal")
	sideGoal = if typeof(goal) == "number" and goal > 0 then goal else nil
end

local function paintSubject(fill: number, metresLeft: number)
	if bar and fill ~= shownFill then
		shownFill = fill
		bar.Size = UDim2.new(fill, 0, bar.Size.Y.Scale, bar.Size.Y.Offset)
	end
	local metres = math.max(0, math.round(metresLeft / STUDS_PER_METRE))
	if distanceLabel and metres ~= shownMetres then
		shownMetres = metres
		distanceLabel.Text = `{metres}m`
	end
end

local function horizontalGap(a: Vector3, b: Vector3): number
	local dx, dz = a.X - b.X, a.Z - b.Z
	return math.sqrt(dx * dx + dz * dz)
end

local function lapBeat(r: Racer, isSubject: boolean)
	UIAnim.punch(r.marker, if isSubject then 1.35 else 1.15)
	if not isSubject then
		return
	end
	if flag then
		UIAnim.punch(flag, 1.4)
	end
	if distanceLabel then
		UIAnim.punch(distanceLabel, 1.2)
	end
	if group then
		UIAnim.flash(group, GOLD)
	end
	if innerStroke then
		innerStroke.Color = GOLD
		UIAnim.springTo(innerStroke, { Color = innerBase }, BEAT_PRESET)
	end
end

-- The racer's fraction of the current lap, the studs left to the line, and whether it just crossed it.
local function sample(p: RoadPath.Path, r: Racer): (number, number, boolean)
	local pose = KartPoseCache.get(r.kart)
	-- The cache before the pivot: a bot's model is parked far off-map; only its client pose is real.
	local pos = if pose then pose.pos else r.kart:GetPivot().Position
	if not r.seamPos then
		local stamped = r.kart:GetAttribute("LapStart")
		-- Unstamped only on a map the server tracks without nodes; the first sample is the best guess.
		r.seamPos = if typeof(stamped) == "Vector3" then stamped else pos
	end
	local seam = r.seamS
	if not seam then
		local at = r.seamPos :: Vector3
		seam = studsAt(RoadPath.progress(p, at, RoadPath.nearestIndex(p, at)))
		r.seamS = seam
	end
	r.nodeIdx = RoadPath.track(p, pos, r.nodeIdx, NODE_WINDOW)
	local s = along(p, pos, r.nodeIdx)
	local rel, span
	local crossed = false
	if p.loop then
		rel, span = (s - seam) % lapLength, lapLength
		-- Rolling back over the start line is not a lap nearly done.
		local prev = r.lastRel
		if prev == nil and horizontalGap(pos, r.seamPos :: Vector3) < START_RADIUS then
			prev = 0 -- first look at a kart still on its grid slot: a hair behind it is not a lap done
		end
		if prev and prev < span * 0.25 and rel > span * 0.75 then
			rel = 0
		else
			crossed = prev ~= nil and prev > span * 0.75 and rel < span * 0.25
			r.lastRel = rel
		end
	else
		span = math.max(lapLength - seam, 1)
		rel = math.clamp(s - seam, 0, span)
	end
	return rel / span, span - rel, crossed
end

local function wholeRace(p: RoadPath.Path, goal: number, ease: number)
	table.clear(sideRun)
	for id, r in racers do
		if not r.kart.Parent then
			continue
		end
		local frac, _, crossed = sample(p, r)
		local server = tonumber(r.kart:GetAttribute("Lap")) or 0
		local laps = r.laps or server
		if crossed then
			laps += 1
			lapBeat(r, id == subjectId)
		elseif laps ~= server and frac > 0.25 and frac < 0.75 then
			laps = server -- clear of the line the server's count is the truth (a cut, a missed crossing)
		end
		r.laps = laps
		sideRun[r.side] = (sideRun[r.side] or 0) + (laps + frac) * r.mult
	end
	for id, r in racers do
		local run = sideRun[r.side]
		if not run then
			continue
		end
		local target = math.min(run / goal, 1)
		local disp = r.disp or target
		disp += (target - disp) * ease
		if math.abs(target - disp) < 1e-4 then
			disp = target
		end
		r.disp = disp
		local x = disp * finishX
		if r.shownX == nil or math.abs(x - r.shownX) > 1e-4 then
			r.shownX = x
			r.marker.Position = UDim2.new(x, 0, r.marker.Position.Y.Scale, r.marker.Position.Y.Offset)
		end
		if not r.marker.Visible then
			r.marker.Visible = true
		end
		if id == subjectId then
			paintSubject(x, math.max(0, goal - run) / r.mult * lapLength)
		end
	end
end

local function tick()
	local now = os.clock()
	local ease = 1 - math.exp(-FOLLOW * math.min(now - lastFrame, 0.1))
	lastFrame = now
	local uid = MatchLayer.spectatedOwner(player) or player.UserId
	if uid ~= subjectId then
		subjectId = uid
		shownMetres = nil
		paintSubject(0, 0)
		refreshedAt = -math.huge -- a spectate hop can land on another match's map
	end
	if os.clock() - refreshedAt >= REFRESH then
		refreshedAt = os.clock()
		loadPath()
		refreshRoster()
	end
	local p = path
	if not (p and lapLength > 0) then
		return
	end
	if sideGoal and p.loop then
		wholeRace(p, sideGoal, ease)
		return
	end
	for id, r in racers do
		if not r.kart.Parent then
			continue
		end
		local frac, left, crossed = sample(p, r)
		local disp = r.disp
		if disp == nil then
			disp = frac
		elseif crossed then
			disp -= 1 -- finish the glide into the flag, then wrap, rather than sweeping back across the bar
		end
		local before = disp
		disp += (frac - disp) * ease
		if math.abs(frac - disp) < 1e-4 then
			disp = frac
		end
		r.disp = disp
		if before < 0 and disp >= 0 then
			lapBeat(r, id == subjectId)
		end
		local x = (if disp < 0 then disp + 1 else disp) * finishX
		if r.shownX == nil or math.abs(x - r.shownX) > 1e-4 then
			r.shownX = x
			r.marker.Position = UDim2.new(x, 0, r.marker.Position.Y.Scale, r.marker.Position.Y.Offset)
		end
		if not r.marker.Visible then
			r.marker.Visible = true
		end
		if id == subjectId then
			paintSubject(x, left)
		end
	end
end

function TrackProgress.onPhase(phase: string?)
	local nowRacing = phase == Enums.Phase.Racing
	if nowRacing ~= racing then
		-- New karts, new seams: every marker is rebuilt off the next roster read.
		clearRacers()
		path, pathFrom = nil, nil
		refreshedAt = -math.huge
		shownMetres = nil
		paintSubject(0, 0)
	end
	racing = nowRacing
end

function TrackProgress.bind(hud: Instance?)
	local root = hud and hud:FindFirstChild("SpeedBar")
	if not root then
		return
	end
	group = root:FindFirstChild("CanvasGroup") :: GuiObject?
	bar = group and group:FindFirstChild("Bar") :: GuiObject?
	innerStroke = bar and bar:FindFirstChild("Inner") :: UIStroke?
	innerBase = if innerStroke then innerStroke.Color else NEUTRAL
	distanceLabel = root:FindFirstChild("Timer") :: TextLabel?
	flag = root:FindFirstChild("Icon") :: GuiObject?
	finishX = if flag then flag.Position.X.Scale else 1
	-- The authored Avatar is the template every racer's marker is cloned from; it never shows itself.
	template = root:FindFirstChild("Avatar") :: GuiObject?
	if template then
		template.Visible = false
	end
	paintSubject(0, 0)
end

function TrackProgress.start()
	Loop.every(0, tick, {
		active = function()
			-- A spectator gets none of the match's phase remotes, so watching is its own gate.
			return template ~= nil and ((racing and PlayerState.isMatch()) or PlayerState.get() == PlayerState.Zone.Spectate)
		end,
	})
end

return TrackProgress
