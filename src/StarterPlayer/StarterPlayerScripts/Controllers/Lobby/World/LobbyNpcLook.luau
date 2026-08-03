--!strict
--@title: LobbyNpcLook
--[[@description:
	Tilts the ability shop merchant's head toward the local player's camera, so every client sees
	Armin looking at THEM rather than at whoever the server picked. Client-only for that reason;
	the pose is layered on top of the idle clip the server plays (LobbyNpcIdle).
]]

local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local LobbyNpcLook = {}

local NPC_NAME = "Armin"
local BIND_NAME = "LobbyNpcLook"

local MAX_YAW = math.rad(30)
local MAX_PITCH = math.rad(13)
-- Past this he gives up instead of holding a clamped stare at a wall while the player is behind him.
local ABANDON_YAW = math.rad(95)
local FALLOFF_YAW = math.rad(65) -- where giving up starts to ease in
local RANGE = 55
local FALLOFF_RANGE = 40
local TURN_RATE = 4 -- exponential approach per second

local function neckOf(npc: Model): any
	for _, inst in npc:GetDescendants() do
		if inst.Name == "Neck" and (inst:IsA("Motor6D") or inst:IsA("AnimationConstraint")) then
			return inst
		end
	end
	return nil
end

-- The rest frames of R15 neck attachments are axis-aligned with the torso, so a rotation in torso
-- space can be written straight into the joint. Left-multiplied so the clip's own head motion is
-- carried along by the turn rather than replaced by it, and written after RenderPriority.Character
-- so it lands on top of the animator's pose for the frame instead of under it.
local function bind(neck: any, head: BasePart, torso: BasePart, onLost: () -> ())
	local yaw, pitch = 0, 0

	RunService:BindToRenderStep(BIND_NAME, Enum.RenderPriority.Character.Value + 1, function(dt)
		if not (neck.Parent and head.Parent and torso.Parent) then
			RunService:UnbindFromRenderStep(BIND_NAME)
			onLost()
			return
		end
		local camera = Workspace.CurrentCamera

		local wantYaw, wantPitch, weight = 0, 0, 0
		if camera then
			local delta = camera.CFrame.Position - head.Position
			local distance = delta.Magnitude
			if distance > 1 then
				local dir = torso.CFrame:VectorToObjectSpace(delta / distance)
				local flat = math.sqrt(dir.X * dir.X + dir.Z * dir.Z)
				local rawYaw = math.atan2(-dir.X, -dir.Z)
				wantYaw = math.clamp(rawYaw, -MAX_YAW, MAX_YAW)
				wantPitch = math.clamp(math.atan2(dir.Y, flat), -MAX_PITCH, MAX_PITCH)
				local ahead = 1 - math.clamp((math.abs(rawYaw) - FALLOFF_YAW) / (ABANDON_YAW - FALLOFF_YAW), 0, 1)
				local near = 1 - math.clamp((distance - FALLOFF_RANGE) / (RANGE - FALLOFF_RANGE), 0, 1)
				weight = ahead * near
			end
		end

		local alpha = 1 - math.exp(-TURN_RATE * dt)
		yaw += (wantYaw * weight - yaw) * alpha
		pitch += (wantPitch * weight - pitch) * alpha
		neck.Transform = CFrame.Angles(pitch, yaw, 0) * neck.Transform
	end)
end

-- Streaming replaces the whole rig, so losing the joint means waiting for the next one rather than
-- staying dead for the session.
local function resolve()
	while true do
		local npc = Workspace:FindFirstChild(NPC_NAME, true)
		local neck = if npc and npc:IsA("Model") then neckOf(npc :: Model) else nil
		local head = npc and npc:FindFirstChild("Head")
		local torso = npc and (npc:FindFirstChild("UpperTorso") or npc:FindFirstChild("Torso"))
		if neck and head and head:IsA("BasePart") and torso and torso:IsA("BasePart") then
			local lost = false
			bind(neck, head :: BasePart, torso :: BasePart, function()
				lost = true
			end)
			repeat
				task.wait(1)
			until lost
		end
		task.wait(1)
	end
end

function LobbyNpcLook:Init() end

function LobbyNpcLook:Start()
	task.spawn(resolve)
end

return LobbyNpcLook
