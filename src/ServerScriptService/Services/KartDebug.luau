--!strict
--@title: KartDebug
--@author: wharkk
--@date: 05/19/26
--[[@description:
	Debug helper for studying kart-to-kart collisions. Spawns dummy
	karts that share the player kart pipeline (template clone, anchored
	Body tagged Kart, welded overlap probe, broad-phase + integrator
	bump response) but skip the Player + Seat + input-buffer plumbing.
	Their input is produced each fixedStep by a behavior callback
	(idle, straight, circle, or a caller-supplied function).

	Spawned dummies replicate visually for free via anchored-part
	replication. They appear in clients' worlds at the server-driven
	CFrame, no snapshot wire needed.

	Surface: _G.KartDebug is set in :Start() for command-bar use.
	Examples:
		_G.KartDebug.Spawn()                              -- Default kart, idle, 20 studs ahead of first player
		_G.KartDebug.Spawn("Heavy", "ahead 25", "idle")
		_G.KartDebug.Spawn("Default", "left 8",  "straight")
		_G.KartDebug.Spawn("Default", "behind 30", "circle", "Wharkk")
		_G.KartDebug.List()
		_G.KartDebug.Despawn(2)
		_G.KartDebug.DespawnAll()
]]

local Players = game:GetService("Players")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local KartConfigs = require(ReplicatedStorage.Shared.Kart.KartConfigs)

local KartService = require(script.Parent.KartService)

local KartDebug = {}

local DEFAULT_DISTANCE = 20
local DEFAULT_KART_ID = "Default"

local function idleInput(_state, _tick)
	return { tick = 0, steer = 0, throttle = false, brake = false, drift = false }
end

local function straightInput(_state, _tick)
	return { tick = 0, steer = 0, throttle = true, brake = false, drift = false }
end

local function circleInput(_state, _tick)
	return { tick = 0, steer = 0.6, throttle = true, brake = false, drift = false }
end

local Behaviors: { [string]: any } = {
	idle = idleInput,
	straight = straightInput,
	circle = circleInput,
}

local function resolveBehavior(behavior: any): any?
	if type(behavior) == "function" then return behavior end
	if type(behavior) == "string" then return Behaviors[behavior] end
	return Behaviors.idle
end

local function resolveTargetPlayer(playerName: string?): Player?
	if playerName then
		local lower = string.lower(playerName)
		for _, p in Players:GetPlayers() do
			if string.lower(p.Name) == lower or string.lower(p.DisplayName) == lower then
				return p
			end
		end
		return nil
	end
	-- No name given: pick the first connected player.
	return Players:GetPlayers()[1]
end

-- Parses "ahead", "ahead 25", "left 8", etc. Returns direction word and
-- distance in studs. Defaults to 20 studs when distance is omitted.
local function parseRelativeSpec(spec: string): (string, number)
	spec = string.lower(spec)
	local word, distStr = string.match(spec, "^(%a+)%s*(%-?%d*%.?%d*)$")
	local direction = word or spec
	local dist = tonumber(distStr or "") or DEFAULT_DISTANCE
	return direction, dist
end

-- Resolves a relative spawn spec to a world CFrame. The dummy's yaw
-- depends on the spec:
--   ahead   -> face back toward player (head-on collision setup)
--   behind  -> face same direction as player (rear-end setup)
--   left    -> face same direction as player (side-by-side, side-swipe)
--   right   -> same
local function resolveSpawnCFrame(targetPlayer: Player, spec: string): CFrame?
	local char = targetPlayer.Character
	if not char then return nil end
	local hrp = char:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hrp then return nil end

	local origin = hrp.CFrame
	local direction, dist = parseRelativeSpec(spec)

	-- Player yaw, derived from LookVector flattened into the XZ plane.
	-- Matches the convention used by Tick.initialState so the dummy's
	-- starting state aligns with the visual model orientation.
	local look = origin.LookVector
	local playerYaw = math.atan2(-look.X, -look.Z)

	local offset: Vector3
	local dummyYaw: number
	if direction == "ahead" or direction == "front" then
		offset = look * dist
		dummyYaw = playerYaw + math.pi
	elseif direction == "behind" or direction == "back" then
		offset = -look * dist
		dummyYaw = playerYaw
	elseif direction == "left" then
		offset = -origin.RightVector * dist
		dummyYaw = playerYaw
	elseif direction == "right" then
		offset = origin.RightVector * dist
		dummyYaw = playerYaw
	else
		warn(string.format("[KartDebug] unknown direction %q (use ahead/behind/left/right)", direction))
		return nil
	end

	local pos = origin.Position + offset
	return CFrame.new(pos) * CFrame.fromOrientation(0, dummyYaw, 0)
end

local function resolveDefaultSpawnCFrame(targetPlayer: Player): CFrame?
	local char = targetPlayer.Character
	if not char then return nil end
	local hrp = char:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hrp then return nil end

	local origin = hrp.CFrame
	local look = origin.LookVector
	local playerYaw = math.atan2(-look.X, -look.Z)
	local index = #KartService.ListDummies()
	local lane = (index % 5) - 2
	local row = math.floor(index / 5)
	local pos = origin.Position + look * (DEFAULT_DISTANCE + row * 10) + origin.RightVector * (lane * 8)
	return CFrame.new(pos) * CFrame.fromOrientation(0, playerYaw + math.pi, 0)
end

function KartDebug.Spawn(kartId: string?, where: string?, behavior: any?, playerName: string?): number?
	kartId = kartId or DEFAULT_KART_ID
	if not KartConfigs.exists(kartId :: string) then
		warn(string.format("[KartDebug] unknown kartId %q", kartId))
		return nil
	end

	local targetPlayer = resolveTargetPlayer(playerName)
	if not targetPlayer then
		if playerName then
			warn(string.format("[KartDebug] no player found matching %q", playerName))
		else
			warn("[KartDebug] no players in the server; pass an explicit CFrame via SpawnAt")
		end
		return nil
	end

	local cframe = if where == nil then resolveDefaultSpawnCFrame(targetPlayer) else resolveSpawnCFrame(targetPlayer, where)
	if not cframe then return nil end

	local behaviorFn = resolveBehavior(behavior)
	if not behaviorFn then
		warn(string.format("[KartDebug] unknown behavior %q (use idle/straight/circle or a function)", tostring(behavior)))
		return nil
	end

	local id = KartService.SpawnDummy(kartId :: string, cframe, behaviorFn)
	if id then
		print(string.format("[KartDebug] spawned dummy %d (kart=%s, where=%s relative to %s, behavior=%s)",
			id, kartId, where or "ahead", targetPlayer.Name, tostring(behavior or "idle")))
	end
	return id
end

-- Bypass the relative-position parsing for full-control spawning.
function KartDebug.SpawnAt(kartId: string, cframe: CFrame, behavior: any?): number?
	if not KartConfigs.exists(kartId) then
		warn(string.format("[KartDebug] unknown kartId %q", kartId))
		return nil
	end
	local behaviorFn = resolveBehavior(behavior)
	if not behaviorFn then
		warn(string.format("[KartDebug] unknown behavior %q", tostring(behavior)))
		return nil
	end
	local id = KartService.SpawnDummy(kartId, cframe, behaviorFn)
	if id then
		print(string.format("[KartDebug] spawned dummy %d at explicit CFrame (kart=%s, behavior=%s)",
			id, kartId, tostring(behavior or "idle")))
	end
	return id
end

function KartDebug.Despawn(id: number)
	local ok = KartService.DespawnDummy(id)
	print(string.format("[KartDebug] despawn %d -> %s", id, tostring(ok)))
end

function KartDebug.DespawnAll()
	local ids = KartService.ListDummies()
	for _, id in ids do
		KartService.DespawnDummy(id)
	end
	print(string.format("[KartDebug] cleared %d dummy(s)", #ids))
end

function KartDebug.List()
	local ids = KartService.ListDummies()
	if #ids == 0 then
		print("[KartDebug] no dummies")
		return
	end
	for _, id in ids do
		print(string.format("  dummy %d", id))
	end
end

function KartDebug:Init() end

function KartDebug:Start()
	_G.KartDebug = KartDebug
	print("[KartDebug] _G.KartDebug ready; type _G.KartDebug.Spawn() in the command bar")
end

return KartDebug
