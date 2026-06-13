--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: WrongWayController
--[[@description:
	"⚠ WRONG WAY" indicator for racers driving against the track direction.

	The VISUAL is routed through the shared Notice system (Notice.setWarning); this
	controller owns no GUI — it only decides when the warning is on/off, and Notice
	owns the flashing label. A missing Notice GUI disables the warning gracefully.

	Direction data comes from the map's OPTIONAL GameLogic.Checkpoints folder:
	BaseParts named Checkpoint1..CheckpointN laid along the track in racing order
	(MapService scrubs their collision/visibility at load). On maps without
	checkpoints — or with fewer than MIN_CHECKPOINTS — the controller is dormant.

	Detection is local-only and forgiving: every SAMPLE_INTERVAL it compares the
	local kart's horizontal movement to the track direction at the nearest
	checkpoint (toward the next one). Sustained opposite movement above a speed
	floor for WRONG_TIME seconds shows the flashing banner; moving with the track
	(or stopping) hides it. No server involvement, purely advisory UX.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Shared
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local Notice = require(script.Parent:WaitForChild("Notice"))

local MIN_CHECKPOINTS = 3
local SAMPLE_INTERVAL = 0.15
local MIN_SPEED = 8           -- studs/s of horizontal movement before judging direction
local WRONG_DOT = -0.3        -- movement·trackDir below this counts as "against the track"
local FORWARD_DOT = 0.1       -- above this clears the warning immediately
local WRONG_TIME = 0.9        -- sustained seconds against the track before the banner shows

local WrongWayController = {}

local player = Players.LocalPlayer

local racing = false
local checkpoints: { Vector3 } = {}
local lastPos: Vector3? = nil
local wrongTimer = 0

-- Show/hide the wrong-way warning via the shared Notice system, which owns the
-- flashing label. A missing Notice GUI just no-ops.
local function setWarning(on: boolean)
	Notice.setWarning(on)
end

-- Pull ordered Checkpoint1..N world positions from the live map; {} when the
-- map ships none (controller stays dormant for the round).
local function loadCheckpoints(): { Vector3 }
	local currentMap = workspace:FindFirstChild("CurrentMap")
	local map = currentMap and currentMap:FindFirstChildOfClass("Model")
	local gameLogic = map and map:FindFirstChild("GameLogic")
	local folder = gameLogic and gameLogic:FindFirstChild("Checkpoints")
	if not folder then
		return {}
	end
	local byIndex: { [number]: Vector3 } = {}
	for _, child in folder:GetChildren() do
		if child:IsA("BasePart") then
			local idx = tonumber(child.Name:match("^Checkpoint(%d+)$"))
			if idx then
				byIndex[idx] = child.Position
			end
		end
	end
	local ordered: { Vector3 } = {}
	local i = 1
	while byIndex[i] do
		ordered[i] = byIndex[i]
		i += 1
	end
	return ordered
end

local function findLocalKart(): Model?
	local kartsFolder = workspace:FindFirstChild("Karts")
	if not kartsFolder then return nil end
	for _, kart in kartsFolder:GetChildren() do
		if kart:IsA("Model") and kart:GetAttribute("OwnerUserId") == player.UserId then
			return kart
		end
	end
	return nil
end

-- Track direction at world position `pos`: from the nearest checkpoint toward
-- the next one (wrapping), flattened to the XZ plane.
local function trackDirAt(pos: Vector3): Vector3?
	local n = #checkpoints
	local bestIdx, bestDist = 1, math.huge
	for i, cp in checkpoints do
		local dx = cp.X - pos.X
		local dz = cp.Z - pos.Z
		local d = dx * dx + dz * dz
		if d < bestDist then
			bestDist = d
			bestIdx = i
		end
	end
	local a = checkpoints[bestIdx]
	local b = checkpoints[(bestIdx % n) + 1]
	local dir = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
	if dir.Magnitude < 1e-3 then
		return nil
	end
	return dir.Unit
end

local function sample()
	local kart = findLocalKart()
	local pivot = kart and kart:GetPivot()
	if not pivot then
		lastPos = nil
		setWarning(false)
		return
	end
	local pos = pivot.Position
	local prev = lastPos
	lastPos = pos
	if not prev then
		return
	end

	local move = Vector3.new(pos.X - prev.X, 0, pos.Z - prev.Z)
	local speed = move.Magnitude / SAMPLE_INTERVAL
	-- Teleport (fall rescue / unstuck / respawn): direction is meaningless this
	-- sample, so re-anchor instead of judging it.
	if speed > 150 then
		wrongTimer = 0
		setWarning(false)
		return
	end
	if speed < MIN_SPEED then
		-- Idle/slow: not "wrong way", just decay the timer.
		wrongTimer = math.max(0, wrongTimer - SAMPLE_INTERVAL)
		if wrongTimer == 0 then
			setWarning(false)
		end
		return
	end

	local dir = trackDirAt(pos)
	if not dir then
		return
	end
	local dot = (move / move.Magnitude):Dot(dir)
	if dot < WRONG_DOT then
		wrongTimer += SAMPLE_INTERVAL
		if wrongTimer >= WRONG_TIME then
			setWarning(true)
		end
	elseif dot > FORWARD_DOT then
		wrongTimer = 0
		setWarning(false)
	end
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then return end
	if payload.phase == Enums.Phase.Racing then
		checkpoints = loadCheckpoints()
		if #checkpoints < MIN_CHECKPOINTS then
			checkpoints = {}
		end
		racing = #checkpoints > 0
		lastPos = nil
		wrongTimer = 0
	else
		racing = false
		wrongTimer = 0
		setWarning(false)
	end
end

function WrongWayController:Init()
end

function WrongWayController:Start()
	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
	task.spawn(function()
		while true do
			task.wait(SAMPLE_INTERVAL)
			if racing then
				sample()
			end
		end
	end)
end

return WrongWayController
