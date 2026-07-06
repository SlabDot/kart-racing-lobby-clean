--@title: FlagMarshal
--[[@description:
	The start-line flag marshal. Given a map's GameLogic.FlagMarshal nodes (Rig + Spawn + Center
	markers, cloned per arena with the map), he walks out from Spawn to Center, raises the flag, and
	holds it up — the race countdown gates on that (3-2-1 only runs once the flag is UP), then GO drops
	it. Each state animates TWO rigs in lockstep: the GUY (his Humanoid.Animator) and the FLAG cloth
	(flaggg.AnimationController.Animator). Server-driven so both replicate to every member. Driven by
	Match around the Loading→Countdown boundary; nil-safe (no FlagMarshal folder → plain countdown).
]]

local FlagMarshal = {}

-- Each state drives TWO rigs in sync: the GUY (his Humanoid.Animator) and the FLAG cloth
-- (flaggg.AnimationController.Animator). guy = NormalFlagIdle/FlagUp/FlagStayUpIdle/StartFlag_Wip/
-- FlagDudeWalking; flag = aFlagIdle/FlagGoUp/FlagHoldUp/FlagGo/FlagWalk.
local CLIPS = {
	Idle = { guy = 76287630911811, flag = 119409335516213 },
	Walk = { guy = 102532501847011, flag = 120681455837492 },
	Raise = { guy = 88113722059009, flag = 89176171449631 },
	Held = { guy = 82557130661930, flag = 119594321094441 },
	Wave = { guy = 140437559812652, flag = 133646105335261 },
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

local PRE_WALK_IDLE = 0.6 -- beat at the spawn spot before he sets off
local WALK_TIME = 2.2 -- Spawn → Center travel
local RAISE_MAX = 3 -- cap on waiting for the one-shot raise to finish
local WAVE_TO_LEAVE = 0.8 -- fallback wave duration when the clip length can't be read
local PARK_DOWN = Vector3.new(0, -500, 0) -- where a parked (hidden) rig sits

type Nodes = { rig: Model, spawn: BasePart, center: BasePart }
type Pair = { guy: AnimationTrack?, flag: AnimationTrack? }

-- The guy's Humanoid.Animator.
local function guyAnimator(rig: Model): Animator?
	local hum = rig:FindFirstChildOfClass("Humanoid")
	if not hum then
		return nil
	end
	return hum:FindFirstChildOfClass("Animator") or Instance.new("Animator", hum)
end

-- The flag cloth's own Animator (flaggg.AnimationController.Animator) — a separate rig with no
-- Humanoid, so it's found via its AnimationController.
local function flagAnimator(rig: Model): Animator?
	for _, ac in rig:GetDescendants() do
		if ac:IsA("AnimationController") then
			return ac:FindFirstChildOfClass("Animator") or Instance.new("Animator", ac)
		end
	end
	return nil
end

local function loadTrack(anim: Animator?, id: number): AnimationTrack?
	if not anim then
		return nil
	end
	local a = Instance.new("Animation")
	a.AnimationId = "rbxassetid://" .. tostring(id)
	return anim:LoadAnimation(a)
end

-- One paired track per state: the guy clip on his animator, the flag clip on the flag's, both stamped
-- with the state's layered priority so crossfades resolve cleanly.
local function loadTracks(guyAnim: Animator?, flagAnim: Animator?): { [string]: Pair }
	local out = {}
	for name, ids in CLIPS do
		local pair = { guy = loadTrack(guyAnim, ids.guy), flag = loadTrack(flagAnim, ids.flag) }
		local prio = PRIORITY[name]
		if prio then
			if pair.guy then
				pair.guy.Priority = prio
			end
			if pair.flag then
				pair.flag.Priority = prio
			end
		end
		out[name] = pair
	end
	return out
end

-- Karts drive THROUGH him and he never blocks a query/touch; anchored root keeps him put while
-- the limbs animate. Kill the Humanoid state machine + AutoRotate too, so it can't overlay its own
-- default poses / spin the root against our scripted CFrame (that fight also reads as janky blends).
local function makePassive(rig: Model)
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		end
	end
	local hum = rig:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.EvaluateStateMachine = false
		hum.AutoRotate = false
	end
end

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

-- Real ground Y under `pos` — raycast down through the solid road (RespectCanCollide skips the
-- non-collide markers + the rig itself, so we hit the track, not the marker's authored Y). Falls
-- back to pos.Y if the ray misses.
local GROUND_RAY = 400
local function groundY(pos: Vector3, rig: Model): number
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { rig }
	params.IgnoreWater = true
	params.RespectCanCollide = true
	local origin = pos + Vector3.new(0, GROUND_RAY * 0.25, 0)
	local hit = workspace:Raycast(origin, Vector3.new(0, -GROUND_RAY, 0), params)
	return hit and hit.Position.Y or pos.Y
end

-- A standing pose whose FEET sit at ground `pos` (the marker point), yaw-facing `lookAt` (feet stay
-- planted — only yaw, never pitch/roll).
local function pose(pos: Vector3, lookAt: Vector3, lift: number): CFrame
	local from = pos + Vector3.new(0, lift, 0)
	local to = Vector3.new(lookAt.X, from.Y, lookAt.Z)
	if (to - from).Magnitude < 0.05 then
		return CFrame.new(from)
	end
	return CFrame.lookAt(from, to)
end

export type Handle = {
	awaitFlagUp: (timeout: number?) -> (),
	go: () -> (),
	finish: () -> (),
}

-- Kick off the walk-out + raise on its own thread and hand back a control handle. Returns nil when
-- the nodes are incomplete (no rig / markers), so the caller just runs a plain countdown.
function FlagMarshal.begin(nodes: Nodes?): Handle?
	if not nodes then
		return nil
	end
	local rig, spawnPart, centerPart = nodes.rig, nodes.spawn, nodes.center
	if not (rig and spawnPart and centerPart) then
		return nil
	end
	local guyAnim = guyAnimator(rig)
	if not guyAnim then
		return nil
	end
	local flagAnim = flagAnimator(rig) -- optional: no flag cloth animator just skips those clips

	local tracks = loadTracks(guyAnim, flagAnim)
	-- Marker points are FOOT/ground positions; centerFace is where he looks once he's on the line
	-- (the Center marker's own facing).
	local spawnPos, centerPos = spawnPart.Position, centerPart.Position
	local centerFace = centerPos + centerPart.CFrame.LookVector * 10
	local flagUp = false
	local dead = false

	-- Feet-on-ground pose, re-measuring the foot offset LIVE — the walk cycle moves his legs, so a
	-- cached idle offset would leave him hovering. footLift(rig) reads the currently-lowest foot, so
	-- the planted foot pins to the marker's Y every frame.
	local function ground(pos: Vector3, lookAt: Vector3): CFrame
		local feet = Vector3.new(pos.X, groundY(pos, rig), pos.Z)
		return pose(feet, lookAt, footLift(rig))
	end

	local function eachTrack(pair: Pair?, fn: (AnimationTrack) -> ())
		if not pair then
			return
		end
		if pair.guy then
			fn(pair.guy)
		end
		if pair.flag then
			fn(pair.flag)
		end
	end

	local function stopAll(except: string?, fade: number?)
		for name, pair in tracks do
			if name ~= except then
				eachTrack(pair, function(tr)
					if tr.IsPlaying then
						tr:Stop(fade or BLEND)
					end
				end)
			end
		end
	end

	-- Play a state on BOTH rigs (guy + flag) in lockstep; returns the Pair so callers can time off it.
	local function play(name: string, looped: boolean, fade: number?): Pair?
		local pair = tracks[name]
		eachTrack(pair, function(tr)
			tr.Looped = looped
			if not tr.IsPlaying then
				tr:Play(fade or BLEND)
			end
		end)
		return pair
	end

	-- Wait for a state's assets to actually stream in (Length reads 0 until then), so the raise can be
	-- timed off its REAL length instead of being cut short by a not-yet-loaded clip.
	local function preload(pair: Pair?, cap: number?)
		local deadline = os.clock() + (cap or RAISE_MAX)
		eachTrack(pair, function(tr)
			while tr.Length <= 0 and not dead and os.clock() < deadline do
				task.wait(0.05)
			end
		end)
	end

	-- Longest real clip length across the pair (0 if none loaded).
	local function pairLength(pair: Pair?): number
		local len = 0
		eachTrack(pair, function(tr)
			len = math.max(len, tr.Length)
		end)
		return len
	end

	makePassive(rig)
	rig:PivotTo(ground(spawnPos, centerPos))
	play("Idle", true)

	task.spawn(function()
		task.wait(PRE_WALK_IDLE)
		if dead then
			return
		end
		-- Walk Spawn → Center, feet on the ground, facing the way he's heading.
		stopAll("Walk")
		play("Walk", true)
		local elapsed = 0
		while elapsed < WALK_TIME and not dead and rig.Parent do
			local dt = task.wait()
			elapsed += dt
			local a = math.clamp(elapsed / WALK_TIME, 0, 1)
			rig:PivotTo(ground(spawnPos:Lerp(centerPos, a), centerPos))
		end
		if dead then
			return
		end
		rig:PivotTo(ground(centerPos, centerFace)) -- settle on the line, facing the grid
		-- Raise the flag, then blend the looped HOLD in just BEFORE the raise releases, so the flag
		-- never dips between the two clips. It stays up (Held loops) until GO.
		stopAll()
		local raise = play("Raise", false)
		if raise then
			preload(raise, RAISE_MAX)
			local len = pairLength(raise)
			task.wait(math.max(BLEND, (len > 0 and len or 1) - BLEND))
		end
		if dead then
			return
		end
		play("Held", true)
		flagUp = true
	end)

	local self = {}

	function self.awaitFlagUp(timeout: number?)
		local deadline = os.clock() + (timeout or 8)
		while not flagUp and not dead and os.clock() < deadline do
			task.wait(0.05)
		end
	end

	-- GO: swing the flag DOWN (fired on the GO beat), then he strolls back off the line so the karts
	-- have a clear track. The rig rides in the map clone, so match teardown frees it regardless.
	function self.go()
		flagUp = true
		stopAll("Wave")
		local wave = play("Wave", false)
		task.spawn(function()
			local waveLen = pairLength(wave)
			task.wait(math.max(WAVE_TO_LEAVE, waveLen > 0 and waveLen or WAVE_TO_LEAVE))
			if dead then
				return
			end
			stopAll("Walk")
			play("Walk", true)
			local elapsed = 0
			while elapsed < WALK_TIME and not dead and rig.Parent do
				local dt = task.wait()
				elapsed += dt
				local a = math.clamp(elapsed / WALK_TIME, 0, 1)
				rig:PivotTo(ground(centerPos:Lerp(spawnPos, a), spawnPos))
			end
			if dead then
				return
			end
			stopAll()
			rig:PivotTo(rig:GetPivot() + PARK_DOWN) -- tuck away for the rest of the race
		end)
	end

	function self.finish()
		dead = true
		stopAll()
	end

	return self
end

return FlagMarshal
