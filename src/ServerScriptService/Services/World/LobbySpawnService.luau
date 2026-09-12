--!strict
--@title: LobbySpawnService
--[[@description:
	Owns where players spawn in the lobby/hub: RespawnLocation plus the pivot onto it. Always-on and
	standalone (RoundService only runs on reserved match servers). Training placement belongs to
	TrainingService and is skipped here while a player is InTraining.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local MatchmakingConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("MatchmakingConfig"))
local Zones = require(Shared:WaitForChild("Zones"))
local Log = require(Shared:WaitForChild("Log"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))
local PlayerReset = require(script.Parent:WaitForChild("PlayerReset"))
local Import = require(script:FindFirstAncestor("Services").Import)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)
local TeleportGuard = require(script:FindFirstAncestor("Services").Core.TeleportGuard)

local LobbySpawnService = {}

-- How long returnToLobby defers its pivot. Public because Match's teardown must outwait it before
-- destroying the arena the player is still standing in.
LobbySpawnService.PIVOT_DELAY = 0.3

local SPAWN_NAMES = { "LobbySpawnLocation", "SpawnLocation" }
local lobbySpawn: BasePart? = nil

local function findLobbySpawn(): BasePart?
	for _, name in SPAWN_NAMES do
		local inst = workspace:FindFirstChild(name, true)
		if inst and inst:IsA("BasePart") then
			return inst
		end
	end
	return nil
end

-- The marker is authored ~6 studs above the spawn deck, so the drop is measured, never assumed.
local FLOOR_PROBE = 200
-- Landing clearance over the feet: enough to never START inside the deck, and no more. SIZED AGAINST
-- THE FLOOR, not guessed -- the clearance IS a drop, and a drop is a speed:
--     v = sqrt(2 * 196.2 * h),  and the body moves v/60 studs per physics step
-- At 8 that was 56 studs/s and 0.93 studs a step, against a spawn deck whose whole collision stack is
-- 0.94 thick. The body cleared it in ONE step, touched nothing, and so was never pushed back out --
-- tunnelling, not wedging. That is the sinking. At 0.25 it is 9.9 studs/s and 0.17 studs a step, under
-- the thinnest disc on the pad, so there is nothing left to fall through.
--
-- The two reasons the old number was generous are both answered elsewhere now: restHeight() measures
-- the rig's OWN hip and root, so a tall avatar is not a special case, and PlayerCharacter does not
-- collide with itself (KartService.Physics.Groups), so there is no neighbour to be shoved out of.
local STAND_CLEARANCE = 0.25
-- Fallback for a body with no Humanoid yet: HipHeight 2 + half a 2-stud root.
local REST_HEIGHT = 3

-- Fraction of the spawn pad players are scattered over. Everyone landing on ONE point means every
-- arrival spawns inside whoever is already standing there, and two bodies resolving that overlap is
-- how one of them is pushed through the deck. Well inside REASSERT_RADIUS, so the settle check still
-- reads a scattered landing as held.
local SPREAD = 0.5

-- The authored spawn marker faces away from the lobby, so land players turned around from it.
local SPAWN_YAW = CFrame.Angles(0, math.pi, 0)

-- The last MEASURED deck height, kept only as the fallback for a probe that finds nothing. It is not
-- the answer for every landing: players are scattered across the pad (SPREAD) and the deck under one
-- edge of it is not always the deck under the middle.
local floorY: number? = nil

-- How far above the pad the probe starts. The near one clears the marker itself; the far one is for a
-- marker SUNK INTO the deck, where a ray starting inside the floor part reports no hit at all and the
-- landing falls back to the marker's own Y -- which is under the surface, i.e. inside the floor.
local PROBE_LIFT = 4
local PROBE_LIFT_FAR = 60

-- Characters are excluded, or the first person on the pad becomes the floor for everyone after them.

-- The deck under one POINT. Called per landing, at the spot the player is actually being put down on.
local function measureFloorY(spawn: BasePart, x: number, z: number): number
	local ignore: { Instance } = { spawn }
	for _, p in Players:GetPlayers() do
		if p.Character then
			table.insert(ignore, p.Character)
		end
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	local top = spawn.Position.Y + spawn.Size.Y * 0.5
	for _, lift in { PROBE_LIFT, PROBE_LIFT_FAR } do
		local from = Vector3.new(x, top + lift, z)
		local hit = workspace:Raycast(from, Vector3.new(0, -(FLOOR_PROBE + lift), 0), params)
		if hit then
			floorY = hit.Position.Y -- only a REAL floor is ever remembered
			return hit.Position.Y
		end
	end
	-- Nothing under this spot: the deck has not streamed in yet, or the scatter reached past its edge.
	-- The last measured floor is a better answer than the marker, which may sit inside the deck.
	return floorY or spawn.Position.Y
end

-- Where the feet have to clear, for THIS body: a scaled avatar's hips sit higher than the default
-- rig's, and the constant is only right for the default one.
local function restHeight(character: Model?): number
	local humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
	if humanoid and root and root:IsA("BasePart") then
		-- R6 HipHeight is 0: its legs are a root-height below the root, not described by HipHeight.
		if humanoid.RigType == Enum.HumanoidRigType.R6 then
			return root.Size.Y * 1.5
		end
		return humanoid.HipHeight + root.Size.Y * 0.5
	end
	return REST_HEIGHT
end

local function standHeight(character: Model?): number
	return restHeight(character) + STAND_CLEARANCE
end

-- The marker's facing, a scattered spot on it, at the height the real floor under it turned out to be.
local function lobbyLandingCFrame(character: Model?): CFrame?
	local spawn = lobbySpawn or findLobbySpawn()
	if not spawn then
		return nil
	end
	local at = spawn.Position
	-- Scattered in the pad's OWN axes, so a rotated marker still scatters along itself.
	local spread = spawn.CFrame:VectorToWorldSpace(Vector3.new(
		(math.random() * 2 - 1) * spawn.Size.X * SPREAD * 0.5,
		0,
		(math.random() * 2 - 1) * spawn.Size.Z * SPREAD * 0.5
	))
	-- MEASURED UNDER THE SCATTERED SPOT, every time. One height taken once at the pad's centre was
	-- wrong twice over: a step or a ramp at the edge of the marker put a player inside it, and a first
	-- measurement taken before the deck had streamed cached a miss that landed everyone after them in
	-- the floor for the life of the server.
	local x, z = at.X + spread.X, at.Z + spread.Z
	local landAt = Vector3.new(x, measureFloorY(spawn, x, z) + standHeight(character), z)
	return CFrame.new(landAt) * (spawn.CFrame - at) * SPAWN_YAW
end

-- WAKE THE STATE MACHINE. A landing ANCHORS the body, pivots it, then lets go -- and an anchored
-- Humanoid sits in Freefall. Released at rest, ON the floor, with no velocity, there is no impact to
-- transition on, so it stays in Freefall: and a Freefall Humanoid does not run the standing controller,
-- so it never lifts itself to HipHeight. The root ends up resting on the deck instead of two studs
-- above it, which is a body standing with its legs through the floor -- the sink that survived every
-- clearance and every slab, because it was never about the geometry.
--
-- Landed is the transition the fall it never took would have fired; the Humanoid picks Running from
-- there the moment it sees a floor. Cheap and idempotent: a body that is already Running ignores it.
local function wakeOnGround(character: Model)
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		return
	end
	local state = humanoid:GetState()
	if state == Enum.HumanoidStateType.Freefall or state == Enum.HumanoidStateType.Landed then
		humanoid:ChangeState(Enum.HumanoidStateType.Landed)
	end
end

-- No-respawn invariant: client UI caches its ScreenGuis assuming the character loads once, so keep the
-- lobby avatar unkillable and never let a stray kill part respawn it.
-- Per player and retired on replacement: the handler closes over its Humanoid, and a REPLACED body keeps
-- its signals, so the closure would root the old character for the server's life.
local aliveConns: { [Player]: RBXScriptConnection } = {}

-- WHERE DOES HipHeight = 0 COME FROM? Nothing in this codebase writes the property -- the engine derives
-- it under Humanoid.AutomaticScalingEnabled -- and a zero on an R15 rig is the whole sink: the Humanoid
-- never lifts the body to hip height, so the legs hang through the deck, AND its floor sensor reads Air
-- with solid ground inches away, so it sits in Freefall and no ChangeState will move it. Zero is correct
-- on R6, which stands on its legs, so only R15 is worth shouting about.
--
-- The traceback answers the question the value alone cannot: a Luau writer shows up in it, and an engine
-- recompute comes back empty.
local function hipLine(player: Player, humanoid: Humanoid): string
	local scale = humanoid:FindFirstChild("BodyHeightScale")
	return string.format("%s hip=%.3f rig=%s autoScale=%s heightScale=%s state=%s floor=%s",
		player.Name, humanoid.HipHeight,
		tostring(humanoid.RigType):gsub("Enum.HumanoidRigType.", ""),
		tostring(humanoid.AutomaticScalingEnabled),
		if scale and scale:IsA("NumberValue") then string.format("%.2f", scale.Value) else "nil",
		tostring(humanoid:GetState()):gsub("Enum.HumanoidStateType.", ""),
		tostring(humanoid.FloorMaterial):gsub("Enum.Material.", ""))
end

local function watchHipHeight(player: Player, character: Model)
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		return
	end
	local broken = humanoid.HipHeight <= 0 and humanoid.RigType == Enum.HumanoidRigType.R15
	if broken then
		warn(string.format("[LobbySpawnService] HIP ZERO ON ARRIVAL: %s -- this body cannot stand up",
			hipLine(player, humanoid)))
	else
		Log.printf("[LobbySpawnService] HIP on arrival: %s", hipLine(player, humanoid))
	end
	PlayerConns.track(player, humanoid:GetPropertyChangedSignal("HipHeight"):Connect(function()
		local line = hipLine(player, humanoid)
		if humanoid.HipHeight <= 0 and humanoid.RigType == Enum.HumanoidRigType.R15 then
			warn(string.format("[LobbySpawnService] HIP -> ZERO: %s", line))
			-- Its own line: a Luau writer shows up in this, an engine recompute comes back bare.
			warn(debug.traceback("[LobbySpawnService] HIP -> ZERO, set by:", 2))
		else
			Log.printf("[LobbySpawnService] HIP changed: %s", line)
		end
	end))
	PlayerConns.track(player, humanoid:GetPropertyChangedSignal("AutomaticScalingEnabled"):Connect(function()
		Log.printf("[LobbySpawnService] HIP autoScale -> %s: %s",
			tostring(humanoid.AutomaticScalingEnabled), hipLine(player, humanoid))
	end))
end

-- HipHeight is DERIVED PER PEER while AutomaticScalingEnabled is on (which is the default on every
-- Humanoid). A client deriving it while the rig is still streaming in measures a leg chain that has not
-- arrived and lands on ZERO -- and it never re-derives. A zero hip does two things at once: the Humanoid
-- stops lifting the body to standing height, so the legs hang through the deck, AND its floor sensor
-- reads Air with solid ground an inch below, so it sits in Freefall where no ChangeState can reach it.
-- That is the lobby "sinking", and it is nothing to do with the floor: measured server 2.00 / client 0.00
-- on the same Humanoid, and setting this one property stood the body straight back up.
--
-- The SERVER always holds the whole rig, so its value is the right one. Publishing it explicitly (and
-- switching the derivation off) replaces every peer's guess with one answer.
local HIP_PIN_TIMEOUT = 5
local R15_LEGS = { "LeftUpperLeg", "LeftLowerLeg", "LeftFoot", "RightUpperLeg", "RightLowerLeg", "RightFoot" }
local DEFAULT_HIP = 2

-- Pinning a value derived from HALF A BODY is the bug with extra steps, so wait for the legs first.
local function legsArrived(character: Model, humanoid: Humanoid): boolean
	if humanoid.RigType ~= Enum.HumanoidRigType.R15 then
		return true -- R6 stands on its legs; a zero hip is correct there and nothing needs pinning
	end
	for _, name in R15_LEGS do
		if not character:FindFirstChild(name) then
			return false
		end
	end
	return true
end

-- THE CAUSE-SIDE HALF of the pin below, and the workaround the Roblox thread for this bug settles on
-- ("HumanoidHipHeight spontaneously set to 0"): ask for the region around the body AS IT LOADS, so the
-- client is not deriving a hip height against a world it has not received. streamAroundLanding already
-- does this for where they are GOING; this is where they ARE, which is the moment the derivation runs.
--
-- Off-thread and pcall'd: it yields for up to PREFETCH_TIMEOUT, and CharacterAdded must not wait on it --
-- holdOnArrival is anchoring the body on that same frame. Belt and braces with the pin, not instead of
-- it: this makes the bad derivation less likely, the pin makes it harmless.
local function streamAroundCharacter(player: Player, character: Model)
	task.spawn(function()
		local at = character:GetPivot().Position
		pcall(function()
			player:RequestStreamAroundAsync(at, PREFETCH_TIMEOUT)
		end)
	end)
end

local function pinHipHeight(player: Player, character: Model)
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.RigType ~= Enum.HumanoidRigType.R15 then
		return
	end
	task.spawn(function()
		local deadline = os.clock() + HIP_PIN_TIMEOUT
		while not legsArrived(character, humanoid) and os.clock() < deadline do
			task.wait(0.1)
		end
		if player.Character ~= character or not character.Parent or not humanoid.Parent then
			return
		end
		local hip = humanoid.HipHeight
		if hip <= 0 then
			-- The server derived a zero too, so the rig itself is unreadable rather than half-streamed.
			-- Fall back to the default scaled by the avatar's own height, never a flat 2.
			local scale = humanoid:FindFirstChild("BodyHeightScale")
			hip = DEFAULT_HIP * (if scale and scale:IsA("NumberValue") then scale.Value else 1)
			warn(string.format("[LobbySpawnService] %s's rig derives hip=0 ON THE SERVER too -- pinning %.2f"
				.. " from BodyHeightScale. Their legs would otherwise be through the floor.", player.Name, hip))
		end
		-- Both, together: the explicit height is what replicates, and switching the derivation off is what
		-- stops a client recomputing over it the next time the rig streams.
		humanoid.AutomaticScalingEnabled = false
		humanoid.HipHeight = hip
		Log.printf("[LobbySpawnService] HIP pinned for %s: %.2f (derivation off)", player.Name, hip)
	end)
end

local function keepAlive(player: Player, character: Model)
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		return
	end
	humanoid.BreakJointsOnDeath = false
	local prev = aliveConns[player]
	if prev then
		prev:Disconnect()
	end
	aliveConns[player] = humanoid.HealthChanged:Connect(function(health)
		if health < humanoid.MaxHealth then
			humanoid.Health = humanoid.MaxHealth
		end
	end)
end

-- TrainingService and Match own placement for their own players. Re-asked before every move: a return to
-- the lobby schedules writes up to six seconds out, by which time they may have entered training.
local function ownsPlacement(player: Player): boolean
	if player:GetAttribute(Zones.TRAINING_ATTR) then
		return false
	end
	return not MatchLayer.isMatch(player:GetAttribute(MatchLayer.KART_ATTR))
end

-- How long returnToLobby waits for a body PlayerRider.restore has already asked for. Bounded because the
-- transition cover is held for the whole wait.
local CHARACTER_WAIT = 5

local SETTLE_WINDOW = 6
local SETTLE_STEP = 0.25
-- Inside this radius the landing worked and any drift is the player WALKING; a failed pivot leaves them
-- ~1900 studs out (training) or ~100k (an arena).
local REASSERT_RADIUS = 250
-- How far below its standing rest a body may be before the landing counts as failed. Rest is the
-- landing minus the clearance it was dropped from, so this measures SINK INTO the deck, never the fall.
local SINK_SLACK = 1
-- Past this from the pad they walked off it themselves and own where they are.
local WALKED_STUDS = 30
-- ALREADY HOME. Roblox's own respawn puts a reloaded body on the SpawnLocation by itself, so a training
-- exit arrives on the pad before we touch it -- and pivoting it again a third of a second later is a
-- SECOND visible teleport for no gain. Inside this radius, at a sane height, the body is where it was
-- going: leave it alone. Comfortably inside the scatter box, so this never mistakes the far edge of the
-- pad for somewhere else.
local ALREADY_HOME_STUDS = 22
-- A CORRECTION DOES NOT DROP THEM AGAIN. This used to add 4 studs ON TOP of the landing clearance, so
-- every rescue was a 12-stud fall -- ~69 studs/s, which at 60Hz is over a stud of travel per step. The
-- spawn deck's whole collision stack is 0.94 studs thick, so the body cleared it in ONE step, the
-- watchdog saw it low again a quarter second later, and re-dropped it faster still. That loop is what
-- "never settled on the lobby spawn" was reporting: not a body stuck in the floor, a body being thrown
-- back through it four times a second.
--
-- Put down AT rest instead, with zero velocity (place() clears it): nothing to tunnel WITH, and resting
-- on the surface is not the same as starting the frame inside it, which is what the clearance guards.
local RESCUE_DROP = 0
-- Match arenas start 50k studs out (MatchManager SLOT_ROWS_Z) and nothing lobby-side is past ~2k, so
-- past this reads as "in an arena" with nothing legitimate to confuse it with.
local STRANDED_STUDS = 20000

-- FOUR outcomes, not two. The old test measured against the landing, which is a clearance ABOVE the
-- floor, so a body parked inside the deck was always "held" and the watchdog could never see the one
-- failure it exists for.
local function landingState(character: Model, landing: CFrame): string
	local at = character:GetPivot().Position
	if (at - landing.Position).Magnitude > REASSERT_RADIUS then
		return "stranded"
	end
	local from = landing.Position
	if (Vector3.new(at.X, 0, at.Z) - Vector3.new(from.X, 0, from.Z)).Magnitude > WALKED_STUDS then
		return "walked"
	end
	local rest = from.Y - STAND_CLEARANCE
	if at.Y < rest - SINK_SLACK then
		return "sunk"
	end
	return if at.Y <= rest + SINK_SLACK then "standing" else "falling"
end

-- False = don't come back: the character went away ("gone"), or somebody else owns them ("claimed").
-- EVERY PIVOT IS LOGGED, because "it teleported me twice" is otherwise invisible from the server: three
-- separate things move a body home (the landing, the settle correction, the stranded sweep) and any of
-- them can follow another. `why` is what tells them apart in the trace.
local function place(player: Player, character: Model, root: BasePart?, landing: CFrame, why: string): (boolean, string?)
	if player.Character ~= character or not character.Parent then
		return false, "gone"
	end
	if not ownsPlacement(player) then
		return false, "claimed"
	end
	if root and root.Parent then
		root.AssemblyLinearVelocity = Vector3.zero
	end
	-- The on-foot flight gate cannot tell a server-held body from a client-held one, and unannounced it
	-- corrects joining players every two seconds and flags them at three.
	Import("FlightGuard").hold(player, SETTLE_WINDOW + 2)
	local from = character:GetPivot().Position
	character:PivotTo(landing)
	Log.printf("[LobbySpawnService] PIVOT %s (%s): (%.0f, %.1f, %.0f) -> (%.0f, %.1f, %.0f), moved %.0f studs",
		player.Name, why, from.X, from.Y, from.Z,
		landing.Position.X, landing.Position.Y, landing.Position.Z,
		(landing.Position - from).Magnitude)
	return true
end

-- MatchLaunch's "on the way to a reserved server" flag, by name because MatchLaunch is a lazy Import
-- here and this is read on a path that must not pull it in.
local TELEPORT_PENDING_ATTR = "TeleportPending"

-- A stale MatchId is invisibility to everyone ELSE for the rest of the session (the viewer's own body is
-- exempt, so the player it happens to sees nothing wrong). Every clear upstream is conditional, and
-- standing on the lobby spawn is the proof no match owns them, so this is the unconditional one.
-- ViewMatchId is deliberately left alone: a lobby spectator holds one on purpose.
local function assertVisibleInLobby(player: Player)
	local raw = player:GetAttribute(MatchLayer.KART_ATTR)
	local layer = if typeof(raw) == "string" then raw else ""
	if MatchLayer.isMatch(layer) then
		return -- claimed between the pivot and here; that match owns the attribute now
	end
	if layer ~= "" then
		warn(`[LobbySpawnService] {player.Name} reached the lobby still on layer "{layer}" - clearing it; they were invisible to every other player`)
		player:SetAttribute(MatchLayer.KART_ATTR, "")
	end
	-- Nothing else on the way home clears MatchLaunch's travel flag, so a launch that ran in-lobby leaves
	-- it set for good.
	if player:GetAttribute(TELEPORT_PENDING_ATTR) == true then
		warn(`[LobbySpawnService] {player.Name} reached the lobby still flagged as teleporting - clearing it; they were invisible to every other player`)
		player:SetAttribute(TELEPORT_PENDING_ATTR, nil)
	end
end

-- THE POINT OF THE PREFETCH IS THE YIELD: RequestStreamAroundAsync only guarantees StreamingMinRadius is
-- present once it RETURNS, so the documented order is request -> wait -> PivotTo. landInto holds the body
-- anchored across the wait so nobody hangs in mid-air for it.
local PREFETCH_TIMEOUT = 5
-- How long the body stays anchored AFTER the pivot, for the region to finish arriving on the client.
local HOLD_AFTER_PLACE = 0.5

local function streamAroundLanding(player: Player, landing: CFrame)
	pcall(function()
		player:RequestStreamAroundAsync(landing.Position, PREFETCH_TIMEOUT)
	end)
end

-- Same request, started early and off-thread; the blocking one in landInto is still what the pivot waits
-- on, it just returns at once when this already brought the region in.
local function prefetchLanding(player: Player)
	local landing = lobbyLandingCFrame()
	if landing then
		task.spawn(streamAroundLanding, player, landing)
	end
end

-- The stranding sweep must not adopt one: mid-handover a racer is 100k studs out holding no match id,
-- which is precisely its stranded signature.
local inFlight: { [Player]: true } = {}

-- Everything the server can still see about a landing that went into the deck. Printed ONCE per
-- settle, because the numbers are the whole diagnosis: which of the floor, the rig or the pivot lied.
local function reportSink(player: Player, character: Model, landing: CFrame)
	local at = character:GetPivot().Position
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local rootInst = character:FindFirstChild("HumanoidRootPart")
	local root = if rootInst and rootInst:IsA("BasePart") then rootInst :: BasePart else nil
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { character }
	local below = workspace:Raycast(at + Vector3.new(0, 2, 0), Vector3.new(0, -FLOOR_PROBE, 0), params)
	-- A body standing in the deck is either not being HELD UP (no collidable part, or a group that
	-- passes through the floor) or not TRYING to (the state machine is off / PlatformStand / Seated).
	-- Nothing above separates those, and they have opposite fixes.
	local collide, groups = 0, {}
	for _, d in character:GetDescendants() do
		if d:IsA("BasePart") then
			if d.CanCollide then
				collide += 1
			end
			groups[d.CollisionGroup] = (groups[d.CollisionGroup] or 0) + 1
		end
	end
	local groupList = {}
	for name, count in groups do
		table.insert(groupList, string.format("%s x%d", name, count))
	end
	-- MEASURED, because every other number here trusts HipHeight, and a scaled avatar's HipHeight does
	-- not describe its rig. Positive = the body really is in the deck; ~0 = it is standing and the test lied.
	local originCF, size = character:GetBoundingBox()
	local footDepth = (if below then below.Position.Y else at.Y) - (originCF.Position.Y - size.Y * 0.5)
	warn(string.format(
		"[LobbySpawnService] SUNK: %s at Y=%.2f, should rest at %.2f (%.2f studs in). rig hip=%.2f root=%.2f"
			.. " floor under them=%s (%s) floorMaterial=%s anchored=%s state=%s platformStand=%s"
			.. " stateMachine=%s vel=%.2f collidableParts=%d groups=[%s] bodyBelowFloor=%.2f rigHeight=%.2f rig=%s",
		player.Name, at.Y, landing.Position.Y - STAND_CLEARANCE, (landing.Position.Y - STAND_CLEARANCE) - at.Y,
		if humanoid then humanoid.HipHeight else -1, if root then root.Size.Y else -1,
		if below then string.format("%.2f", below.Position.Y) else "NONE",
		if below then below.Instance:GetFullName() else "-",
		if humanoid then tostring(humanoid.FloorMaterial) else "?",
		tostring(root and root.Anchored),
		if humanoid then tostring(humanoid:GetState()) else "?",
		if humanoid then tostring(humanoid.PlatformStand) else "?",
		if humanoid then tostring(humanoid.EvaluateStateMachine) else "?",
		if root then root.AssemblyLinearVelocity.Y else 0,
		collide, table.concat(groupList, ", "), footDepth, size.Y,
		if humanoid then tostring(humanoid.RigType) else "?"))
end

-- Two silent failures: a spectator's per-frame HRP pin (RemoteKartView) outliving our pivot, and a pivot
-- onto a floor that has not replicated. The second only shows up on a slow link. Past the window the void
-- watchdog below is the backstop.
local function settle(player: Player, character: Model, root: BasePart?, landing: CFrame)
	local elapsed = 0
	local reported = false
	while elapsed < SETTLE_WINDOW do
		task.wait(SETTLE_STEP)
		elapsed += SETTLE_STEP
		if player.Character ~= character or not character.Parent then
			return
		end
		local state = landingState(character, landing)
		-- Standing ends the watchdog, so it never fights a player who lands fine and then walks somewhere
		-- lower; still falling the clearance is not yet an answer either way.
		if state == "standing" or state == "walked" then
			return
		end
		if state == "falling" then
			continue
		end
		if state == "sunk" and not reported then
			reported = true
			reportSink(player, character, landing)
		end
		local ok, why = place(player, character, root,
			landing - Vector3.new(0, STAND_CLEARANCE - RESCUE_DROP, 0), "settle:" .. state)
		if not ok then
			-- Claimed AFTER landing is ordinary (a rematch); claimed while still stranded means nobody
			-- ever brings them home.
			if why == "claimed" then
				warn(`[LobbySpawnService] {player.Name} was claimed elsewhere before they reached the lobby`)
			end
			return
		end
	end
	warn(`[LobbySpawnService] {player.Name} never settled on the lobby spawn within {SETTLE_WINDOW}s`)
end

-- Hold the body, wait for the destination to be on the client, put them down, let go, confirm it took.
-- The release must come BEFORE the settle (anchored, the state check answers "standing" over nothing) and is
-- repeated unconditionally after, so a landing that throws never leaves somebody anchored in mid-air.
-- A landing that STARTS while another just finished is the double teleport players report: a training
-- exit reloads the body, so CharacterAdded (landOnSpawn) and the caller's own returnToLobby can each
-- ask for one, and inFlight only collapses them while the first is still running.
-- Weak keys: a landing record must never be what keeps a Player object alive after they leave.
local lastLanding: { [Player]: { at: number, source: string } } = setmetatable({}, { __mode = "k" }) :: any
local DOUBLE_WINDOW = 6

local function landInto(player: Player, character: Model, root: BasePart?, settleFirst: number?, source: string)
	if inFlight[player] then
		Log.printf("[LobbySpawnService] landing (%s) for %s SKIPPED: one is already in flight",
			source, player.Name)
		return
	end
	local prev = lastLanding[player]
	if prev and os.clock() - prev.at < DOUBLE_WINDOW then
		warn(string.format("[LobbySpawnService] %s is being landed TWICE: %q %.1fs after %q finished."
			.. " One of the two is redundant -- that is the double teleport.",
			player.Name, source, os.clock() - prev.at, prev.source))
	end
	Log.printf("[LobbySpawnService] landing (%s) for %s, settleFirst=%s",
		source, player.Name, tostring(settleFirst))
	inFlight[player] = true
	if root and root.Parent then
		root.AssemblyLinearVelocity = Vector3.zero
		root.Anchored = true
	end
	task.spawn(function()
		xpcall(function()
			local landing = lobbyLandingCFrame(character)
			if not landing then
				warn(`[LobbySpawnService] no lobby spawn; {player.Name} left where they were`)
				return
			end
			streamAroundLanding(player, landing)
			if settleFirst and settleFirst > 0 then
				task.wait(settleFirst)
			end
			-- The scatter is there so arrivals do not stack on one point; a body Roblox already scattered
			-- onto the pad does not need ours on top of it.
			local at = character:GetPivot().Position
			local rest = landing.Position.Y - STAND_CLEARANCE
			local flat = (Vector3.new(at.X, 0, at.Z)
				- Vector3.new(landing.Position.X, 0, landing.Position.Z)).Magnitude
			local placed
			if flat <= ALREADY_HOME_STUDS and math.abs(at.Y - rest) <= SINK_SLACK then
				Log.printf("[LobbySpawnService] %s is already home (%.0f studs out, %.2f off rest) -- not moving them",
					player.Name, flat, at.Y - rest)
				placed = true -- home is home; the settle below still watches them
			else
				placed = place(player, character, root, landing, "landing:" .. source)
			end
			-- STAY ANCHORED A BEAT. Physics cannot resolve a body against a region the client has not got
			-- yet, so releasing on the same frame as the pivot is what leaves them standing in the deck.
			if placed then
				task.wait(HOLD_AFTER_PLACE)
			end
			if root and root.Parent then
				root.Anchored = false
			end
			-- ...and immediately after the release, while the body is still exactly where we put it.
			wakeOnGround(character)
			-- Only on a landing that took: a training or racing player owns their layer id legitimately.
			if placed then
				assertVisibleInLobby(player)
			end
			-- Here is the first moment the move is TRUE; released any earlier the wipe gates on ground the
			-- player has not left yet. A no-op when nothing raised a cover.
			Import("ZoneService").settleCover(player)
			lastLanding[player] = { at = os.clock(), source = source }
			settle(player, character, root, landing)
		end, function(err)
			warn(`[LobbySpawnService] landing failed for {player.Name}: {err}`)
		end)
		if root and root.Parent then
			root.Anchored = false
		end
		inFlight[player] = nil
	end)
end

-- HELD THE FRAME IT ARRIVES, before anything can push it around.
--
-- Roblox loads the body ON the authored marker, and the marker sits in the deck -- so from the moment
-- CharacterAdded fires it is a live, colliding rig intersecting the floor. The pivot that puts it down
-- properly is a task.defer and a WaitForChild away, and those few frames are all physics needs to
-- resolve the overlap by shoving the body sideways out of the deck: the join that ends up in the floor,
-- sliding. Anchored on arrival it simply waits, in the air, for somewhere to be put.
local HOLD_FAILSAFE = 8

local function holdOnArrival(player: Player, character: Model)
	local rootInst = character:FindFirstChild("HumanoidRootPart")
	local root = if rootInst and rootInst:IsA("BasePart") then rootInst :: BasePart else nil
	if not root then
		return -- the rig is still assembling; landInto anchors it as soon as it has one
	end
	root.AssemblyLinearVelocity = Vector3.zero
	root.Anchored = true
	-- NOTHING may leave a joining player anchored. Every path that gives up before the pivot -- no lobby
	-- spawn found, a body that vanished, a match that claimed them -- lands here instead of in mid-air.
	-- A landing still in flight owns the release itself, which is why this stands down for one.
	task.delay(HOLD_FAILSAFE, function()
		if root.Parent and root.Anchored and not inFlight[player] then
			root.Anchored = false
		end
	end)
end

-- A freshly loaded character gets the SAME stream request as a return from a match: a player arriving
-- from the tutorial place has streamed nothing, so a bare pivot drops them through the spawn.
local function landOnSpawn(player: Player, character: Model)
	if not lobbySpawn or not ownsPlacement(player) then
		return
	end
	task.defer(function()
		if player.Character ~= character or not character.Parent then
			return
		end
		local rootInst = character:FindFirstChild("HumanoidRootPart") or character:WaitForChild("HumanoidRootPart", 5)
		local root = if rootInst and rootInst:IsA("BasePart") then rootInst :: BasePart else nil
		if not (root and character.Parent) then
			return
		end
		landInto(player, character, root, nil, "CharacterAdded")
	end)
end

local function bind(player: Player)
	if lobbySpawn and lobbySpawn:IsA("SpawnLocation") then
		player.RespawnLocation = lobbySpawn
	end
	PlayerConns.track(player, player.CharacterAdded:Connect(function(character)
		-- Synchronously, before the defer below: the whole point is to beat the first physics step.
		holdOnArrival(player, character)
		keepAlive(player, character)
		streamAroundCharacter(player, character)
		watchHipHeight(player, character)
		pinHipHeight(player, character)
		landOnSpawn(player, character)
	end))
	if player.Character then
		keepAlive(player, player.Character)
		watchHipHeight(player, player.Character)
		pinHipHeight(player, player.Character)
	end
end

-- In-place reset shared by every training/match -> lobby path; callers despawn the kart first.
-- Deliberately does NOT reload the character: client UI controllers cache their ScreenGuis by instance,
-- and a LoadCharacter re-copies those GUIs out from under them.
function LobbySpawnService.returnToLobby(player: Player)
	if not player.Parent then
		return
	end
	-- The layer attrs go to "" and never nil: ZoneService and MatchLayer read them as strings, and a mix
	-- makes "am I in a match" answer differently by call site.
	player:SetAttribute(Zones.TRAINING_ATTR, nil)
	player:SetAttribute(Zones.GARAGE_ATTR, nil)
	player:SetAttribute(Zones.QUEUE_ATTR, nil)
	player:SetAttribute(MatchLayer.KART_ATTR, "")
	player:SetAttribute(MatchLayer.VIEW_ATTR, "")
	-- Match clears this over its OWN roster at teardown, so a player who left the win screen early keeps
	-- it and every later cast is refused as "race-over".
	player:SetAttribute("AbilitiesLocked", nil)
	-- The boot screen warms streaming around this on the NEXT join, so a stale one aims at a dead arena.
	-- Match's own clear walks its roster, which releasePlayer has already dropped the leaver from.
	player:SetAttribute("MatchGridPos", nil)

	local character = player.Character
	local freshBody = false
	if not character then
		-- Reliably nil here, not an edge case: a rider's body is stowed while they are in a kart
		-- (PlayerRider) and the despawn's LoadCharacter is asynchronous.
		freshBody = true
		-- Started before the character wait, not after: serialised, a training exit pays for the avatar
		-- reload and THEN for the lobby streaming in, behind the same cover.
		prefetchLanding(player)
		local deadline = os.clock() + CHARACTER_WAIT
		repeat
			task.wait(0.1)
			character = player.Character
		until character or os.clock() > deadline or not player.Parent
	end

	if not character then
		-- NEVER LEAVE THE SCREEN UP: settleCover is fired by the landing, and there is no landing without
		-- a body, so returning silently here pins the transition cover over the lobby for good.
		warn(string.format("[LobbySpawnService] %s came home with no character after %ds — releasing the cover unplaced",
			player.Name, CHARACTER_WAIT))
		Import("ZoneService").settleCover(player)
		return
	end

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid.Sit = false
		local animator = humanoid:FindFirstChildOfClass("Animator")
		if animator then
			for _, track in animator:GetPlayingAnimationTracks() do
				track:Stop(0)
			end
		end
	end

	PlayerReset.apply(player)

	local rootInst = character:FindFirstChild("HumanoidRootPart")
	local root = if rootInst and rootInst:IsA("BasePart") then rootInst :: BasePart else nil
	-- The delay is for the caller's despawn: its unmount/weld teardown settles next frame and a pivot
	-- inside that one is stomped. A freshBody was LoadCharacter'd seconds ago, so it has nothing to wait
	-- for and paying the delay again is pure tail on every training exit.
	landInto(player, character, root, if freshBody then 0 else LobbySpawnService.PIVOT_DELAY,
		if freshBody then "returnToLobby(reloaded body)" else "returnToLobby")
end

-- Stream the area they are about to be looking at, which is NOT always the spawn: a spectator never moved
-- (returnToLobby never runs for them) and the lobby round their body was evicted, while a racer is 100k
-- studs out and on the way. Prefetching the wrong one is the hole they drop through.
function LobbySpawnService.prefetchHome(player: Player)
	local landing = lobbyLandingCFrame()
	if not landing then
		return
	end
	local at = landing.Position
	local rootInst = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
	if rootInst and rootInst:IsA("BasePart") then
		local here = (rootInst :: BasePart).Position
		-- Same daylight the stranding sweep runs on: inside it they are lobby-side and staying put.
		if (here - landing.Position).Magnitude <= STRANDED_STUDS then
			at = here
		end
	end
	-- Off-thread: streamAroundLanding yields, and the caller (MatchStreaming.reconcile) runs on a signal.
	task.spawn(streamAroundLanding, player, CFrame.new(at))
end

-- How far this rig-s root must sit above a floor to STAND on it. Shared because a hardcoded offset is
-- only ever right for a default avatar: a taller one is placed that far into the ground. Carries NO
-- landing clearance -- a caller that wants a drop adds its own.
function LobbySpawnService.restHeight(character: Model?): number
	return restHeight(character)
end

-- "No lobby spawn at all" (a reserved match server) is unanswerable, not a failure.
function LobbySpawnService.isHome(player: Player): boolean
	local character = player.Character
	local landing = if character then lobbyLandingCFrame(character) else nil
	if not character or not character.Parent or not landing then
		return true
	end
	-- Only being 250 studs out answers this one: sunk, falling or wandered are all still home.
	return landingState(character, landing) ~= "stranded"
end

-- The sweep that makes every route home best-effort: nothing upstream has to succeed. It catches both
-- strandings -- under the floor (a pivot onto geometry that had not streamed back in) and the horizontal
-- one, a player left on solid arena floor that no fall plane ever sees and nothing self-heals.
-- Only for players nobody else places: a kart in a match or in training has its own fall watchdog, and
-- two rescues fighting over one falling player is worse than either.
local VOID_CHECK_INTERVAL = 0.5
-- Well clear of FallenPartsDestroyHeight, so the catch happens while there is still a character to move.
local VOID_MARGIN_STUDS = 150

-- ESCALATION. A pivot is a REQUEST, and a missed kart weld, a client holding its own character, or a
-- floor that never streams all refuse it; each rung below is more forceful than the last.
-- The arena case costs two sweeps by design (detach, then place), so announcing earlier means every
-- ordinary catch warns. Comfortably under RELOAD_AFTER.
local ANNOUNCE_AFTER = 2
local RELOAD_AFTER = 6 -- rebuild the character: outlasts any hold on the old one
local REJOIN_AFTER = 25 -- send them back through the front door
local REJOIN_RETRY = 15 -- a refused teleport is not the end of it; the sweep IS the retry loop

local REASON_VOID = "fell out of the world on foot"
local REASON_ARENA = "was left behind in a match arena"

type Rescue = {
	why: string,
	since: number,
	announced: boolean,
	detached: boolean,
	reloaded: boolean,
	rejoinAt: number,
}

local function whereabouts(root: BasePart, landing: CFrame, since: number): string
	local at = root.Position
	return string.format("at (%.0f, %.0f, %.0f), %.0f studs from the lobby spawn, stuck for %.1fs",
		at.X, at.Y, at.Z, (at - landing.Position).Magnitude, os.clock() - since)
end

-- Despawn, never unmount: KartService's seat watchdog re-mounts any unseated driver within half a second,
-- and enough retries flag them to the Honeypot as a seat-escape cheat.
-- Lazy require: KartService pulls in most of the game and this is the rare path.
local function detachFromMatch(player: Player)
	local ok, err = pcall(function()
		local KartService = require(ServerScriptService.Services.KartService.Main) :: any
		local kart = KartService:GetKartModel(player)
		if kart then
			local kartId = tostring(kart:GetAttribute("KartId"))
			warn(`[LobbySpawnService] STRANDED: {player.Name} still held kart {kartId} outside every match layer; despawning it so the seat watchdog cannot re-mount them onto it`)
		end
		-- Called with or without a kart: a body welded to a destroyed seat still needs the reset half.
		KartService:DespawnFor(player)
	end)
	if not ok then
		warn(`[LobbySpawnService] STRANDED: could not despawn {player.Name}'s kart: {err}`)
	end
end

-- One record per stranding, not per catch; its presence is also what says a rung has been climbed.
local rescuing: { [Player]: Rescue } = {}

local RESCUE_ERROR_QUIET = 10
local lastRescueError = -math.huge

-- Survivable despite the no-respawn invariant only because ServerInit flattens StarterGui to top-level
-- ScreenGuis authored ResetOnSpawn = false (what /reset audits).
-- Off the sweep's thread: LoadCharacter yields, and one slow load must not stall the rescue.
local function reloadCharacter(player: Player)
	task.spawn(function()
		local ok, err = pcall(function()
			player:LoadCharacter()
		end)
		if not ok then
			warn(`[LobbySpawnService] STRANDED: LoadCharacter refused for {player.Name}: {err} -- the rejoin rung is what is left`)
		end
	end)
end

-- The last rung: nothing local can place them, so send them through the front door. Gated on
-- Kart_StrandRejoin, which is on unless something turns it off.
local function rejoinHome(player: Player)
	local placeId = MatchmakingConfig.HomePlaceId()
	if MatchmakingConfig.IsStudioSession() then
		warn(`[LobbySpawnService] STRANDED: {player.Name} is unplaceable, but Studio cannot teleport -- they stay put`)
		return
	end
	if workspace:GetAttribute("Kart_StrandRejoin") == false then
		warn(`[LobbySpawnService] STRANDED: {player.Name} is unplaceable and Kart_StrandRejoin is off; leaving them where they are`)
		return
	end
	warn(`[LobbySpawnService] STRANDED: REJOINING {player.Name} into place {placeId} as a last resort. They lose this server (and anything unsaved with it) but come back to a working session.`)
	task.spawn(function()
		Import("Analytics").markTeleport(player) -- a rescue is not a quit
		local ok, err = TeleportGuard.send(placeId, { player }, nil, "LobbySpawnService.rejoinHome (stranded)")
		if not ok then
			Import("Analytics").clearTeleport(player)
			warn(`[LobbySpawnService] STRANDED: rejoin refused for {player.Name}: {err} -- retrying in {REJOIN_RETRY}s while they stay stranded`)
		end
	end)
end

-- Why this player cannot be left where they are, or nil if they can.
local function strandedReason(root: BasePart, landing: CFrame): string?
	if root.Position.Y < workspace.FallenPartsDestroyHeight + VOID_MARGIN_STUDS then
		return REASON_VOID
	end
	if (root.Position - landing.Position).Magnitude > STRANDED_STUDS then
		return REASON_ARENA
	end
	return nil
end

-- A layer id whose match is gone is invisibility with no expiry, and it is the one state nothing else
-- clears: assertVisibleInLobby only runs on a landing place() refuses for exactly this value, and Match's
-- own clears are conditional. MatchManager's `active` is the authority -- written before a match claims
-- anyone, dropped only once teardown handed them back -- so an id it does not list is dead.
local GHOST_EVERY = 4 -- sweep ticks between checks
-- Long enough to sit out a handover: a teardown clears the id and a rematch writes its own over the top.
local GHOST_GRACE = 3
-- A teleport that is going to happen takes the player out of this server long before this.
local PENDING_GRACE = 45
-- Well past a LoadCharacter round-trip, so an ordinary respawn is never adopted.
local BODYLESS_GRACE = 10

local deadLayerSince: { [Player]: number } = {}
local pendingSince: { [Player]: number } = {}
local bodylessSince: { [Player]: number } = {}

-- True once the condition has held past `grace`; the record is dropped with the answer, so each
-- occurrence is fixed once rather than every tick.
local function heldFor(store: { [Player]: number }, player: Player, condition: boolean, grace: number): boolean
	if not condition then
		store[player] = nil
		return false
	end
	local since = store[player]
	if not since then
		store[player] = os.clock()
		return false
	end
	if os.clock() - since < grace then
		return false
	end
	store[player] = nil
	return true
end

local function sweepGhostState()
	local MatchManager = Import("MatchManager")
	-- A kart is a legitimate reason to have no body on EVERY layer, not just in a match: a rider is stowed
	-- for any kart with a seat, so reloading under a trainee or /cruise rider drops them out of it.
	-- Registry is a pure lookup, required here to keep KartService off this file's top.
	local KartRegistry = require(ServerScriptService.Services.KartService.Registry) :: any
	for _, player in Players:GetPlayers() do
		for _, attr in { MatchLayer.KART_ATTR, MatchLayer.VIEW_ATTR } do
			local id = player:GetAttribute(attr)
			local dead = typeof(id) == "string" and MatchLayer.isMatch(id) and not MatchManager:IsLive(id)
			-- One timer for both: they are written together and go stale together.
			if heldFor(deadLayerSince, player, dead, GHOST_GRACE) then
				warn(`[LobbySpawnService] {player.Name} still carries {attr} "{id}" for a match that ended - clearing it; they were invisible to every other player`)
				player:SetAttribute(attr, "")
			end
		end
		if heldFor(pendingSince, player, player:GetAttribute(TELEPORT_PENDING_ATTR) == true, PENDING_GRACE) then
			warn(`[LobbySpawnService] {player.Name} has been flagged as teleporting for {PENDING_GRACE}s and is still here - clearing it; they were invisible to every other player`)
			player:SetAttribute(TELEPORT_PENDING_ATTR, nil)
		end
		local bodyless = player.Character == nil
			and not MatchLayer.isMatch(player:GetAttribute(MatchLayer.KART_ATTR))
			and player:GetAttribute(TELEPORT_PENDING_ATTR) ~= true
			and KartRegistry.instByUserId(player.UserId) == nil
		if heldFor(bodylessSince, player, bodyless, BODYLESS_GRACE) then
			warn(`[LobbySpawnService] {player.Name} is in no match and has had no character for {BODYLESS_GRACE}s - reloading it; a stowed body was never handed back`)
			reloadCharacter(player)
		end
	end
end

local sweepTick = 0

local function watchForStrandedPlayers()
	while true do
		task.wait(VOID_CHECK_INTERVAL)
		sweepTick += 1
		if sweepTick % GHOST_EVERY == 0 then
			pcall(sweepGhostState)
		end
		local landing: CFrame? = nil
		for player in rescuing do
			if not player.Parent then
				rescuing[player] = nil
			end
		end
		for _, player in Players:GetPlayers() do
			-- Guarded per player, not per tick: an unprotected throw here ends the loop, and the rescue
			-- with it, for the life of the server. Rate-limited so a persistent thrower cannot bury the
			-- strandings at 2Hz.
			xpcall(function()
				local character = player.Character
				local rootInst = character and character:FindFirstChild("HumanoidRootPart")
				local root = if rootInst and rootInst:IsA("BasePart") then rootInst :: BasePart else nil
				-- A landing in flight is holding them on purpose (see landInto): mid-handover a racer is
				-- still 100k studs out with no match id, which is this sweep's exact stranded signature.
				if not (character and root) or not ownsPlacement(player) or inFlight[player] then
					rescuing[player] = nil
					return
				end
				-- PER PLAYER, never the tick-cached one: the characterless fallback assumes a default rig, and
				-- a taller avatar pivoted with it lands inside the deck.
				landing = lobbyLandingCFrame(character)
				if not landing then
					return
				end
				local why = strandedReason(root, landing)
				if not why then
					rescuing[player] = nil
					return
				end
				local r = rescuing[player]
				if not r then
					local since = os.clock()
					r = {
						why = why,
						since = since,
						announced = false,
						detached = false,
						reloaded = false,
						rejoinAt = since + REJOIN_AFTER,
					}
					rescuing[player] = r
				elseif r.why ~= why then
					-- Same stranding, new symptom (a stalled landing that has started falling). Keep
					-- `since` -- the escalation clock measures how long they have been stuck, not how long
					-- they have been stuck in one particular way. Only worth saying out loud once the
					-- stranding itself has been, or the change is news about something never reported.
					r.why = why
					if r.announced then
						warn(`[LobbySpawnService] STRANDED: {player.Name} now {why}, {whereabouts(root, landing, r.since)}; still recovering`)
					end
				end
				if not r.announced and os.clock() - r.since >= ANNOUNCE_AFTER then
					r.announced = true
					warn(`[LobbySpawnService] STRANDED: {player.Name} {r.why}, {whereabouts(root, landing, r.since)}; still not placed`)
				end
				-- The arena case only. A lobby-side fall is nobody's wreckage: a /cruise rider goes down
				-- holding a kart that is legitimately theirs, and KartService's own fall watchdog is what
				-- puts THAT back. Nothing 20k studs out belongs to a player who is in no match.
				if r.why == REASON_ARENA and not r.detached then
					r.detached = true
					detachFromMatch(player)
					-- No pivot on this tick: the unmount settles a frame later and one issued inside the
					-- same frame is stomped (Match's teardown sleeps 0.15s for exactly this). The next
					-- sweep is 0.5s out, which is longer than that wait -- so let it place them rather
					-- than blocking the rescue thread here.
					return
				end
				place(player, character :: Model, root, landing, "stranded-sweep")

				local stuckFor = os.clock() - r.since
				if not r.reloaded and stuckFor > RELOAD_AFTER then
					r.reloaded = true
					warn(`[LobbySpawnService] STRANDED: {player.Name} has resisted {RELOAD_AFTER}s of lobby pivots, {whereabouts(root, landing, r.since)}; RELOADING THEIR CHARACTER. That re-copies any ScreenGui still authored ResetOnSpawn = true and orphans the controller holding it -- run /reset on them if a HUD looks dead afterwards.`)
					reloadCharacter(player)
				elseif r.reloaded and os.clock() >= r.rejoinAt then
					r.rejoinAt = os.clock() + REJOIN_RETRY
					warn(`[LobbySpawnService] STRANDED: {player.Name} outlived a character reload and is STILL {r.why}, {whereabouts(root, landing, r.since)}; nothing local can place them`)
					rejoinHome(player)
				end
			end, function(err)
				if os.clock() - lastRescueError > RESCUE_ERROR_QUIET then
					lastRescueError = os.clock()
					warn(`[LobbySpawnService] rescue check failed for {player.Name}: {err}`)
				end
			end)
		end
	end
end

-- For /void, which drops a character under the world to prove the catch above still fires. Exposed
-- rather than duplicated: a test that carries its own copy of the plane passes while the real one moves.
function LobbySpawnService.voidRescueY(): number
	return workspace.FallenPartsDestroyHeight + VOID_MARGIN_STUDS
end

function LobbySpawnService.lobbyLanding(): CFrame?
	return lobbyLandingCFrame()
end

-- Whether the on-foot rescue is the one that would catch this player, or somebody else owns where they
-- stand (a kart in a match or in training has its own fall watchdog on its own map-relative plane).
function LobbySpawnService.ownsPlacement(player: Player): boolean
	return ownsPlacement(player)
end

function LobbySpawnService:Init()
	lobbySpawn = findLobbySpawn()
	if not lobbySpawn then
		warn("[LobbySpawnService] no LobbySpawnLocation/SpawnLocation in Workspace; players land at world origin")
	end
end

function LobbySpawnService:Start()
	Players.PlayerAdded:Connect(bind)
	Players.PlayerRemoving:Connect(function(player)
		local conn = aliveConns[player]
		if conn then
			conn:Disconnect()
		end
		-- EVERY player-keyed table here, not just the connection one. A table with a Player as its KEY
		-- pins that Player, its Character and its 10k-instance PlayerGui for the life of the server, and
		-- nothing about a leaver clears the other two: `inFlight` survives a player who quits mid-landing
		-- (its thread is waiting on a WaitForChild that will never return), `rescuing` survives one who
		-- quits while stranded. Found in Studio's unparented-instance view, which listed retained Player
		-- objects and named this file's line 340 closure as the path holding them.
		aliveConns[player] = nil
		inFlight[player] = nil
		rescuing[player] = nil
		deadLayerSince[player] = nil
		pendingSince[player] = nil
		bodylessSince[player] = nil
	end)
	for _, p in Players:GetPlayers() do
		bind(p)
	end
	task.spawn(watchForStrandedPlayers)
end

return LobbySpawnService
