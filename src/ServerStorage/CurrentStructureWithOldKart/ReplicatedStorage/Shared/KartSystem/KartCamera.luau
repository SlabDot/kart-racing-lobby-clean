--@title: kart_camera
--@author: wharkk
--@date: 04/20/26
--[[@description:
	Chase camera that sits behind and slightly above the kart while the local
	player is driving. Rolls a little when the driver steers at speed to sell
	the lean.

	USAGE:
		local cam = KartCamera.new()
		cam:Attach(body: BasePart, seat: VehicleSeat, stats: table): ()
		cam:Detach(): ()
]]

local RunService = game:GetService("RunService")

local KartCamera = {}
KartCamera.__index = KartCamera

function KartCamera.new()
	return setmetatable({
		_conn = nil,
		_body = nil,
		_seat = nil,
		_stats = nil,
		_currentCFrame = nil,
		_originalCameraType = nil,
	}, KartCamera)
end

function KartCamera:Attach(body, seat, stats)
	self:Detach()
	self._body = body
	self._seat = seat
	self._stats = stats

	local camera = workspace.CurrentCamera
	self._originalCameraType = camera.CameraType
	camera.CameraType = Enum.CameraType.Scriptable
	self._currentCFrame = camera.CFrame

	self._conn = RunService.RenderStepped:Connect(function()
		self:_step(camera)
	end)
end

function KartCamera:_step(camera)
	local body = self._body
	local seat = self._seat
	if not body or not body.Parent or not seat or not seat.Parent then
		self:Detach()
		return
	end

	local stats = self._stats
	local seatCF = seat.CFrame
	local speed = body:GetAttribute("Speed") or 0
	local speedFactor = math.clamp(math.abs(speed) / stats.MaxSpeed, 0, 1)

	local anchor = seatCF.Position - seatCF.LookVector * stats.CameraDistance + Vector3.new(0, stats.CameraHeight, 0)
	local lookTarget = seatCF.Position + seatCF.LookVector * 6

	local goal = CFrame.lookAt(anchor, lookTarget)

	local steer = body:GetAttribute("SteerSmoothed") or 0
	local roll = -steer * stats.CameraTilt * speedFactor
	goal = goal * CFrame.Angles(0, 0, roll)

	self._currentCFrame = self._currentCFrame:Lerp(goal, stats.CameraLerpAlpha)
	camera.CFrame = self._currentCFrame
end

function KartCamera:Detach()
	if self._conn then
		self._conn:Disconnect()
		self._conn = nil
	end
	
	local camera = workspace.CurrentCamera
	if camera and self._originalCameraType then
		camera.CameraType = self._originalCameraType
	end
	
	self._body = nil
	self._seat = nil
	self._stats = nil
end

return KartCamera
