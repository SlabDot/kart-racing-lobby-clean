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

local Scripts = script.Parent.Parent:WaitForChild("Shared")
local CameraKit = require(Scripts:WaitForChild("CameraKit"))
local Blur = require(Scripts:WaitForChild("Blur"))
local BootGate = require(Scripts:WaitForChild("BootGate"))
local Notice = require(Scripts:WaitForChild("Notice"))
local Transitions = require(Scripts:WaitForChild("Transitions"))

local MatchViewController = {}

local CAM_OWNER = "MatchView"
local HOLD_ATTR = "MatchCameraHold"

local player = Players.LocalPlayer
-- Tells the kart chase camera (KartCamera) to stand down while this view owns the camera, so a kart
-- spawned early (now on the grid from Selection) doesn't fight the cinematic. Cleared at GO/handoff.
local function setHold(on: boolean)
	player:SetAttribute(HOLD_ATTR, on or nil)
end

-- Flip to true to trace the map-view flow (phase transitions, camera handoff).
local DEBUG = false
local function dbg(...)
	if DEBUG then
		print("[MatchView]", ...)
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

-- Selection: a gentle sway around the server's grid pose so it isn't a frozen frame.
local SWAY_DEG = 4
local SWAY_RATE = 0.5

local active = false
local startedAt = 0
local mode: string? = nil -- "sky" | "spawn"
local anchor: CFrame? = nil
local skyBase: Vector3? = nil
-- Bumped on every phase event so a pending "wait for the map, then swing onto it" task from a
-- stale Selection cancels itself instead of yanking the camera during the next phase.
local selectionToken = 0
-- The phase we're already servicing. RoundPhase is delivered twice (live broadcast + a re-sync
-- reply that several controllers request), and re-handling the same phase would swing the camera
-- sky→map a second time. Only a genuine phase CHANGE re-runs the flow.
local handledPhase: string? = nil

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

local function spawnDesired(t: number): CFrame
	return (anchor :: CFrame) * CFrame.Angles(0, math.rad(SWAY_DEG) * math.sin(t * SWAY_RATE), 0)
end

local function enter(nextMode: string, nextAnchor: CFrame?)
	if not active then
		-- Global, not Match: this controller is lobby-resident and always unclaims itself, so it must
		-- not be retirable — a Lobby transition landing mid-vote would park its camera for good.
		CameraKit.claim(CAM_OWNER)
		CameraKit.push()
		Blur.show(BLUR_SIZE)
		active = true
		startedAt = os.clock()
	end
	setHold(true)
	mode = nextMode
	anchor = nextAnchor
	dbg("enter mode:", nextMode, "anchor:", nextAnchor ~= nil)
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
	skyBase = nil
	setHold(false)
	Blur.hide()
	CameraKit.pop()
	CameraKit.unclaim(CAM_OWNER)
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
	skyBase = nil
	setHold(false)
	Blur.hide()
	CameraKit.drop()
	-- The kart camera takes over from here, but on a slow client the kart can be seconds from binding
	-- (identity replication + a Body that's still streaming). Hold the watchdog off long enough to
	-- cover that; if the kart never arrives it still recovers us to the character camera.
	CameraKit.unclaim(CAM_OWNER, 8)
end

local function onFrame(dt: number)
	if not active or not CameraKit.isTop(CAM_OWNER) then
		return -- parked, or our claim was retired on a return to the lobby while still active
	end
	local c = camera()
	if not c then
		return
	end
	c.CameraType = Enum.CameraType.Scriptable
	local t = os.clock() - startedAt
	local desired: CFrame
	if mode == "spawn" and anchor then
		desired = spawnDesired(t)
	elseif skyBase then
		desired = skyDesired(t)
	else
		return
	end
	c.CFrame = c.CFrame:Lerp(desired, 1 - math.exp(-dt * SMOOTH_K))
end

-- The grid geometry has streamed in around `pos`. Location-agnostic: works for the global
-- CurrentMap and for a per-match arena parked at a far slot offset alike — with StreamingEnabled,
-- any streamed part near the grid centre means the map has arrived on THIS client.
local READY_RADIUS = 200
local function mapReady(pos: Vector3): boolean
	return #Workspace:GetPartBoundsInRadius(pos, READY_RADIUS) > 0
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
	if phase == Enums.Phase.Voting then
		enter("sky", nil)
	elseif phase == Enums.Phase.Selection then
		-- Hold on the sky until the map streams in on THIS client, then swing down onto the grid
		-- while the player picks kart/abilities — never point at an empty, half-loaded world.
		if typeof(pose) ~= "CFrame" then
			dbg("selection: no camera pose in payload — staying on sky")
			enter("sky", nil)
		elseif typeof(gridPos) ~= "Vector3" or mapReady(gridPos) then
			-- Ready (or no stream anchor to wait on): swing straight to the grid, no sky bounce.
			dbg("selection: map ready (or no anchor) — swinging to grid now")
			enter("spawn", pose)
		else
			dbg("selection: map not streamed yet — sky, waiting near", gridPos)
			enter("sky", nil)
			task.spawn(function()
				local deadline = os.clock() + MAP_STREAM_TIMEOUT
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
					enter("spawn", pose)
				end
			end)
		end
	elseif phase == Enums.Phase.Loading or phase == Enums.Phase.Countdown or phase == Enums.Phase.Racing then
		-- Selection's done: hand the view to the kart chase camera (handoff releases MatchCameraHold AND
		-- drops the blur, no lobby snap-back). The kart's parked on the grid through Loading/Countdown, so
		-- the chase cam just frames it there until it drives at GO. During Selection the hold kept the
		-- chase cam off so it didn't fight the blurred grid cinematic.
		handoff()
		if phase == Enums.Phase.Loading then
			Notice.flash("Waiting for players\226\128\166", { duration = tonumber(payload.duration) or 3 })
		end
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

	-- OpenVote/phase remotes only exist once a match is running, so bind off the loader thread.
	task.spawn(function()
		Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
		pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)
	end)

	BootGate.onRelease(function()
		pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)
	end)
end

return MatchViewController
