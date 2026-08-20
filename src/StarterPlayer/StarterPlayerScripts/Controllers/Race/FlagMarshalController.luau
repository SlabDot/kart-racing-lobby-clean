--@title: FlagMarshalController
--[[@description:
	Draws the start-line flag marshal. The server (Round/Race/FlagMarshal) publishes four timestamps
	on the rig — walk / raise / up / go — and tags it; everything you actually see is built here: the
	walk from Spawn to Center, the feet-on-ground pose, and the clips on his own Animator. Playing
	them from a client keeps them local, so the rig's CFrame never crosses the wire.

	The state is a pure function of the current server time, so a spectator who streams the rig in
	halfway through joins the show already in progress instead of missing it.
]]

local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")

local TAG = "FlagMarshalRig"
local ATTR_WALK, ATTR_RAISE, ATTR_UP, ATTR_GO = "MarshalWalkAt", "MarshalRaiseAt", "MarshalUpAt", "MarshalGoAt"

-- One clip per state on the guy's Humanoid.Animator:
-- NormalFlagIdle / FlagDudeWalking / StartFlag_Wip / FlagStayUpIdle / FlagUp.
local CLIPS = {
	Idle = 76287630911811,
	Walk = 102532501847011,
	Raise = 88113722059009,
	Held = 82557130661930,
	Wave = 140437559812652,
}

-- Layered so each stage cleanly overrides the last as it crossfades in (Idle < Walk < Raise < Held
-- < Wave), instead of same-priority clips fighting on weight — that fight is what made transitions pop.
local PRIORITY: { [string]: Enum.AnimationPriority } = {
	Idle = Enum.AnimationPriority.Idle,
	Walk = Enum.AnimationPriority.Movement,
	Raise = Enum.AnimationPriority.Action,
	Held = Enum.AnimationPriority.Action2,
	Wave = Enum.AnimationPriority.Action3,
}

local BLEND = 0.35 -- one consistent crossfade time for every transition (both the out-fade and in-fade)
local WALK_TIME = 2.2 -- Spawn → Center travel; the server schedules the walk out to match
local WAVE_TO_LEAVE = 0.8 -- fallback wave duration when the clip length can't be read
local WAVE_SPEED = 1.4 -- the authored wave winds up too slowly to read as a start signal
local PARK_DOWN = Vector3.new(0, -500, 0) -- where a parked (hidden) rig sits

-- Studs from the rig's pivot down to the soles, so we drop his FEET onto a marker rather than his
-- pivot (which left him floating). Measured off the foot parts, NOT the bounding box — the flag
-- hangs below his feet, so a bbox measure would lift him too high. Rig-scale agnostic.
local FOOT_PARTS = { "LeftFoot", "RightFoot", "LeftLowerLeg", "RightLowerLeg" }
local function footLift(rig: Model): number
	local pivotY = rig:GetPivot().Position.Y
	local lowest = math.huge
	for _, name in FOOT_PARTS do
		local p = rig:FindFirstChild(name)
		if p and p:IsA("BasePart") then
			lowest = math.min(lowest, p.Position.Y - p.Size.Y * 0.5)
		end
	end
	if lowest == math.huge then
		local cf, size = rig:GetBoundingBox()
		lowest = cf.Position.Y - size.Y * 0.5
	end
	return pivotY - lowest
end

-- NO RespectCanCollide. The track a kart drives on is NOT necessarily collidable — Underwater is 509
-- non-collide parts to 99 collidable, and its road and start line are both CanCollide = false, so
-- respecting it drops the ray through the road onto the seabed and buries him 230 studs down.
local GROUND_RAY = 400
-- How far the ray may move him off the authored marker. The marker is the designer's intent and the
-- ray is only a refinement, so a hole under the start line parks him at the marker instead of in the
-- void. Measured worst legitimate correction is ~5 studs (Studs).
local GROUND_SNAP_MAX = 20
local function groundY(pos: Vector3, rig: Model): number
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { rig }
	params.IgnoreWater = true
	local origin = pos + Vector3.new(0, GROUND_RAY * 0.25, 0)
	local hit = workspace:Raycast(origin, Vector3.new(0, -GROUND_RAY, 0), params)
	if not hit or math.abs(hit.Position.Y - pos.Y) > GROUND_SNAP_MAX then
		return pos.Y
	end
	return hit.Position.Y
end

-- A standing pose whose FEET sit at ground `pos`, yaw-facing `lookAt` (feet stay planted — only yaw,
-- never pitch/roll). The foot offset is re-measured live: the walk cycle moves his legs, so a cached
-- idle offset would leave him hovering.
local function ground(rig: Model, pos: Vector3, lookAt: Vector3): CFrame
	local from = Vector3.new(pos.X, groundY(pos, rig), pos.Z) + Vector3.new(0, footLift(rig), 0)
	local to = Vector3.new(lookAt.X, from.Y, lookAt.Z)
	if (to - from).Magnitude < 0.05 then
		return CFrame.new(from)
	end
	return CFrame.lookAt(from, to)
end

type Show = {
	rig: Model,
	spawnPos: Vector3,
	centerPos: Vector3,
	centerFace: Vector3,
	tracks: { [string]: AnimationTrack },
	playing: string?,
	parked: boolean,
	conn: RBXScriptConnection?,
}

local shows: { [Model]: Show } = {}
local pending: { [Model]: boolean } = {}
local stepConn: RBXScriptConnection? = nil

-- The rig is a Model under StreamingEnabled, so it can reach us before its Humanoid and before the
-- markers it walks between. Give those a few seconds to arrive rather than dropping the show.
local PARTS_WAIT = 6

local function loadTracks(rig: Model): { [string]: AnimationTrack }
	local hum = rig:FindFirstChildOfClass("Humanoid")
	if not hum then
		return {}
	end
	local animator = hum:FindFirstChildOfClass("Animator")
	if not animator then
		animator = Instance.new("Animator")
		animator.Parent = hum
	end
	local out = {}
	for name, id in CLIPS do
		local a = Instance.new("Animation")
		a.AnimationId = "rbxassetid://" .. tostring(id)
		local ok, tr = pcall(function()
			return (animator :: Animator):LoadAnimation(a)
		end)
		if ok and tr then
			tr.Priority = PRIORITY[name] or Enum.AnimationPriority.Core
			out[name] = tr
		end
	end
	return out
end

-- `at` seeds a one-shot that is already part-way through, for a client that arrived mid-clip.
local function setClip(show: Show, name: string?, looped: boolean?, at: number?)
	if show.playing == name then
		return
	end
	show.playing = name
	for other, tr in show.tracks do
		if other ~= name and tr.IsPlaying then
			tr:Stop(BLEND)
		end
	end
	local tr = name and show.tracks[name]
	if not tr then
		return
	end
	tr.Looped = looped == true
	if not tr.IsPlaying then
		tr:Play(BLEND)
	end
	if name == "Wave" then
		tr:AdjustSpeed(WAVE_SPEED)
	end
	if at and at > 0 and tr.Length > 0 then
		tr.TimePosition = math.min(at, tr.Length)
	end
end

local function waveDuration(show: Show): number
	local tr = show.tracks.Wave
	local len = if tr then tr.Length / WAVE_SPEED else 0
	return math.max(WAVE_TO_LEAVE, if len > 0 then len else WAVE_TO_LEAVE)
end

local function stepShow(show: Show, now: number)
	local rig = show.rig
	local walkAt = rig:GetAttribute(ATTR_WALK)
	local raiseAt = rig:GetAttribute(ATTR_RAISE)
	local upAt = rig:GetAttribute(ATTR_UP)
	if typeof(walkAt) ~= "number" or typeof(raiseAt) ~= "number" or typeof(upAt) ~= "number" then
		return
	end
	local goAt = rig:GetAttribute(ATTR_GO)
	goAt = if typeof(goAt) == "number" then goAt else nil

	if goAt then
		local waveEnd = goAt + waveDuration(show)
		if now < waveEnd then
			setClip(show, "Wave", false, now - goAt)
			rig:PivotTo(ground(rig, show.centerPos, show.centerFace))
		elseif now < waveEnd + WALK_TIME then
			setClip(show, "Walk", true)
			local a = (now - waveEnd) / WALK_TIME
			rig:PivotTo(ground(rig, show.centerPos:Lerp(show.spawnPos, a), show.spawnPos))
		elseif not show.parked then
			-- Tuck him away for the rest of the race. Latched: past here the show costs nothing.
			show.parked = true
			setClip(show, nil)
			rig:PivotTo(ground(rig, show.spawnPos, show.centerPos) + PARK_DOWN)
		end
		return
	end

	if now < walkAt then
		setClip(show, "Idle", true)
		rig:PivotTo(ground(rig, show.spawnPos, show.centerPos))
	elseif now < raiseAt then
		setClip(show, "Walk", true)
		-- Off the two stamps, not off WALK_TIME: the server owns how long the walk out lasts and the
		-- flag has to be up on ITS schedule, whatever this build thinks the travel time is.
		local a = (now - walkAt) / math.max(raiseAt - walkAt, 1e-3)
		rig:PivotTo(ground(rig, show.spawnPos:Lerp(show.centerPos, a), show.centerPos))
	else
		-- Settled on the line, facing the grid: raise, then the looped hold blends in one BLEND before
		-- the raise releases so the flag never dips between the two clips.
		setClip(show, if now < upAt then "Raise" else "Held", now >= upAt, now - raiseAt)
		rig:PivotTo(ground(rig, show.centerPos, show.centerFace))
	end
end

local untrack: (rig: Model) -> ()

local function step()
	local now = workspace:GetServerTimeNow()
	for rig, show in shows do
		if not rig.Parent then
			untrack(rig) -- streamed out; the tag re-adds him if he comes back
		elseif not show.parked then
			stepShow(show, now)
		end
	end
	if next(shows) == nil and stepConn then
		stepConn:Disconnect()
		stepConn = nil
	end
end

function untrack(rig: Model)
	pending[rig] = nil
	local show = shows[rig]
	if not show then
		return
	end
	shows[rig] = nil
	if show.conn then
		show.conn:Disconnect()
	end
	for _, tr in show.tracks do
		tr:Stop(BLEND)
	end
end

local function build(rig: Model): Show?
	local folder = rig.Parent
	local spawnPart = folder and folder:FindFirstChild("Spawn")
	local centerPart = folder and folder:FindFirstChild("Center")
	if not (spawnPart and spawnPart:IsA("BasePart") and centerPart and centerPart:IsA("BasePart")) then
		return nil
	end
	if not rig:FindFirstChildOfClass("Humanoid") then
		return nil
	end
	local show: Show = {
		rig = rig,
		spawnPos = (spawnPart :: BasePart).Position,
		centerPos = (centerPart :: BasePart).Position,
		-- Where he looks once he is on the line: the Center marker's own facing.
		centerFace = (centerPart :: BasePart).Position + (centerPart :: BasePart).CFrame.LookVector * 10,
		tracks = loadTracks(rig),
		playing = nil,
		parked = false,
		conn = nil,
	}
	-- An EXCLUSIVE arena reuses one authored rig race after race, so the tag it was discovered by is
	-- already on when the next start sequence begins — a fresh walk time is the only signal that
	-- there is a new show to run.
	show.conn = rig:GetAttributeChangedSignal(ATTR_WALK):Connect(function()
		show.parked = false
		show.playing = nil
	end)
	return show
end

local function track(rig: Model)
	if shows[rig] or pending[rig] or not rig:IsA("Model") then
		return
	end
	pending[rig] = true
	task.spawn(function()
		local deadline = os.clock() + PARTS_WAIT
		while pending[rig] and rig.Parent and os.clock() < deadline do
			local show = build(rig)
			if show then
				pending[rig] = nil
				shows[rig] = show
				if not stepConn then
					stepConn = RunService.Heartbeat:Connect(step)
				end
				return
			end
			task.wait(0.1)
		end
		pending[rig] = nil
	end)
end

local FlagMarshalController = {}

function FlagMarshalController:Init() end

function FlagMarshalController:Start()
	for _, rig in CollectionService:GetTagged(TAG) do
		track(rig)
	end
	CollectionService:GetInstanceAddedSignal(TAG):Connect(track)
	CollectionService:GetInstanceRemovedSignal(TAG):Connect(untrack)
end

return FlagMarshalController
