--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: CheckpointArrowController
--[[@description:
	A "this way" guide arrow for lost / AFK drivers. Points toward the racer's NEXT required
	checkpoint (server-authoritative `nextCp` from RacePositions), or the finish line once all
	gates are cleared. The arrow rotates relative to the CAMERA (up = straight ahead, right =
	turn right, down = it's behind you) and turns red when the target is behind — complements
	the WrongWay warning. Drives the authored StarterGui.CheckpointArrow (Root > Arrow);
	missing GUI just disables it. Shown only during the Racing phase.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Network = require(Shared:WaitForChild("Network"))
local Enums = require(Shared:WaitForChild("Enums"))
local HudScale = require(script.Parent:WaitForChild("HudScale"))

local CheckpointArrowController = {}

local AHEAD = Color3.fromRGB(255, 220, 60)
local BEHIND = Color3.fromRGB(255, 90, 80)

local AFK_SPEED = 8 -- below this (studs/s) the kart counts as idle/stuck
local AFK_TIME = 2.5 -- ...and the arrow appears once it's been idle this long

local player = Players.LocalPlayer
local gui: ScreenGui? = nil
local arrow: TextLabel? = nil
local racing = false
local nextCp = 1
local checkpoints: { Vector3 } = {}
local finishPos: Vector3? = nil
local slowSince: number? = nil -- when the kart started idling (nil = moving)

-- Ordered checkpoint positions + finish from the loaded map (Workspace.CurrentMap).
local function loadTargets()
	checkpoints = {}
	finishPos = nil
	local cm = Workspace:FindFirstChild("CurrentMap")
	if not cm then return end
	local gl = cm:FindFirstChild("GameLogic", true)
	if not gl then return end
	local cpFolder = gl:FindFirstChild("Checkpoints")
	if cpFolder then
		local byIdx: { [number]: Vector3 } = {}
		for _, c in ipairs(cpFolder:GetChildren()) do
			if c:IsA("BasePart") then
				local i = tonumber(c.Name:match("^Checkpoint(%d+)$"))
				if i then byIdx[i] = c.Position end
			end
		end
		local i = 1
		while byIdx[i] do
			checkpoints[i] = byIdx[i]
			i += 1
		end
	end
	local lap = gl:FindFirstChild("LapDetection")
	if lap and lap:IsA("BasePart") then
		finishPos = lap.Position
	end
end

local function localKart(): Model?
	local folder = Workspace:FindFirstChild("Karts")
	if not folder then return nil end
	for _, kart in ipairs(folder:GetChildren()) do
		if kart:IsA("Model") and kart:GetAttribute("OwnerUserId") == player.UserId then
			return kart
		end
	end
	return nil
end

function CheckpointArrowController:Init()
	local pg = player:WaitForChild("PlayerGui")
	gui = pg:WaitForChild("CheckpointArrow", 10) :: ScreenGui?
	if not gui then
		warn("[CheckpointArrow] StarterGui.CheckpointArrow missing; arrow disabled")
		return
	end
	local root = gui:FindFirstChild("Root")
	arrow = root and root:FindFirstChild("Arrow") :: TextLabel?
	if root and root:IsA("GuiObject") then
		HudScale.attach(root, { min = 0.7, max = 1.0 })
	end
	gui.Enabled = false
end

function CheckpointArrowController:Start()
	if not (gui and arrow) then
		return
	end

	Network.OnClientEvent("RoundPhase"):Connect(function(payload)
		local phase = type(payload) == "table" and payload.phase
		racing = phase == Enums.Phase.Racing
		if racing then
			task.wait(0.2) -- let CurrentMap finish cloning in
			loadTargets()
			nextCp = 1
		end
		if gui then gui.Enabled = racing end
	end)

	Network.OnClientEvent("RacePositions"):Connect(function(payload)
		if type(payload) ~= "table" or type(payload.order) ~= "table" then return end
		for _, e in ipairs(payload.order) do
			if type(e) == "table" and e.userId == player.UserId then
				nextCp = tonumber(e.nextCp) or nextCp
				break
			end
		end
	end)

	RunService.RenderStepped:Connect(function()
		if not (racing and arrow) then return end
		local kart = localKart()
		local body = kart and kart:FindFirstChild("Body")
		local cam = Workspace.CurrentCamera
		if not (kart and body and body:IsA("BasePart") and cam) then
			arrow.Visible = false
			slowSince = nil
			return
		end
		-- Only guide when AFK / stuck: hide while the kart is moving.
		local now = os.clock()
		local rawSpeed = kart:GetAttribute("Speed")
		local speed = if typeof(rawSpeed) == "number" then rawSpeed else body.AssemblyLinearVelocity.Magnitude
		if speed >= AFK_SPEED then
			slowSince = nil
			arrow.Visible = false
			return
		end
		if slowSince == nil then slowSince = now end
		if now - slowSince < AFK_TIME then
			arrow.Visible = false
			return
		end
		local pos = body.Position
		local n = #checkpoints
		local target = if n > 0 and nextCp <= n then checkpoints[nextCp] else finishPos
		if not target then
			arrow.Visible = false
			return
		end
		local dir = target - pos
		dir = Vector3.new(dir.X, 0, dir.Z)
		local camF = cam.CFrame.LookVector
		camF = Vector3.new(camF.X, 0, camF.Z)
		if dir.Magnitude < 1e-3 or camF.Magnitude < 1e-3 then
			arrow.Visible = false
			return
		end
		dir = dir.Unit
		camF = camF.Unit
		local camR = cam.CFrame.RightVector
		camR = Vector3.new(camR.X, 0, camR.Z).Unit
		-- angle of the target relative to where the camera looks: 0 = ahead, +90 = right.
		local ang = math.atan2(dir.X * camR.X + dir.Z * camR.Z, dir.X * camF.X + dir.Z * camF.Z)
		arrow.Rotation = math.deg(ang)
		arrow.TextColor3 = if math.abs(ang) > math.rad(110) then BEHIND else AHEAD
		arrow.Visible = true
	end)
end

return CheckpointArrowController
