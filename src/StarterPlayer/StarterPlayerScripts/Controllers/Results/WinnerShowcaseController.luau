--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: WinnerShowcaseController
--[[@description:
	Victory cinematic at the start of PostRace, before the scoreboard card. Driven by the server's
	WinnerShowcase remote (payload: hero-line anchor CFrame, winner rows, team info). On the event:
	freezes local kart views (KartController.freezeAll) so the server's anchored poses show, takes the
	camera Scriptable and HOLDS it on the map's fixed Camera marker, and sweeps the race's ability FX.

	No headline of its own: the win is spelled out by the VICTORY / DEFEAT race banner a beat earlier
	and then by the WinStats card, and a third wording over the podium was never authored.

	Audio is this section's: ONE finish sting on every showcase. `payload.uiOnly` (the /testwin dev
	command) plays it where the player stands -- no camera claim, no kart freeze, no ability sweep.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local Enums = require(Shared:WaitForChild("Enums"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local Karts = require(Shared:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Karts"))
local AbilitySweep = require(Shared:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("AbilitySweep"))
local KartController = require(script.Parent.Parent:WaitForChild("KartController"):WaitForChild("KartController"))
local SharedControllers = script.Parent.Parent:WaitForChild("Shared")
local CameraKit = require(SharedControllers:WaitForChild("CameraKit"))
local ScreenFade = require(SharedControllers:WaitForChild("ScreenFade"))
local Transitions = require(SharedControllers:WaitForChild("Transitions"))
local UiSound = require(SharedControllers:WaitForChild("UiSound"))

local CAMERA_BIND = "WinnerShowcaseCam"
local CAM_OWNER = "WinnerShowcase"
local FOV = 50 -- default lens when the Camera marker carries no FOV attribute
local LOOK_HEIGHT = 4.5 -- fallback aim height above the ground (driver/kart height)
local FALLBACK_DIST = 28 -- fallback shot: studs in front of the anchor when there's no Camera marker
local FALLBACK_HEIGHT = 12 -- fallback shot: camera height above the anchor

local LATE_SWEEP = 0.5 -- second ability sweep, for an effect broadcast on the last racing frame
local PODIUM_CLEARANCE = 0.05 -- matches PodiumShowcase.GROUND_CLEARANCE

-- One sting per showcase, for every viewer. It is the PODIUM's cue, not a win cue: the winner's own
-- payoff is the VICTORY banner's sting a beat earlier, and layering a second one here stacked three
-- celebration clips over the same three seconds.
local STING, STING_VOL = "Finish", 0.55

local WinnerShowcaseController = {}

local player = Players.LocalPlayer

-- One cinematic at a time; a new event supersedes the old.
local generation = 0
local cameraBound = false
local showing = false
local heldScene = false -- true once we own the camera + frozen karts; a UI-only payload never does

-- Static shot: sit the camera on the authored Camera marker (payload.cameraCFrame) and HOLD it there
-- every frame so nothing steals it. No orbit, no drift — one fixed angle the map author framed. If a
-- map has no Camera marker, fall back to a fixed shot derived from the anchor.
local function startShot(payload: any)
	local cam = workspace.CurrentCamera
	if not cam then
		return
	end
	CameraKit.claim(CAM_OWNER, CameraKit.Scope.Match)
	cam.CameraType = Enum.CameraType.Scriptable
	cam.FieldOfView = if type(payload.cameraFOV) == "number" then payload.cameraFOV else FOV

	local focus = if typeof(payload.focusPosition) == "Vector3" then payload.focusPosition else nil
	local shot: CFrame
	if typeof(payload.cameraCFrame) == "CFrame" then
		-- Sit AT the marker's position and LOOK AT the karts (focus centroid) — matches the Studio
		-- preview plugin. The marker's rotation is irrelevant, so the shot always frames the karts and
		-- stays upright. Falls back to the marker's own facing if there's no focus.
		local c: CFrame = payload.cameraCFrame
		shot = if focus then CFrame.lookAt(c.Position, focus) else CFrame.lookAt(c.Position, c.Position + c.LookVector)
	else
		local anchor: CFrame = payload.anchorCFrame
		local aim = focus or anchor.Position
		local camPos = anchor.Position + anchor.LookVector * FALLBACK_DIST + Vector3.new(0, FALLBACK_HEIGHT, 0)
		shot = CFrame.lookAt(camPos, aim + Vector3.new(0, LOOK_HEIGHT, 0))
	end

	cameraBound = true
	RunService:BindToRenderStep(CAMERA_BIND, Enum.RenderPriority.Camera.Value + 1, function()
		-- Park if our claim was retired out from under us (the return to the lobby can land before this
		-- sequence's own teardown timer), or we'd fight the default camera until teardown.
		if not CameraKit.isTop(CAM_OWNER) then
			return
		end
		local cam2 = workspace.CurrentCamera
		if cam2 then
			cam2.CFrame = shot
		end
	end)
end

local function stopOrbit()
	if cameraBound then
		cameraBound = false
		pcall(function()
			RunService:UnbindFromRenderStep(CAMERA_BIND)
		end)
	end
	local cam = workspace.CurrentCamera
	if cam then
		cam.FieldOfView = 70
	end
	CameraKit.unclaim(CAM_OWNER)
	-- Hand the camera back to OUR character explicitly. Without this it stays on whatever subject the
	-- race left (the kart Body), which despawns on match-end -> camera stranded off the player.
	if not CameraKit.isOwned() then
		CameraKit.release()
	end
end

-- The scene we're viewing (own match / spectated / lobby) is the one whose ability leftovers we own.
local function sweepLocal()
	local view = player and player:GetAttribute("ViewMatchId")
	AbilitySweep.purge(if typeof(view) == "string" then view else nil)
end

local function awayFromMatch(): boolean
	for _, attr in { MatchLayer.KART_ATTR, MatchLayer.VIEW_ATTR } do
		local v = player:GetAttribute(attr)
		if typeof(v) == "string" and v ~= "" then
			return false
		end
	end
	return true
end

-- Handing the camera back and being pivoted home are two events on two machines, and the gap between
-- them is the arena seen from the driver's seat — the thing the end screen just spent ten seconds
-- moving on from. So black out FIRST, release under the cover, and only reveal once the layer attrs
-- say we are actually out of the match (HOME_TIMEOUT so a server that never clears them can't leave
-- the player staring at black).
local HOME_TIMEOUT = 1.2
local HOME_SETTLE = 0.12

local function releaseScene(cover: boolean)
	if not heldScene then
		return
	end
	heldScene = false
	if not cover then
		stopOrbit()
		KartController.unfreeze()
		return
	end
	task.spawn(function()
		local tk = ScreenFade.fadeOut()
		stopOrbit()
		KartController.unfreeze()
		local deadline = os.clock() + HOME_TIMEOUT
		while os.clock() < deadline and not awayFromMatch() do
			task.wait(0.05)
		end
		task.wait(HOME_SETTLE)
		ScreenFade.fadeIn(nil, tk)
	end)
end

-- `cover` is false only when a NEW showcase is superseding this one: it claims the camera on the next
-- line, so there is no gap to hide.
local function teardown(cover: boolean?)
	showing = false
	releaseScene(cover == true)
end

-- Plant the podium karts THIS client is responsible for drawing. A bot kart exists server-side as a
-- parked collision probe and nothing else (thin replication), so the server's own PivotTo never
-- reaches a viewer: without this the winning bot sits out on the track for the whole cinematic while
-- the human karts stand on the spots. Humans are skipped — their Body is real, anchored and
-- server-authoritative, and a second write here would only fight replication.
-- Runs AFTER freezeAll: the views are detached by then, so nothing overwrites these poses.
local function poseKarts(payload: any)
	local list = payload.poses
	if type(list) ~= "table" then
		return
	end
	local want: { [number]: any } = {}
	for _, pose in list do
		local uid = tonumber(pose.userId)
		-- Bots own the negative half of the id space (docs/bots.md) — that IS the test for "this kart
		-- is mine to draw".
		if uid and uid < 0 and typeof(pose.ground) == "Vector3" and typeof(pose.look) == "Vector3" then
			want[uid] = pose
		end
	end
	if next(want) == nil then
		return
	end
	for _, kart in MatchScene.eachKart() do
		local owner = tonumber(kart:GetAttribute("OwnerUserId"))
		local pose = owner and want[owner]
		if pose and kart.Parent then
			local flat = Vector3.new(pose.look.X, 0, pose.look.Z)
			flat = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.new(0, 0, 1)
			-- Kart forward is local -X, and the ground fit is measured off the CHASSIS (never
			-- GetBoundingBox: on a grafted kart that box includes VFX carriers and showpieces).
			kart:PivotTo(CFrame.lookAlong(pose.ground, Vector3.yAxis:Cross(-flat), Vector3.yAxis))
			local box, size = Karts.chassisBounds(kart)
			local bottom = box.Position.Y - size.Y * 0.5
			kart:PivotTo(kart:GetPivot() + Vector3.new(0, pose.ground.Y + PODIUM_CLEARANCE - bottom, 0))
		end
	end
end

local function onWinnerShowcase(payload: any)
	if type(payload) ~= "table" or typeof(payload.anchorCFrame) ~= "CFrame" then
		return
	end
	-- Supersede any cinematic still running.
	generation += 1
	local myGen = generation
	teardown()

	showing = true
	-- `uiOnly` is the dev test payload (/testwin): run the cue wherever the player is standing without
	-- claiming the camera or freezing kart views, so it can be tested in the lobby.
	local uiOnly = payload.uiOnly == true
	heldScene = not uiOnly
	if heldScene then
		KartController.freezeAll()
		poseKarts(payload)
	end

	-- Kill every ability effect the race left running on this client: in-flight Scopes first, then the
	-- viewer scene's VFX/props and every tagged rig / hand prop / sound riding a kart or character.
	-- Celebration bursts (VictoryVfx) are spawned after this and aren't ability-tagged, so they survive.
	if heldScene then
		sweepLocal()
		-- An effect broadcast on the last racing frame can land after the sweep, so sweep once more a beat
		-- later — by then no further AbilityActivated can be in flight.
		task.delay(LATE_SWEEP, function()
			if myGen == generation and showing then
				sweepLocal()
			end
		end)
	end

	if heldScene then
		startShot(payload)
	end
	UiSound.play(STING, STING_VOL)

	-- The shot is held until the match actually ends (the RoundPhase handler below, Rematch/Leave, or
	-- the zone exit). Dropping it on the payload's own `duration` instead put the camera back on the
	-- player's kart for the rest of PostRace -- ten seconds of sitting in the arena behind the stat cards.
end

-- Same contract as WinStatsController.dismiss: RematchBarController closes the end screen off the
-- Rematch / Leave click, which beats the phase packet. Ends the shot and hands the camera back.
function WinnerShowcaseController.dismiss()
	if showing then
		teardown(true)
	end
end

function WinnerShowcaseController:Start()
	Network.onClient("WinnerShowcase", onWinnerShowcase)
	-- Release on the actual match-end: once the match leaves PostRace
	-- (-> Intermission/lobby) the camera bind + freeze must drop or the view stays stranded on the podium.
	Network.onClient("RoundPhase", function(payload)
		if type(payload) == "table" and payload.phase ~= Enums.Phase.PostRace then
			teardown(true)
		end
	end)

	-- Backstop for the two remotes above: if the phase packet never lands, the render-step bind and
	-- frozen kart views would outlive the match -- MatchCameraScope only retires the camera claim.
	Transitions.register("WinnerShowcase", {
		zones = { Transitions.Zone.Match, Transitions.Zone.Spectate },
		exit = function()
			if showing then
				teardown(true)
			end
			-- UNCONDITIONALLY, even with nothing showing. `showing` and `heldScene` are both cleared at
			-- the TOP of teardown while the unfreeze is still queued behind a fade in releaseScene's
			-- thread, so a exit landing in that window sees "nothing to release" and leaves kart views
			-- frozen. A spectator has no other way out of it -- the RoundPhase packet that also releases
			-- is members-only -- and a frozen view means the NEXT kart to spawn never binds and nothing
			-- ever writes its CFrame: it hangs in the air. Idempotent when already unfrozen.
			KartController.unfreeze()
		end,
		audit = function()
			if showing or cameraBound then
				return "victory cinematic still running (camera bind / frozen karts)"
			end
			return nil
		end,
	})
end

return WinnerShowcaseController
