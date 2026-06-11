--!strict
--@title: WrongWayController
--[[@description:
	"⚠ WRONG WAY" indicator for racers driving against the track direction.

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
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Shared
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)

local MIN_CHECKPOINTS = 3
local SAMPLE_INTERVAL = 0.15
local MIN_SPEED = 8           -- studs/s of horizontal movement before judging direction
local WRONG_DOT = -0.3        -- movement·trackDir below this counts as "against the track"
local FORWARD_DOT = 0.1       -- above this clears the warning immediately
local WRONG_TIME = 0.9        -- sustained seconds against the track before the banner shows

local WrongWayController = {}

local player = Players.LocalPlayer
local gui: ScreenGui
local label: TextLabel

local racing = false
local checkpoints: { Vector3 } = {}
local lastPos: Vector3? = nil
local wrongTimer = 0
local flashConn: RBXScriptConnection? = nil

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "WrongWay"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 60
	gui.Parent = player:WaitForChild("PlayerGui")

	label = Instance.new("TextLabel")
	label.AnchorPoint = Vector2.new(0.5, 0)
	label.Position = UDim2.new(0.5, 0, 0.3, 0)
	label.Size = UDim2.new(0, 600, 0, 64)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.GothamBlack
	label.TextSize = 48
	label.TextColor3 = Color3.fromRGB(255, 70, 70)
	label.TextStrokeTransparency = 0.3
	label.Text = "⚠ WRONG WAY"
	label.Visible = false
	label.Parent = gui
end

local function setWarning(on: boolean)
	if on and not label.Visible then
		label.Visible = true
		local t0 = os.clock()
		flashConn = RunService.RenderStepped:Connect(function()
			label.TextTransparency = if (os.clock() - t0) % 0.6 < 0.3 then 0 else 0.55
		end)
	elseif not on and label.Visible then
		label.Visible = false
		if flashConn then
			flashConn:Disconnect()
			flashConn = nil
		end
	end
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
	buildGui()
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
