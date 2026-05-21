--!nonstrict
-- Char/Spectate: dead-player camera control with two modes:
--   FreeCam — RenderStepped WASD/mouse fly using CameraType.Scriptable
--   Cycle   — chase a target Player's HumanoidRootPart; :next/:prev iterate
-- Both auto-stop when LocalPlayer's character respawns and fire `Ended`.
--
-- local Spectate = require(Packages.Char.Spectate)
-- local s = Spectate.start({ mode = "FreeCam" })
-- local s = Spectate.start({ mode = "Cycle", targets = function() return Players:GetPlayers() end })
-- s:next(); s:prev(); s:stop()
-- Spectate.Ended:Connect(function() end)

local Players       = game:GetService("Players")
local RunService    = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Signal   = require(script.Parent.Parent.Parent.Signal)
local Maid     = require(script.Parent.Parent.Parent.Maid)
local CameraFX = require(script.Parent.Parent.Parent.CameraFX)

local Spectate = {}
Spectate.Ended = Signal.new()

local FLY_SPEED = 60
local CYCLE_DISTANCE = 14

local active

local Session = {}
Session.__index = Session

local function getCamera(): Camera?
	return workspace.CurrentCamera
end

local function newSession(opts)
	opts = opts or {}
	local cam = getCamera()
	local self = setmetatable({
		_mode = opts.mode or "FreeCam",
		_targets = opts.targets,
		_index = 1,
		_maid = Maid.new(),
		_prevCameraType = cam and cam.CameraType,
		_prevCameraSubject = cam and cam.CameraSubject,
		_keys = {},
	}, Session)

	if cam then cam.CameraType = Enum.CameraType.Scriptable end

	if self._mode == "FreeCam" then
		self:_startFreeCam()
	else
		self:_startCycle()
	end

	-- Respawn auto-stop
	local lp = Players.LocalPlayer
	if lp then
		self._maid:Give(lp.CharacterAdded:Connect(function()
			self:stop()
		end))
	end

	return self
end

function Session:_startFreeCam()
	local cam = getCamera(); if not cam then return end
	self._maid:Give(UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		self._keys[input.KeyCode] = true
	end))
	self._maid:Give(UserInputService.InputEnded:Connect(function(input)
		self._keys[input.KeyCode] = nil
	end))

	self._maid:Give(RunService.RenderStepped:Connect(function(dt)
		local c = getCamera(); if not c then return end
		local move = Vector3.zero
		if self._keys[Enum.KeyCode.W] then move += Vector3.new(0, 0, -1) end
		if self._keys[Enum.KeyCode.S] then move += Vector3.new(0, 0,  1) end
		if self._keys[Enum.KeyCode.A] then move += Vector3.new(-1, 0, 0) end
		if self._keys[Enum.KeyCode.D] then move += Vector3.new( 1, 0, 0) end
		if self._keys[Enum.KeyCode.E] then move += Vector3.new(0,  1, 0) end
		if self._keys[Enum.KeyCode.Q] then move += Vector3.new(0, -1, 0) end
		if move.Magnitude > 0 then
			c.CFrame = c.CFrame * CFrame.new(move.Unit * FLY_SPEED * dt)
		end
		-- Mouse-look via Roblox's default right-mouse behavior is unavailable
		-- in Scriptable; apply MouseDelta when the right button is held.
		if UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2) then
			local d = UserInputService:GetMouseDelta()
			c.CFrame = c.CFrame * CFrame.Angles(0, -math.rad(d.X * 0.3), 0)
			c.CFrame = c.CFrame * CFrame.Angles(-math.rad(d.Y * 0.3), 0, 0)
		end
	end))
end

function Session:_currentTarget(): Model?
	if type(self._targets) ~= "function" then return nil end
	local list = self._targets() or {}
	if #list == 0 then return nil end
	self._index = ((self._index - 1) % #list) + 1
	local entry = list[self._index]
	if typeof(entry) == "Instance" and entry:IsA("Player") then
		return entry.Character
	elseif typeof(entry) == "Instance" then
		return entry
	end
	return nil
end

function Session:_startCycle()
	self._maid:Give(RunService.RenderStepped:Connect(function()
		local cam = getCamera(); if not cam then return end
		local target = self:_currentTarget()
		local root = target and target:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") then
			local look = root.CFrame.LookVector
			cam.CFrame = CFrame.new(root.Position - look * CYCLE_DISTANCE + Vector3.new(0, 4, 0), root.Position)
		end
	end))
end

function Session:next()
	self._index += 1
	-- snap to new target with a brief cinematic glide
	local target = self:_currentTarget()
	local root = target and target:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		local look = root.CFrame.LookVector
		local cf = CFrame.new(root.Position - look * CYCLE_DISTANCE + Vector3.new(0, 4, 0), root.Position)
		CameraFX.lerpTo(cf, 0.4, "Quad")
	end
end

function Session:prev()
	self._index = math.max(1, self._index - 1)
	self:next()  -- reuse glide path
	self._index = math.max(1, self._index - 1)
end

function Session:stop()
	if active ~= self then return end
	active = nil
	local cam = getCamera()
	if cam then
		cam.CameraType = self._prevCameraType or Enum.CameraType.Custom
		if self._prevCameraSubject then cam.CameraSubject = self._prevCameraSubject end
	end
	self._maid:Destroy()
	Spectate.Ended:Fire()
end

Session.Destroy = Session.stop

function Spectate.start(opts)
	if active then active:stop() end
	active = newSession(opts)
	return active
end

function Spectate.current() return active end

return Spectate
