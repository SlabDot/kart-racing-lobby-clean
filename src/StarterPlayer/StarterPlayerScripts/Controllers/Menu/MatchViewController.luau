--@title: MatchViewController
--[[@description:
	Replaces the flat match-flow backdrop with a live, blurred world behind the map vote and the
	kart/ability picker. Driven by the RoundPhase remote:
	  Voting    -> a slow drift looking up at the sky.
	  Selection -> the map's start grid, framed from behind/above looking down the track. The map is
	               loaded at Selection now, and the server sends the pose in data.cameraCFrame, so you
	               pick your loadout over the track you're about to race.
	Any other phase restores the camera and clears the blur.

	The dark tint over this world is the shared MatchBackdrop (a scrim, not opaque); the blur is the
	shared CustomBlur via the Blur module (refcounted, so it co-exists with the shop/menu blurs). The
	camera is saved/restored through CameraKit, so whatever the lobby was using comes back untouched.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local Enums = require(Shared:WaitForChild("Enums"))
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))
local MapReady = require(Shared:WaitForChild("MapReady"))
local Log = require(Shared:WaitForChild("Log"))

local Scripts = script.Parent.Parent:WaitForChild("Shared")
local CameraKit = require(Scripts:WaitForChild("CameraKit"))
local Blur = require(Scripts:WaitForChild("Blur"))
local BootGate = require(Scripts:WaitForChild("BootGate"))
local Transitions = require(Scripts:WaitForChild("Transitions"))

local MatchViewController = {}

local CAM_OWNER = "MatchView"
local HOLD_ATTR = "MatchCameraHold"

local player = Players.LocalPlayer
-- Tells the kart chase camera (KartCamera) to stand down while this view owns the camera, so a kart
-- spawned early (now on the grid from Selection) doesn't fight the cinematic. A LEASE, not a latch:
-- onFrame drops it the frame we stop driving the view, because the exit paths that used to own the
-- clearing all bail on `active` and any one of them missing it parked the chase cam mid-race.
local holding = false
local function setHold(on: boolean)
	if holding == on then
		return
	end
	holding = on
	player:SetAttribute(HOLD_ATTR, on or nil)
end

-- Flip to true to trace the map-view flow (phase transitions, camera handoff).
local DEBUG = false
local function dbg(...)
	if DEBUG then
		Log.print("[MatchView]", ...)
	end
end

local BLUR_SIZE = 20
-- Higher = the camera snaps to its target faster (frame-rate independent easing constant).
local SMOOTH_K = 3.5

-- Sky drift: eye lifted far above the lobby camera (well clear of any roof), tilted gently up.
local SKY_LIFT = 500
local SKY_RISE = 1.1 -- look-target vertical vs. horizontal (≈47° up); bigger = steeper into the sky
local SKY_YAW_RATE = 0.05 -- rad/s

-- The server loads the voted map right before Selection, but its geometry replicates to us over
-- the next beat. Hold the sky view until the map has streamed in, then swing onto the grid. Give
-- up (stay on sky) after this long so a stalled stream can't strand the camera on nothing.
local MAP_STREAM_TIMEOUT = 10

-- HOW LONG THE VOTE VIEW MAY STAND ON ITS OWN. This camera is the one hold with no way out of its own:
-- every other phase either hands the view to the kart or restores it, so a Selection that never arrives
-- leaves the player on a blurred sky drift with no UI on it at all -- the vote grid released itself on
-- its own fallback seconds after the winner, and nothing else is coming. Seen live: five minutes of it,
-- ending only when the NEXT match's ballot opened.
-- The window is generous because a healthy match can be slow here: the server loads the arena and then
-- waits on every member's client (Match's DRESS_WAIT, 25s) before it sends Selection.
local VOTE_VIEW_LIMIT = 60
-- Ask before giving up: the server replays the live phase to anyone still in a match, which repairs a
-- lost packet outright. Anything at all coming back re-arms the watchdog instead of leaving.
local VOTE_VIEW_GRACE = 6

-- Selection: a slow arc around the start grid rather than a frozen frame — the camera drifts from one
-- side of the server's pose to the other over the phase, easing down a little as it goes, so picking a
-- loadout plays over a live broadcast shot. Same arc for every client (it's derived from the server pose
-- + grid centre, not from anything local), so nobody sees a different race start.
local ORBIT_ARC = math.rad(18) -- total sweep, centred on the server's pose
local ORBIT_HIGH, ORBIT_LOW = 1.08, 0.94 -- height multipliers at the two ends of the arc
local ORBIT_FALLBACK_TIME = 20 -- when the phase ships no duration
-- YOUR OWN KART is what Selection actually frames, whenever it has spawned: a slow full circle around
-- it, close in and slightly above. You are picking YOUR loadout, so the thing on screen should be the
-- kart the loadout goes on -- the wide grid shot spent the phase looking at other people's karts (and
-- at whoever happened to be parked in front of yours), which is not a decision you can make anything
-- from. The two orbits below are the fallbacks, in order: the grid arc, then a sway in place.
local OWN_RADIUS = 21
local OWN_HEIGHT = 7.5
local OWN_YAW_RATE = math.rad(13) -- a lap of the kart in ~28s: it must read as drifting, not spinning
local OWN_AIM_LIFT = 2.5 -- aim at the driver's head height, not at the floor pan

-- Fallback when there's no grid centre to arc around: the old gentle sway in place.
local SWAY_DEG = 4
local SWAY_RATE = 0.5
-- The race is about to start behind this; sharpen into it instead of snapping clear.
local BLUR_FADE_OUT = 1

local active = false
local startedAt = 0
local modeAt = 0 -- when the CURRENT mode began; the grid arc is timed off this, not off startedAt
local mode: string? = nil -- "sky" | "spawn"
local anchor: CFrame? = nil
local skyBase: Vector3? = nil
type Orbit = { centre: Vector3, radius: number, height: number, yaw: number, past: number, dur: number }
local orbit: Orbit? = nil
-- Where the own-kart circle started, so it picks up from the camera's current angle instead of
-- snapping to a fixed side. nil = not started (or the kart went away).
local ownYaw: number? = nil
-- Bumped on every phase event so a pending "wait for the map, then swing onto it" task from a
-- stale Selection cancels itself instead of yanking the camera during the next phase.
local selectionToken = 0
-- The phase we're already servicing. RoundPhase is delivered twice (live broadcast + a re-sync
-- reply that several controllers request), and re-handling the same phase would swing the camera
-- sky→map a second time. Only a genuine phase CHANGE re-runs the flow.
local handledPhase: string? = nil
-- When a RoundPhase last LANDED, duplicates included. A replayed phase is not a change, but it is
-- proof the match is still talking to us, which is what the vote-view watchdog below asks.
local lastPhaseAt = 0

local function camera(): Camera?
	return Workspace.CurrentCamera
end

local function captureSkyBase()
	if skyBase then
		return
	end
	local c = camera()
	local pos = if c then c.CFrame.Position else Vector3.new(0, 20, 0)
	skyBase = pos + Vector3.new(0, SKY_LIFT, 0)
end

local function skyDesired(t: number): CFrame
	local base = skyBase :: Vector3
	local yaw = t * SKY_YAW_RATE
	return CFrame.lookAt(base, base + Vector3.new(math.sin(yaw), SKY_RISE, math.cos(yaw)))
end

-- Rebuild the server's grid shot as an arc: radius/height/aim are MEASURED off the pose rather than
-- re-stated here, so GridCamera stays the one place that decides how the grid is framed.
local function makeOrbit(pose: CFrame, centre: Vector3, dur: number): Orbit?
	local eye = pose.Position
	local flat = Vector3.new(eye.X - centre.X, 0, eye.Z - centre.Z)
	if flat.Magnitude < 1 then
		return nil -- the pose sits on top of the grid; nothing to arc around
	end
	local dir = flat.Unit
	-- How far PAST the grid centre the server's shot aims (it tilts the framing down onto the karts):
	-- where the pose's look ray crosses the grid's ground plane.
	local past = 0
	local look = pose.LookVector
	if look.Y < -1e-3 then
		local aim = eye + look * ((centre.Y - eye.Y) / look.Y)
		past = math.clamp(Vector3.new(aim.X - centre.X, 0, aim.Z - centre.Z):Dot(-dir), 0, flat.Magnitude * 0.5)
	end
	return {
		centre = centre,
		radius = flat.Magnitude,
		height = eye.Y - centre.Y,
		yaw = math.atan2(dir.X, dir.Z),
		past = past,
		dur = math.max(dur, 1),
	}
end

local function orbitDesired(t: number): CFrame
	local o = orbit :: Orbit
	local a = math.clamp(t / o.dur, 0, 1)
	local e = a * a * (3 - 2 * a) -- ease both ends: the drift starts and settles, never lurches
	local yaw = o.yaw + (e - 0.5) * ORBIT_ARC
	local dir = Vector3.new(math.sin(yaw), 0, math.cos(yaw))
	local height = o.height * (ORBIT_HIGH + (ORBIT_LOW - ORBIT_HIGH) * e)
	local eye = o.centre + dir * o.radius + Vector3.new(0, height, 0)
	return CFrame.lookAt(eye, o.centre - dir * o.past)
end

-- The kart is spawned on the grid at Selection, but not necessarily by the frame this view opens, so
-- it is looked up every frame rather than captured: it simply takes over from the grid arc the moment
-- it exists.
local function ownKartPivot(): CFrame?
	local kart = MatchScene.findByOwner(player.UserId)
	return if kart and kart.Parent then kart:GetPivot() else nil
end

local function ownDesired(t: number, pivot: CFrame): CFrame
	local centre = pivot.Position + Vector3.new(0, OWN_AIM_LIFT, 0)
	-- Starts from wherever the camera already was, so picking the kart up out of the grid shot is a
	-- continuation of that drift rather than a swing to a fixed side of the kart.
	if not ownYaw then
		local c = camera()
		local flat = if c then Vector3.new(c.CFrame.Position.X - centre.X, 0, c.CFrame.Position.Z - centre.Z) else Vector3.zero
		-- Minus the elapsed sweep, or a kart that spawns ten seconds in starts its orbit ten seconds
		-- around from where the camera is standing.
		ownYaw = (if flat.Magnitude > 1 then math.atan2(flat.X, flat.Z) else 0) - t * OWN_YAW_RATE
	end
	local yaw = (ownYaw :: number) + t * OWN_YAW_RATE
	local dir = Vector3.new(math.sin(yaw), 0, math.cos(yaw))
	return CFrame.lookAt(centre + dir * OWN_RADIUS + Vector3.new(0, OWN_HEIGHT, 0), centre)
end

local function spawnDesired(t: number): CFrame
	local pivot = ownKartPivot()
	if pivot then
		return ownDesired(t, pivot)
	end
	ownYaw = nil -- the kart went away; the next one re-enters from wherever the camera is then
	if orbit then
		return orbitDesired(t)
	end
	return (anchor :: CFrame) * CFrame.Angles(0, math.rad(SWAY_DEG) * math.sin(t * SWAY_RATE), 0)
end

-- A Highlight rim is drawn after the post-process pass, so it stays razor sharp over a blurred world:
-- every kart on the grid ends up wearing a hard outline on a soft image. They are muted for the length
-- of this view and put back exactly as they were at the handoff into the race.
local hlStash: { [Highlight]: boolean } = (setmetatable({}, { __mode = "k" }) :: any)
local hlConns: { [Model]: RBXScriptConnection } = {}
local hlStop: (() -> ())? = nil

local function muteHighlight(h: Highlight)
	if hlStash[h] == nil then
		hlStash[h] = h.Enabled
	end
	h.Enabled = false
end

local function muteKart(kart: Model)
	for _, d in kart:GetDescendants() do
		if d:IsA("Highlight") then
			muteHighlight(d)
		end
	end
	if not hlConns[kart] then
		hlConns[kart] = kart.DescendantAdded:Connect(function(d)
			if d:IsA("Highlight") then
				muteHighlight(d)
			end
		end)
	end
end

local function unwatchKart(kart: Model)
	local c = hlConns[kart]
	if c then
		c:Disconnect()
		hlConns[kart] = nil
	end
end

local function setHighlightsMuted(muted: boolean)
	if muted then
		if not hlStop then
			hlStop = MatchScene.observeKarts(muteKart, unwatchKart)
		end
		return
	end
	if hlStop then
		hlStop()
		hlStop = nil
	end
	for kart in hlConns do
		unwatchKart(kart)
	end
	for h, was in hlStash do
		if h.Parent then
			h.Enabled = was
		end
	end
	table.clear(hlStash)
end

local function enter(nextMode: string, nextAnchor: CFrame?, centre: Vector3?, dur: number?)
	if not active then
		-- Global, not Match: this controller is lobby-resident and always unclaims itself, so it must
		-- not be retirable — a Lobby transition landing mid-vote would park its camera for good.
		CameraKit.claim(CAM_OWNER)
		CameraKit.push()
		Blur.show(BLUR_SIZE)
		setHighlightsMuted(true)
		active = true
		startedAt = os.clock()
	end
	setHold(true)
	if mode ~= nextMode then
		-- The arc is timed from when the grid shot ACTUALLY starts, not from when this view opened: a
		-- selection that waited on the map streaming in would otherwise join its own sweep half-done.
		modeAt = os.clock()
	end
	mode = nextMode
	anchor = nextAnchor
	orbit = if nextMode == "spawn" and nextAnchor and centre
		then makeOrbit(nextAnchor, centre, dur or ORBIT_FALLBACK_TIME)
		else nil
	dbg("enter mode:", nextMode, "anchor:", nextAnchor ~= nil, "orbit:", orbit ~= nil)
	-- Sky is the fallback whenever there's no grid pose to aim at (vote, or a missing anchor).
	if nextMode == "sky" or not nextAnchor then
		captureSkyBase()
	end
end

local function leave()
	if not active then
		return
	end
	active = false
	mode = nil
	anchor = nil
	orbit = nil
	ownYaw = nil
	skyBase = nil
	setHold(false)
	setHighlightsMuted(false)
	Blur.hide()
	CameraKit.pop()
	CameraKit.unclaim(CAM_OWNER)
	-- pop() restores Custom pointed at the Humanoid we pushed on, and a match aborted after Selection
	-- has since destroyed it (PlayerRider.stow) -- a dead subject the watchdog cannot strike on either,
	-- because it needs a Humanoid to compare against. release() waits for the body to come back.
	if not player.Character then
		CameraKit.release()
	end
end

-- Race start: the karts are spawned on the grid and the kart chase camera is taking the view. Drop
-- the selection blur and RELEASE the camera where it is (don't pop back to the lobby — that yanked
-- the view home for a beat before the kart cam engaged). The kart camera owns the camera from here.
local function handoff()
	if not active then
		return
	end
	active = false
	mode = nil
	anchor = nil
	orbit = nil
	ownYaw = nil
	skyBase = nil
	setHold(false)
	-- Ramp it out rather than cutting: the picker is sinking away over the grid at the same moment, and
	-- the world sharpening into the race is the transition.
	Blur.hide(BLUR_FADE_OUT)
	-- The rims come back with the last of the blur, not ahead of it.
	task.delay(BLUR_FADE_OUT, function()
		if not active then
			setHighlightsMuted(false)
		end
	end)
	CameraKit.drop()
	-- The kart camera takes over from here, but on a slow client the kart can be seconds from binding
	-- (identity replication + a Body that's still streaming). Hold the watchdog off long enough to
	-- cover that; if the kart never arrives it still recovers us to the character camera.
	CameraKit.unclaim(CAM_OWNER, 8)
end

-- This player has locked their loadout in. Don't hold the cinematic until the last picker is done —
-- give the view to their own kart, already parked on the grid since Selection started.
function MatchViewController.releaseToKart()
	handoff()
end

local function onFrame(dt: number)
	if not active or not CameraKit.isTop(CAM_OWNER) then
		-- Not drawing the view means the chase camera is not ours to hold off, whichever of the two it
		-- is: parked under another owner, or a claim retired on a return to the lobby while still active.
		setHold(false)
		return
	end
	local c = camera()
	if not c then
		return
	end
	c.CameraType = Enum.CameraType.Scriptable
	local desired: CFrame
	if mode == "spawn" and anchor then
		desired = spawnDesired(os.clock() - modeAt)
	elseif skyBase then
		desired = skyDesired(os.clock() - startedAt)
	else
		return
	end
	c.CFrame = c.CFrame:Lerp(desired, 1 - math.exp(-dt * SMOOTH_K))
end

-- The grid geometry has streamed in around `pos`. Location-agnostic: works for the global CurrentMap
-- and for a per-match arena parked at a far slot offset alike.
--
-- A RAY DOWN, not a sphere. This is polled every 0.15s for up to MAP_STREAM_TIMEOUT and it showed up in
-- the MicroProfiler as an 8.8ms QueryDescendants frame, because a bounds query walks the broadphase for
-- the whole radius and builds a table of everything in it. Measured over 854 parts: uncapped 1.77ms,
-- capped at one part 0.60ms (the cap saves the table, not the traversal), one downward ray 0.003ms.
-- The ray is also the better QUESTION — floor under the grid is what the camera needs, where a sphere
-- would answer yes to a single lamp post.
local function mapReady(pos: Vector3): boolean
	return MapReady.ground(pos)
end

-- The server holds the race start until every client has acked its track (Match.awaitMapLoaded), and
-- this is that ack. It reports on the map's OWN contract — ground under the grid and unbroken road
-- ahead of it (MapReady) — never on a part count that has stopped changing: under a streaming trickle
-- the count plateaus every second or so, which is how a measured race started with 82 of the track's
-- 510 road nodes present and was still filling in at the finish.
local ACK_TIMEOUT = 18 -- inside RoundConfig.MapLoadTimeout, so the server's ceiling still decides
local ACK_POLL = 0.25
-- The grid the running ack task is working on, so a repeat phase event doesn't start a second one and
-- a new match at a REUSED arena slot still gets a fresh ack (cleared on any non-loading phase).
local ackPos: Vector3? = nil

-- Our own arena's GameLogic, else the legacy single map. Re-read per poll: the arena is parented (and
-- streams in) while this is already running.
local function ackGameLogic(): Instance?
	local arena = MatchLayer.arenaFor(MatchLayer.perceivedLayer(player))
	local gl = arena and arena:FindFirstChild("GameLogic")
	if gl then
		return gl
	end
	local current = Workspace:FindFirstChild("CurrentMap")
	return current and current:FindFirstChild("GameLogic", true)
end

local function reportMapLoaded(gridPos: Vector3)
	if ackPos == gridPos then
		return
	end
	ackPos = gridPos
	task.spawn(function()
		local deadline = os.clock() + ACK_TIMEOUT
		local why = "nothing streamed near the grid"
		while os.clock() < deadline do
			if ackPos ~= gridPos then
				return -- the match moved on; this ack is for a grid nobody is waiting on
			end
			local ready, reason = MapReady.check(ackGameLogic(), gridPos)
			why = reason
			if ready then
				dbg("map ack:", reason)
				Network:FireServer("MapLoaded")
				return
			end
			task.wait(ACK_POLL)
		end
		-- Part of the track beats none of it ONCE OUR OWN CEILING IS UP: a client still filling in is
		-- better served by the race starting than by everyone waiting on a stream that is clearly
		-- working. A client with no ground at all stays SILENT — that is the one the server's gate
		-- exists to wait out.
		-- Both halves WARN. Either one means this client is about to race on a track it has not got, and
		-- neither was reportable before: the ack was a debug print, so a player whose map never arrived
		-- produced no line anywhere on either side.
		if MapReady.ground(gridPos) then
			warn(string.format("[MatchView] racing on a partly streamed track after %ds: %s",
				ACK_TIMEOUT, why))
			Network:FireServer("MapLoaded")
		else
			warn(string.format("[MatchView] the track has not streamed at all after %ds (%s) — holding"
				.. " the ack; the round's gate will start without us at RoundConfig.MapLoadTimeout", ACK_TIMEOUT, why))
		end
	end)
end

-- THE ONE RECOVERY. Armed with the vote view and cancelled by the next phase (the token), so a match
-- that runs normally never reaches it.
local function watchVoteView(token: number)
	task.delay(VOTE_VIEW_LIMIT, function()
		if token ~= selectionToken or not active then
			return
		end
		pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)
		task.delay(VOTE_VIEW_GRACE, function()
			if token ~= selectionToken or not active then
				return
			end
			if os.clock() - lastPhaseAt < VOTE_VIEW_GRACE then
				watchVoteView(token) -- answered: still in a match, just a slow one
				return
			end
			warn(`[MatchView] no phase in the {VOTE_VIEW_LIMIT}s since the ballot and no answer to the`
				.. " resync -- restoring the camera and dropping the blur")
			leave()
		end)
	end)
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then
		return
	end
	-- Don't seize the camera under the join loading screen; onRelease re-syncs once it's gone.
	if BootGate.isActive() then
		dbg("phase", payload.phase, "ignored — BootGate still active")
		return
	end
	lastPhaseAt = os.clock()
	local phase = payload.phase
	if phase == handledPhase then
		dbg("phase", phase, "duplicate — ignored")
		return
	end
	handledPhase = phase
	selectionToken += 1
	local token = selectionToken
	local data = payload.data
	local pose = if type(data) == "table" then data.cameraCFrame else nil
	local gridPos = if type(data) == "table" then data.gridPos else nil
	dbg("phase", phase, "| pose:", typeof(pose), "| gridPos:", gridPos)
	-- Selection and Loading both carry the grid centre; ack from whichever reaches us first (a client
	-- that joins mid-flow, or re-syncs, only sees the later one). Any other phase means there is no
	-- track to answer for, so the next match gets a fresh ack even at the same arena slot.
	if typeof(gridPos) == "Vector3" and (phase == Enums.Phase.Selection or phase == Enums.Phase.Loading) then
		reportMapLoaded(gridPos)
	else
		ackPos = nil
	end
	if phase == Enums.Phase.Voting then
		enter("sky", nil)
		watchVoteView(token)
	elseif phase == Enums.Phase.Selection then
		-- The arc is paced to the phase so it finishes its sweep as the picking time runs out.
		local arcCentre = if typeof(gridPos) == "Vector3" then gridPos else nil
		local arcTime = tonumber(payload.duration)
		-- Hold on the sky until the map streams in on THIS client, then swing down onto the grid
		-- while the player picks kart/abilities — never point at an empty, half-loaded world.
		if typeof(pose) ~= "CFrame" then
			dbg("selection: no camera pose in payload — staying on sky")
			enter("sky", nil)
		elseif typeof(gridPos) ~= "Vector3" or mapReady(gridPos) then
			-- Ready (or no stream anchor to wait on): swing straight to the grid, no sky bounce.
			dbg("selection: map ready (or no anchor) — swinging to grid now")
			enter("spawn", pose, arcCentre, arcTime)
		else
			dbg("selection: map not streamed yet — sky, waiting near", gridPos)
			enter("sky", nil)
			task.spawn(function()
				local waitFrom = os.clock()
				local deadline = waitFrom + MAP_STREAM_TIMEOUT
				local streamed = false
				while os.clock() < deadline do
					if token ~= selectionToken then
						dbg("selection wait: phase changed — abort")
						return
					end
					if mapReady(gridPos) then
						streamed = true
						break
					end
					task.wait(0.15)
				end
				if token == selectionToken and active then
					dbg(if streamed then "selection: map streamed in — swinging to grid"
						else "selection: STREAM TIMEOUT — swinging to grid anyway (may be empty)")
					-- Whatever the stream ate comes off the arc, so it still lands with the phase.
					enter("spawn", pose, arcCentre, arcTime and math.max(arcTime - (os.clock() - waitFrom), 1))
				end
			end)
		end
	elseif phase == Enums.Phase.Loading or phase == Enums.Phase.Countdown or phase == Enums.Phase.Racing then
		-- Selection's done: hand the view to the kart chase camera (handoff releases MatchCameraHold AND
		-- drops the blur, no lobby snap-back). The kart's parked on the grid through Loading/Countdown, so
		-- the chase cam just frames it there until it drives at GO. During Selection the hold kept the
		-- chase cam off so it didn't fight the blurred grid cinematic.
		-- No "waiting for players" toast here any more: the loading screen is up over this and says it
		-- properly, counting the players the server is actually still holding for (MatchLoadProgress).
		handoff()
	else
		leave()
	end
end

function MatchViewController:Start()
	dbg("started")
	RunService.RenderStepped:Connect(onFrame)

	-- Audit only, no exit: the camera claim is deliberately Global and the handoff releases it with an
	-- 8s grace for a kart still streaming in. A zone-driven teardown would pop the camera home out from
	-- under either of those, which is the yank handoff() exists to avoid.
	Transitions.register("MatchView", {
		zones = { Transitions.Zone.Match, Transitions.Zone.Spectate },
		audit = function()
			if active then
				return "still driving the camera (claim + blur held) outside a match"
			end
			return if player:GetAttribute(HOLD_ATTR) then "MatchCameraHold still set" else nil
		end,
	})

	Network.onClient("RoundPhase", onRoundPhase)
	-- FireServer resolves the remote with a WaitForChild, so it stays off the loader thread.
	task.spawn(function()
		pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)
	end)

	BootGate.onRelease(function()
		pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)
	end)
end

return MatchViewController
