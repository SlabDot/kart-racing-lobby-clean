--@title: CameraFloorGuard
--[[@description:
	Keeps the lobby camera above the floor the player is standing on. Roblox's popper only treats a
	part as an occluder when it is opaque AND collidable, so the lobby's thin decorative shells let the
	boom slip under the world and expose the backdrop. Runs after the default camera each frame and,
	when the camera has sunk below the floor, shortens the boom along its own look direction instead of
	lifting it — the shot keeps its angle, it just gets closer.

	Lobby-side only, and only while nothing has claimed the camera (garage/showcase drive it
	themselves).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local CameraKit = Import("CameraKit")
local PlayerState = Import("PlayerState")

local CLEARANCE = 2.5 -- studs the camera must stay above the floor
local PROBE_DEPTH = 400
local PROBE_INTERVAL = 0.1
local PROBE_MOVE = 4 -- re-probe early once the player has walked this far
local FOLLOW_RATE = 8 -- how fast the tracked floor height catches a step/ledge change
local MIN_BOOM = 1.5 -- never pull the boom in past this, or the shot goes first person

local CameraFloorGuard = {}

local player = Players.LocalPlayer

local probeParams = RaycastParams.new()
probeParams.FilterType = Enum.RaycastFilterType.Exclude
probeParams.RespectCanCollide = true

local floorY: number? = nil
local trackedY: number? = nil
local sinceProbe = 0
local probedFrom: Vector3? = nil

local function root(): BasePart?
	local character = player.Character
	return character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
end

local function probe(from: BasePart, dt: number)
	sinceProbe += dt
	local moved = probedFrom == nil or (from.Position - probedFrom).Magnitude > PROBE_MOVE
	if sinceProbe < PROBE_INTERVAL and not moved then
		return
	end
	sinceProbe = 0
	probedFrom = from.Position
	probeParams.FilterDescendantsInstances = { from.Parent :: Instance }
	local hit = Workspace:Raycast(from.Position, Vector3.new(0, -PROBE_DEPTH, 0), probeParams)
	floorY = hit and hit.Position.Y or nil
end

local function step(dt: number)
	local camera = Workspace.CurrentCamera
	local from = root()
	if not (camera and from) or camera.CameraType ~= Enum.CameraType.Custom then
		trackedY = nil
		return
	end
	if CameraKit.isOwned() or not PlayerState.isLobby() then
		trackedY = nil
		return
	end

	probe(from, dt)
	if not floorY then
		trackedY = nil
		return
	end
	trackedY = if trackedY then trackedY + (floorY - trackedY) * math.min(1, dt * FOLLOW_RATE) else floorY

	local minY = trackedY + CLEARANCE
	local focus = camera.Focus.Position
	local pos = camera.CFrame.Position
	if pos.Y >= minY or focus.Y <= minY then
		return
	end

	local alpha = (focus.Y - minY) / (focus.Y - pos.Y)
	local lifted = focus:Lerp(pos, alpha)
	if (lifted - focus).Magnitude < MIN_BOOM then
		return
	end
	camera.CFrame = camera.CFrame + (lifted - pos)
end

function CameraFloorGuard:Init() end

function CameraFloorGuard:Start()
	RunService:BindToRenderStep("CameraFloorGuard", Enum.RenderPriority.Camera.Value + 1, step)
end

return CameraFloorGuard
