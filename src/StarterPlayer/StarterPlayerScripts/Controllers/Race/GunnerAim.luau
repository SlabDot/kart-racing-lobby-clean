--!strict
--@title: GunnerAim
--[[@description:
	Aiming for the back-seat RPG rider (GunnerController owns the button, GunnerService the ride):
	the over-the-shoulder camera, the mouse/touch/stick look, and the pose every client draws the
	gunner in. Helper module -- no lifecycle, required on demand.

	Aim is kept KART-LOCAL (yaw 0 = straight out the back, the authored seat pose) so the same two
	numbers drive the camera here, the relayed pose on every other client, and the direction the
	rocket leaves on -- and so a 12 Hz sample still lands on the right heading after the kart has
	turned under it.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local Karts = require(Shared.Abilities.Util.Karts)
local MathUtil = require(Shared.Kart.Util.MathUtil)
local GunnerConfig = require(ReplicatedStorage.Config.GunnerConfig)

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local CameraKit = Import("CameraKit")
local InputMode = Import("InputMode")
local Conns = Import("Conns")

local GunnerAim = {}

local player = Players.LocalPlayer
local CAM_OWNER = "GunnerRide"
local CAM_BIND = "GunnerAimCamera"
local POSE_BIND = "GunnerAimPose"
local MIN_PITCH = math.rad(GunnerConfig.MinPitchDeg)
local MAX_PITCH = math.rad(GunnerConfig.MaxPitchDeg)
local AIM_EPSILON = math.rad(0.4)
local AIM_KEEPALIVE = 0.5
local ANCHOR_LIFT = 1.6 -- eye-ish height above the seat point; the camera orbits this, not the body
local LOOK_STUDS = 60 -- where the crosshair converges on the aim ray

local activeDriverId: number? = nil
local yawTarget, pitchTarget = 0, 0
local yaw, pitch = 0, 0
local padVec = Vector2.zero
local touchInput: InputObject? = nil
local conns: { RBXScriptConnection } = {}
local savedMouseIcon = true
local mouseTaken = false
-- Latched cursor release. UnlockKey is hold-to-unlock, which is fine for one click and useless for a
-- panel you actually want to work in -- and the admin panel is exactly that.
local cursorFree = false

-- Smoothed aim per REMOTE rider: packets land at AimSendHz, so posing straight off them steps the
-- gunner round in visible notches.
local remoteAim: { [number]: { yaw: number, pitch: number } } = {}

-- The newest heading the relay has delivered for each rider, by userId. Separate from remoteAim
-- because that one is the SMOOTHED pose chasing this one, and a packet that arrives mid-chase must
-- move the target rather than the thing tracking it. Unreliable, so a gap is a dropped packet and not
-- a rider who stopped aiming -- the last heading stands until a newer one lands.
local aimIn: { [number]: { yaw: number, pitch: number } } = {}

-- Who is riding as a gunner right now, and whose kart. Kept as a SET off the rider attribute's change
-- signal rather than discovered by sweeping Players every frame: duo is opt-in (`/duo`), so the honest
-- answer in the lobby, and in most races, is nobody -- and asking took a fresh player table plus an
-- attribute read per player per frame to find that out.
local riders: { [Player]: number } = {}

local occludeParams = RaycastParams.new()
occludeParams.FilterType = Enum.RaycastFilterType.Exclude
occludeParams.RespectCanCollide = true

-- Straight out the back of the kart, flattened. Kart forward is -RightVector (see MathUtil), so the
-- rear is +RightVector -- the same reference noTargetDir uses, which is what makes yaw 0 the pose
-- the seat was authored in.
local function flatBack(kart: Model): Vector3?
	local body = Karts.getBody(kart)
	if not body then
		return nil
	end
	local back = (Karts.getCFrame(kart) or body.CFrame).RightVector
	local flat = Vector3.new(back.X, 0, back.Z)
	if flat.Magnitude < 1e-3 then
		return nil
	end
	return flat.Unit
end

function GunnerAim.dirOf(kart: Model, aimYaw: number, aimPitch: number): Vector3?
	local back = flatBack(kart)
	if not back then
		return nil
	end
	local horiz = CFrame.fromAxisAngle(Vector3.yAxis, aimYaw):VectorToWorldSpace(back)
	return (horiz * math.cos(aimPitch) + Vector3.yAxis * math.sin(aimPitch)).Unit
end

local function seatPoint(kart: Model): Vector3?
	local att = kart:FindFirstChild(GunnerConfig.SeatAttach, true)
	if att and att:IsA("Attachment") then
		return (att :: Attachment).WorldPosition + Vector3.new(0, GunnerConfig.SeatLiftStuds, 0)
	end
	local body = Karts.getBody(kart)
	return if body then body.Position else nil
end

local function rideWeld(character: Model): Weld?
	local hrp = character:FindFirstChild("HumanoidRootPart")
	if not (hrp and hrp:IsA("BasePart")) then
		return nil
	end
	for _, j in (hrp :: BasePart):GetJoints() do
		if j:IsA("Weld") and j.Name == GunnerConfig.WeldName then
			return j :: Weld
		end
	end
	return nil
end

-- C0 is written LOCALLY on every client. The server sets it once at mount and never touches it
-- again, so the write sticks, and the aim pose stays a render concern instead of a stream of weld
-- updates. Rotating about the seat POINT leaves the HRP's position alone, which is what keeps the
-- camera anchor (and the ride) steady while the gunner traverses.
local function poseRider(kart: Model, character: Model, aimYaw: number, aimPitch: number)
	local body = Karts.getBody(kart)
	local weld = rideWeld(character)
	local seat = seatPoint(kart)
	local dir = GunnerAim.dirOf(kart, aimYaw, 0)
	if not (body and weld and seat and dir) then
		return
	end
	-- Turned ROUND from the aim: the rider is seated facing the kart's front (SeatYawDeg, the same
	-- pose the NPC gunner rig takes) and shoots back over their shoulder. The lean flips with them.
	local pose = CFrame.lookAt(seat, seat + dir)
		* CFrame.Angles(0, math.pi, 0)
		* CFrame.Angles(-aimPitch * GunnerConfig.BodyLeanFrac, 0, 0)
	;(weld :: Weld).C0 = (body :: BasePart).CFrame:Inverse() * pose
end

local function poseStep(dt: number)
	for p, driverId in riders do
		local character = p.Character
		if not character then
			continue
		end
		local kart = Karts.findByOwner(driverId)
		if not kart then
			continue
		end

		if p == player and activeDriverId == driverId then
			poseRider(kart, character, yaw, pitch)
			continue
		end

		local target = aimIn[p.UserId]
		local ty = if target then target.yaw else 0
		local tp = if target then target.pitch else 0
		local a = remoteAim[p.UserId]
		if not a then
			a = { yaw = ty, pitch = tp }
			remoteAim[p.UserId] = a
		else
			local k = MathUtil.expAlpha(dt, GunnerConfig.AimTau * 2)
			a.yaw += MathUtil.shortestArcDelta(ty, a.yaw) * k
			a.pitch += (tp - a.pitch) * k
		end
		poseRider(kart, character, a.yaw, a.pitch)
	end
end

-- Yaw WRAPS rather than clamping (the gunner traverses all the way round), and is kept inside
-- [-pi, pi] so the smoothing below always takes the short way across the seam.
local function look(deltaYaw: number, deltaPitch: number)
	yawTarget = (yawTarget + deltaYaw + math.pi) % (2 * math.pi) - math.pi
	pitchTarget = math.clamp(pitchTarget + deltaPitch, MIN_PITCH, MAX_PITCH)
end

-- Cursor lock, re-asserted every frame: the default camera scripts hand MouseBehavior back to
-- Default on their own schedule, and a gunner whose mouse escapes the window can't aim at all.
-- Holding UnlockKey gives it back so the rider can still reach the rest of the HUD.
local function upkeepMouse()
	-- Mouse look only. Touch drags and the pad's Thumbstick2 both aim without a cursor, and taking it
	-- on a console would hide the pointer the gamepad UI selection still needs.
	if not InputMode.isKeyboard() then
		return
	end
	local want = not cursorFree and not UserInputService:IsKeyDown(GunnerConfig.UnlockKey)
	if want then
		if not mouseTaken then
			savedMouseIcon = UserInputService.MouseIconEnabled
			mouseTaken = true
		end
		UserInputService.MouseIconEnabled = false
		if UserInputService.MouseBehavior ~= Enum.MouseBehavior.LockCenter then
			UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
		end
	elseif UserInputService.MouseBehavior == Enum.MouseBehavior.LockCenter then
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		UserInputService.MouseIconEnabled = true
	end
end

local function releaseMouse()
	if UserInputService.MouseBehavior == Enum.MouseBehavior.LockCenter then
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	end
	if mouseTaken then
		UserInputService.MouseIconEnabled = savedMouseIcon
		mouseTaken = false
	end
end

local function cameraStep(dt: number)
	local id = activeDriverId
	if not id then
		return
	end
	-- Park (don't tear down) while something else drives the camera, exactly as the chase cam does:
	-- opening the garage or a spectate view must not have to fight us every frame -- and it gets the
	-- cursor back, or the screen it just opened would be unclickable.
	if not CameraKit.isTop(CAM_OWNER) then
		releaseMouse()
		return
	end
	upkeepMouse()

	if padVec.Magnitude > GunnerConfig.PadDeadzone then
		local rate = GunnerConfig.PadSensitivity * dt
		look(-padVec.X * rate, padVec.Y * rate)
	end

	local a = MathUtil.expAlpha(dt, GunnerConfig.AimTau)
	yaw += MathUtil.shortestArcDelta(yawTarget, yaw) * a
	pitch += (pitchTarget - pitch) * a

	local kart = Karts.findByOwner(id)
	local cam = Workspace.CurrentCamera
	if not (kart and cam) then
		return
	end
	local seat = seatPoint(kart)
	local dir = GunnerAim.dirOf(kart, yaw, pitch)
	if not (seat and dir) then
		return
	end

	local anchor = seat + Vector3.yAxis * ANCHOR_LIFT
	local aimCF = CFrame.lookAt(anchor, anchor + dir)
	local camPos = aimCF * Vector3.new(GunnerConfig.CamShoulder, GunnerConfig.CamHeight, GunnerConfig.CamDist)

	local ignore: { Instance } = { kart }
	local ownChar = player.Character
	if ownChar then
		table.insert(ignore, ownChar)
	end
	local driver = Players:GetPlayerByUserId(id)
	if driver and driver.Character then
		table.insert(ignore, driver.Character :: Instance)
	end
	occludeParams.FilterDescendantsInstances = ignore

	local toCam = camPos - anchor
	local camDist = toCam.Magnitude
	if camDist > 1e-3 then
		local hit = Workspace:Raycast(anchor, toCam, occludeParams)
		if hit then
			local allowed = math.max(
				(hit.Position - anchor).Magnitude - GunnerConfig.CamOccludeSkin, GunnerConfig.CamOccludeMin)
			camPos = anchor + toCam / camDist * math.min(camDist, allowed)
		end
	end

	cam.CameraType = Enum.CameraType.Scriptable
	cam.CFrame = CFrame.lookAt(camPos, anchor + dir * LOOK_STUDS)
	cam.FieldOfView = GunnerConfig.CamFov
end

function GunnerAim.localAim(): (number, number)
	return yaw, pitch
end

-- The rider has taken the cursor back, so a click belongs to whatever it is over, not to the trigger.
function GunnerAim.cursorFree(): boolean
	return cursorFree
end

function GunnerAim.attach(driverId: number)
	if activeDriverId == driverId then
		return
	end
	GunnerAim.detach()
	activeDriverId = driverId
	yaw, yawTarget, pitch, pitchTarget = 0, 0, 0, 0
	padVec = Vector2.zero
	cursorFree = false

	CameraKit.claim(CAM_OWNER, CameraKit.Scope.Match)
	RunService:BindToRenderStep(CAM_BIND, Enum.RenderPriority.Camera.Value, cameraStep)

	table.insert(conns, UserInputService.InputBegan:Connect(function(input, processed)
		-- Ahead of the `processed` guard: once the cursor is free it sits over the panel it was freed
		-- for, so every press is processed -- and the key that takes it back would never be heard.
		if input.KeyCode == GunnerConfig.UnlockToggleKey then
			cursorFree = not cursorFree
			return
		end
		if processed then
			return
		end
		if input.UserInputType == Enum.UserInputType.Touch and touchInput == nil then
			touchInput = input
		end
	end))

	table.insert(conns, UserInputService.InputChanged:Connect(function(input, processed)
		if input.UserInputType == Enum.UserInputType.MouseMovement then
			-- Only while WE hold the cursor: in Default mode the delta is the window-space jitter of a
			-- free cursor, which would swing the aim whenever the rider unlocks to press something.
			if UserInputService.MouseBehavior == Enum.MouseBehavior.LockCenter then
				local s = GunnerConfig.MouseSensitivity
				look(-input.Delta.X * s, -input.Delta.Y * s)
			end
		elseif input.UserInputType == Enum.UserInputType.Touch then
			if touchInput ~= nil and input == touchInput and not processed then
				local s = GunnerConfig.TouchSensitivity
				look(-input.Delta.X * s, -input.Delta.Y * s)
			end
		elseif input.KeyCode == Enum.KeyCode.Thumbstick2 then
			padVec = Vector2.new(input.Position.X, input.Position.Y)
		end
	end))

	table.insert(conns, UserInputService.InputEnded:Connect(function(input)
		if touchInput ~= nil and input == touchInput then
			touchInput = nil
		end
	end))

	table.insert(conns, UserInputService.WindowFocusReleased:Connect(function()
		touchInput = nil
		padVec = Vector2.zero
		releaseMouse()
	end))

	-- Throttled aim relay. Idle riders still tick one packet every AIM_KEEPALIVE so a client that
	-- joined (or streamed the kart in) mid-ride learns which way the gunner is facing.
	task.spawn(function()
		local mine = driverId
		local sentYaw, sentPitch, sentAt = 0, 0, 0 -- sentAt 0 makes the first tick a keepalive send
		while activeDriverId == mine do
			local now = os.clock()
			if math.abs(MathUtil.shortestArcDelta(yaw, sentYaw)) > AIM_EPSILON
				or math.abs(pitch - sentPitch) > AIM_EPSILON
				or now - sentAt > AIM_KEEPALIVE
			then
				sentYaw, sentPitch, sentAt = yaw, pitch, now
				Network:FireServer(GunnerConfig.AimRemote, yaw, pitch)
			end
			task.wait(1 / GunnerConfig.AimSendHz)
		end
	end)
end

function GunnerAim.detach()
	if not activeDriverId then
		return
	end
	activeDriverId = nil
	touchInput = nil
	padVec = Vector2.zero
	cursorFree = false

	RunService:UnbindFromRenderStep(CAM_BIND)
	-- Holds the kart and both characters from the last frame, and only a later gunner ride overwrites it.
	occludeParams.FilterDescendantsInstances = {}
	for _, c in conns do
		c:Disconnect()
	end
	table.clear(conns)
	releaseMouse()

	CameraKit.unclaim(CAM_OWNER)
	local cam = Workspace.CurrentCamera
	local hum = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
	if cam and hum then
		cam.CameraSubject = hum
	end
	if not CameraKit.isOwned() then
		CameraKit.release()
	end
end

-- Posing runs for EVERY rider, whether or not we're one: a gunner on someone else's kart has to
-- point where they're aiming on our screen too.
--
-- The render binding itself only exists while somebody is actually riding. It used to be taken at
-- client boot and never given back, so every player in the lobby paid for a per-frame sweep of the
-- whole player list to be told, again, that duo mode is not running.
local posing = false

local function refreshPosing()
	local want = next(riders) ~= nil
	if want == posing then
		return
	end
	posing = want
	if want then
		RunService:BindToRenderStep(POSE_BIND, Enum.RenderPriority.Character.Value + 1, poseStep)
	else
		RunService:UnbindFromRenderStep(POSE_BIND)
	end
end

local watched: { [Player]: true } = {}

local function forgetRider(p: Player)
	watched[p] = nil
	remoteAim[p.UserId] = nil
	aimIn[p.UserId] = nil
	riders[p] = nil
	refreshPosing()
end

local function watchRider(p: Player)
	if watched[p] then
		return
	end
	watched[p] = true
	local function read()
		local id = p:GetAttribute(GunnerConfig.RiderAttr)
		riders[p] = if typeof(id) == "number" then id else nil
		if riders[p] == nil then
			-- Dismounting clears the smoothing, so remounting starts from where they are aiming rather
			-- than sweeping round from their last pose.
			remoteAim[p.UserId] = nil
			aimIn[p.UserId] = nil
		end
		refreshPosing()
	end
	Conns.player(p, p:GetAttributeChangedSignal(GunnerConfig.RiderAttr):Connect(read))
	read()
end

function GunnerAim.startPosing()
	Network.onClient(GunnerConfig.AimRelayRemote, function(riderId, aimYaw, aimPitch)
		if type(riderId) ~= "number" or type(aimYaw) ~= "number" or type(aimPitch) ~= "number" then
			return
		end
		aimIn[riderId] = { yaw = aimYaw, pitch = aimPitch }
	end)

	for _, p in Players:GetPlayers() do
		watchRider(p)
	end
	Players.PlayerAdded:Connect(watchRider)
	Players.PlayerRemoving:Connect(forgetRider)
end

return GunnerAim
