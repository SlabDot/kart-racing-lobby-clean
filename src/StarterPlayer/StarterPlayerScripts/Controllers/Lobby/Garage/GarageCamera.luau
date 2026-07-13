--!nonstrict
--@title: GarageCamera
--[[@description:
	The kart garage's scripted camera: the per-podium hero shot, the dolly-in on open, the glide
	between podiums, the idle drift, and the ability-preview lens offset. Split out of
	KartShowcaseController so the camera is one self-contained concern. Singleton state (one garage,
	one local player); the controller feeds it the focused pad's hero CFrame and drives drift each frame.

	  GarageCamera.podiumCamera(center, outward, back) -> CFrame  -- frame a podium
	  GarageCamera.enter(camCF)      -- remember the lobby cam, hard-cut to the entry pose, dolly in
	  GarageCamera.moveTo(camCF)     -- glide to a (garage-local) hero shot; arms drift on arrival
	  GarageCamera.exit()            -- snap back to the remembered lobby camera
	  GarageCamera.setPreview(offset, fovDelta) -- ability-preview lens offset (camera-local)
	  GarageCamera.drift(camCF, dt)  -- per-frame idle sway around camCF (no-op until a move lands)
]]

local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local Scripts = Controllers:WaitForChild("Shared")
local CameraKit = require(Scripts:WaitForChild("CameraKit"))
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))

local GarageCamera = {}

local camOffset = CFrame.identity -- ability-preview camera-local offset
local camFovDelta = 0
local entryDone = false -- true once a move lands: hands control to the idle drift
local driftT = 0
local pushed = false -- whether we currently hold a saved pre-garage snapshot (balanced across enter/exit)
local active = false -- between enter() and exit(); a tween completing after exit() must not arm drift
-- The garage saves/restores its OWN camera snapshot rather than CameraKit's shared stack — MatchView
-- (spectate/vote) pushes/pops that same stack, and interleaving the two would pop the wrong state and
-- leave the view stuck. Self-contained here, the garage can't corrupt or be corrupted by it.
local savedCF: CFrame? = nil
local savedType: Enum.CameraType? = nil
local savedFov: number? = nil

-- Hero shot for a podium: camera on the ring's INNER side, offset along the tangent for a 3/4 angle,
-- aimed at the kart body (~3 studs above the platform top).
function GarageCamera.podiumCamera(center: Vector3, outward: Vector3, back: number): CFrame
	local tangent = outward:Cross(Vector3.yAxis)
	tangent = if tangent.Magnitude > 1e-3 then tangent.Unit else Vector3.xAxis
	local focus = center + Vector3.new(0, 3, 0)
	local camPos = focus - outward * back + tangent * Cfg.CAM_SIDE + Vector3.new(0, Cfg.CAM_UP, 0)
	return CFrame.lookAt(camPos, focus)
end

function GarageCamera.setPreview(offset: CFrame?, fovDelta: number?)
	camOffset = offset or CFrame.identity
	camFovDelta = fovDelta or 0
end

-- Arm the idle drift only if the move actually ARRIVED: a rapid re-cycle cancels the tween, and a
-- tween completing after exit() must not re-enable drift. setIfNoTween mirrors moveTo's old fallback
-- (no camera present = treat as arrived).
local function armOnArrive(t: Tween?, setIfNoTween: boolean)
	if t then
		t.Completed:Once(function(state)
			if active and state == Enum.PlaybackState.Completed then
				entryDone = true
			end
		end)
	elseif setIfNoTween then
		entryDone = true
	end
end

function GarageCamera.enter(camCF: CFrame)
	active = true
	if not pushed then
		local c = Workspace.CurrentCamera
		if c then
			savedCF, savedType, savedFov = c.CFrame, c.CameraType, c.FieldOfView
		end
		pushed = true
	end
	entryDone = false
	driftT = 0
	-- Hard-cut to a pulled-back entry pose (no cross-map blur), then dolly into the hero shot with the
	-- cinematic lens. The idle drift takes over once this lands.
	CameraKit.snapTo(camCF * Cfg.DOLLY_BACK)
	armOnArrive(CameraKit.moveTo(camCF, Cfg.CAM_TWEEN, Cfg.CINEMATIC_FOV), false)
end

function GarageCamera.moveTo(camCF: CFrame)
	entryDone = false
	driftT = 0 -- resume the idle drift from its identity point so it lands exactly on camCF (no snap/drop)
	armOnArrive(CameraKit.moveTo(camCF, Cfg.CAM_TWEEN, Cfg.CINEMATIC_FOV), true)
end

function GarageCamera.exit()
	active = false
	entryDone = false
	-- Restore the pre-garage camera instantly (the ~2000-stud tween would fly across the map, so the
	-- caller hides this under a fade). Self-restore from our own snapshot — see enter().
	if pushed then
		local c = Workspace.CurrentCamera
		if c and savedCF then
			c.CFrame = savedCF
			c.FieldOfView = savedFov or c.FieldOfView
			c.CameraType = savedType or c.CameraType
		end
		savedCF, savedType, savedFov = nil, nil, nil
		pushed = false
	end
end

function GarageCamera.drift(camCF: CFrame, dt: number)
	if not entryDone then
		return
	end
	driftT += dt
	local c = Workspace.CurrentCamera
	if not c then
		return
	end
	c.CFrame = camCF
		* CFrame.new(math.sin(driftT * 0.5) * Cfg.DRIFT_POS, math.sin(driftT * 0.37) * Cfg.DRIFT_POS * 0.6, 0)
		* CFrame.Angles(math.sin(driftT * 0.37) * Cfg.DRIFT_ROT, math.sin(driftT * 0.5) * Cfg.DRIFT_ROT, 0)
		* camOffset
	c.FieldOfView = Cfg.CINEMATIC_FOV + camFovDelta
end

return GarageCamera
