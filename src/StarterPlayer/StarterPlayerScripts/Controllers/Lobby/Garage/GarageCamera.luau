--!nonstrict
--@title: GarageCamera
--[[@description:
	The kart garage's scripted camera: per-podium hero shot, dolly-in on open, glide between podiums,
	idle drift, and the ability-preview lens offset. Singleton state (one garage, one local player);
	the controller feeds it the focused pad's hero CFrame and drives drift each frame.
]]

local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local Scripts = Controllers:WaitForChild("Shared")
local CameraKit = require(Scripts:WaitForChild("CameraKit"))
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))

local GarageCamera = {}

local CAM_OWNER = "Garage"

local camOffset = CFrame.identity -- ability-preview camera-local offset
local camFovDelta = 0
local camAim: Vector3? = nil -- world point a preview wants tracked (overrides the offset's aim)
local aimBlend = 0 -- 0→1 ease onto camAim, so engaging the tracker doesn't snap the view
local lastAim: Vector3? = nil -- held past release so the blend can decay instead of cutting
-- Also scales the preview lens offsets: those are authored in absolute studs, so a 5-stud push-in
-- lands very differently on a 12-stud kart than a 22-stud one.
local fitScale = 1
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

-- The lens offset still places the EYE; this only re-aims it, so a shot keeps its dolly/height and
-- gains tracking. nil = the offset's own rotation is used.
-- `hard` wipes the tracker outright instead of easing off it. Releasing mid-preview should decay
-- (the ship is still visibly leaving), but a NEW preview starting must not inherit up to 0.6s of
-- residual lookAt aimed at the last one's tracked point — that pulls the incoming clip's first
-- second off its framing.
function GarageCamera.setPreviewAim(pos: Vector3?, hard: boolean?)
	camAim = pos
	if pos == nil and hard then
		lastAim, aimBlend = nil, 0
	end
end

-- Fed by every re-frame (padCamCF) so the preview lens tracks the focused kart's size.
function GarageCamera.setFit(scale: number?)
	fitScale = if typeof(scale) == "number" and scale > 0 then scale else 1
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
	CameraKit.claim(CAM_OWNER)
	if not pushed then
		local c = Workspace.CurrentCamera
		if c then
			savedCF, savedType, savedFov = c.CFrame, c.CameraType, c.FieldOfView
		end
		pushed = true
	end
	entryDone = false
	driftT = 0
	-- Hard-cut to the pulled-back entry pose so the dolly-in doesn't smear across the map.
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
	camAim, lastAim, aimBlend = nil, nil, 0 -- leaving mid-preview must not leave the lens tracking a dead point
	-- Kill the move in flight FIRST. The dolly-in and every podium glide is a 0.75s tween on CFrame AND
	-- FieldOfView, and unclaiming does not stop it: leave the garage while one is running -- open it and
	-- press a menu, step a kart and walk out -- and it goes on writing both for the rest of its run,
	-- straight over the lobby view restored just below, then fights the player camera for what is left.
	-- That is the garage view that "sometimes" came back to the lobby with you.
	CameraKit.cancel()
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
	CameraKit.unclaim(CAM_OWNER)
	-- Nobody else driving => the camera has to be the player's own again, and release() is the only
	-- thing that says so properly. Unconditional now, where it used to trust a restored `Custom` to
	-- sort itself out: the snapshot can name a humanoid that no longer exists (a respawn while the
	-- showroom was up), and Custom with a stale subject doesn't re-target until the next CharacterAdded.
	-- Someone else claiming (a kart) means the view is theirs, and the snapshot was already written
	-- above for them to overwrite.
	if not CameraKit.isOwned() then
		CameraKit.release()
	end
end

function GarageCamera.drift(camCF: CFrame, dt: number)
	if not entryDone or not CameraKit.isTop(CAM_OWNER) then
		return
	end
	driftT += dt
	local c = Workspace.CurrentCamera
	if not c then
		return
	end
	-- Scale only the offset's TRANSLATION by the kart fit; rotation (tilts) is size-independent.
	local offset = if fitScale == 1
		then camOffset
		else CFrame.new(camOffset.Position * fitScale) * camOffset.Rotation
	local shot = camCF
		* CFrame.new(math.sin(driftT * 0.5) * Cfg.DRIFT_POS, math.sin(driftT * 0.37) * Cfg.DRIFT_POS * 0.6, 0)
		* CFrame.Angles(math.sin(driftT * 0.37) * Cfg.DRIFT_ROT, math.sin(driftT * 0.5) * Cfg.DRIFT_ROT, 0)
		* offset
	-- Eased BOTH ways: the tracked point is usually well off the shot's existing aim, so cutting to it
	-- (or dropping it the instant the preview releases) reads as a jolt. On release the last point is
	-- held and the blend decays, letting the view drift back to the shot's own framing.
	if camAim then
		lastAim = camAim
		aimBlend = math.min(1, aimBlend + dt * 3.5)
	elseif lastAim then
		aimBlend -= dt * 1.6
		if aimBlend <= 0 then
			aimBlend, lastAim = 0, nil
		end
	end
	local aim = lastAim
	if aim and aimBlend > 0 and (aim - shot.Position).Magnitude > 1 then
		shot = shot:Lerp(CFrame.lookAt(shot.Position, aim), aimBlend)
	end
	c.CFrame = shot
	c.FieldOfView = Cfg.CINEMATIC_FOV + camFovDelta
end

return GarageCamera
