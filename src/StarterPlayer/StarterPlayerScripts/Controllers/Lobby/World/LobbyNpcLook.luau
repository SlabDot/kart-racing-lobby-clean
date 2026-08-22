--!strict
--@title: LobbyNpcLook
--[[@description:
	Turns the lobby NPCs' heads toward the local player's character, so every client sees them
	looking at THEM rather than at whoever the server picked.

	The rig is a modern constraint-driven avatar (AnimationConstraint joints, no Motor6Ds) owned by
	the server, so a client-side write to the neck's Transform is discarded by replication -- the
	head is instead drawn by LOCAL copies of the head and its accessories, rotated about the neck
	while the real ones are hidden with LocalTransparencyModifier. The clones track the replicated
	parts every frame, so the server's idle clip (LobbyNpcIdle) still drives everything else.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local MotionTuning = require(script:FindFirstAncestor("Controllers").Shared.MotionTuning)

local LobbyNpcLook = {}

local NPC_NAMES = { "Armin", "DenisAnim" }
local BIND_PREFIX = "LobbyNpcLook_"

local MAX_YAW = math.rad(30)
local MAX_PITCH = math.rad(13)
-- Past this he gives up instead of holding a clamped stare at a wall while the player is behind him.
local ABANDON_YAW = math.rad(95)
local FALLOFF_YAW = math.rad(65) -- where giving up starts to ease in
local RANGE = 140
local FALLOFF_RANGE = 100
local RANGE_SQ = RANGE * RANGE
local TURN_RATE = 4 -- exponential approach per second
-- A look this small is not a look. Under it the copies sit exactly where the replicated parts already
-- are, which is what lets the illusion be dropped entirely (see sleep).
local SETTLED = math.rad(0.05)

type Piece = { source: BasePart, clone: BasePart }

-- A clone of a rig part carries the joints and welds that attached the original, and those still
-- point at the real rig's attachments: left in place they would drag the actual NPC around.
local function stripJoints(part: BasePart)
	for _, inst in part:GetDescendants() do
		if inst:IsA("JointInstance") or inst:IsA("Constraint") or inst:IsA("WeldConstraint") then
			inst:Destroy()
		end
	end
end

local function copy(source: BasePart, parent: Instance): Piece
	local clone = source:Clone()
	stripJoints(clone)
	clone.Anchored = true
	clone.CanCollide = false
	clone.CanQuery = false
	clone.CanTouch = false
	clone.Parent = parent
	source.LocalTransparencyModifier = 1
	source.CastShadow = false
	return { source = source, clone = clone }
end

local function piecesOf(npc: Model, head: BasePart, parent: Instance): { Piece }
	local pieces = { copy(head, parent) }
	for _, inst in npc:GetChildren() do
		if inst:IsA("Accessory") then
			local handle = inst:FindFirstChild("Handle")
			-- Hats and the face mask ride the head, so they have to turn with it; anything welded
			-- elsewhere on the body is left alone.
			if handle and handle:IsA("BasePart") and (handle.Position - head.Position).Magnitude < 4 then
				table.insert(pieces, copy(handle :: BasePart, parent))
			end
		end
	end
	return pieces
end

-- Hands the head back to the replicated rig: the real parts are shown again and ours stop drawing.
-- `keep` parks the copies for a later wake; without it they go with the holder.
local function reveal(pieces: { Piece }, keep: boolean)
	for _, piece in pieces do
		if piece.source.Parent then
			piece.source.LocalTransparencyModifier = 0
			piece.source.CastShadow = true
		end
		piece.clone.Parent = nil
		if not keep then
			piece.clone:Destroy()
		end
	end
end

local function release(pieces: { Piece }, holder: Folder)
	reveal(pieces, false)
	holder:Destroy()
end

local function bind(npc: Model, head: BasePart, torso: BasePart, neckOffset: Vector3, onLost: () -> ())
	local bindName = BIND_PREFIX .. npc.Name
	local holder = Instance.new("Folder")
	holder.Name = bindName
	holder.Parent = Workspace
	local pieces = piecesOf(npc, head, holder)
	local yaw, pitch = 0, 0

	-- Out of range there is no look to draw, and at a settled zero our copies sit exactly on the parts
	-- they are hiding -- so the illusion is handed back to the replicated rig, which the server's idle
	-- clip is animating anyway. The head keeps moving; this client just stops re-posing it. Standing
	-- anywhere else in the lobby then costs one distance check a frame instead of a CFrame chain and a
	-- write per head, hat and mask.
	local dormant = false
	local function sleep()
		dormant = true
		reveal(pieces, true)
	end
	local function wake()
		dormant = false
		for _, piece in pieces do
			piece.clone.Parent = holder
		end
	end

	-- Re-resolved only when the character itself is replaced, rather than a name lookup every frame.
	local knownCharacter: Model? = nil
	local knownTarget: BasePart? = nil
	local function lookTarget(): BasePart?
		local character = Players.LocalPlayer.Character
		if character ~= knownCharacter or (knownTarget and not knownTarget.Parent) then
			knownCharacter = character
			local part = character and (character:FindFirstChild("Head") or character.PrimaryPart)
			knownTarget = if part and part:IsA("BasePart") then part :: BasePart else nil
		end
		return knownTarget
	end

	RunService:BindToRenderStep(bindName, Enum.RenderPriority.Character.Value + 1, function(dt)
		if not (head.Parent and torso.Parent) then
			RunService:UnbindFromRenderStep(bindName)
			release(pieces, holder)
			onLost()
			return
		end
		-- The top rung of the lobby ladder hands the head back to the replicated rig, which is exactly
		-- what sleep() already does out of range -- so switching it off costs one check a frame, and
		-- switching it back on wakes on the next.
		if MotionTuning.lobbyStops("npc") then
			if not dormant then
				yaw, pitch = 0, 0
				sleep()
			end
			return
		end
		local target = lookTarget()

		local headPos = head.Position
		local dx, dy, dz = 0, 0, 0
		local distSq = math.huge
		if target then
			local pos = target.Position
			dx, dy, dz = pos.X - headPos.X, pos.Y - headPos.Y, pos.Z - headPos.Z
			distSq = dx * dx + dy * dy + dz * dz
		end
		local inRange = distSq <= RANGE_SQ
		if dormant then
			if not inRange then
				return
			end
			wake()
		end

		local wantYaw, wantPitch, weight = 0, 0, 0
		if inRange and distSq > 1 then
			local distance = math.sqrt(distSq)
			local dir = torso.CFrame:VectorToObjectSpace(Vector3.new(dx, dy, dz) / distance)
			local flat = math.sqrt(dir.X * dir.X + dir.Z * dir.Z)
			local rawYaw = math.atan2(-dir.X, -dir.Z)
			wantYaw = math.clamp(rawYaw, -MAX_YAW, MAX_YAW)
			wantPitch = math.clamp(math.atan2(dir.Y, flat), -MAX_PITCH, MAX_PITCH)
			local ahead = 1 - math.clamp((math.abs(rawYaw) - FALLOFF_YAW) / (ABANDON_YAW - FALLOFF_YAW), 0, 1)
			local near = 1 - math.clamp((distance - FALLOFF_RANGE) / (RANGE - FALLOFF_RANGE), 0, 1)
			weight = ahead * near
		end

		local alpha = 1 - math.exp(-TURN_RATE * dt)
		yaw += (wantYaw * weight - yaw) * alpha
		pitch += (wantPitch * weight - pitch) * alpha

		if not inRange and math.abs(yaw) < SETTLED and math.abs(pitch) < SETTLED then
			yaw, pitch = 0, 0
			sleep()
			return
		end

		-- Rotate about the neck joint, in the torso's axes rather than the head's own, so the turn
		-- stays level with his body however the idle clip has him leaning.
		local pivot = (head.CFrame * CFrame.new(neckOffset)).Position
		local basis = torso.CFrame.Rotation
		local turn = CFrame.new(pivot) * basis * CFrame.Angles(pitch, yaw, 0) * basis:Inverse() * CFrame.new(-pivot)
		for _, piece in pieces do
			if piece.source.Parent then
				-- Re-asserted because the engine clears it when the rig restreams, but only when it has
				-- actually moved: an unchanged write still costs a property set and a render invalidation.
				if piece.source.LocalTransparencyModifier ~= 1 then
					piece.source.LocalTransparencyModifier = 1
				end
				piece.clone.CFrame = turn * piece.source.CFrame
			end
		end
	end)
end

-- Streaming replaces the whole rig, so losing the head means waiting for the next one rather than
-- staying dead for the session.
local function resolve(name: string)
	while true do
		local npc = Workspace:FindFirstChild(name, true)
		local head = npc and npc:FindFirstChild("Head")
		local torso = npc and (npc:FindFirstChild("UpperTorso") or npc:FindFirstChild("Torso"))
		if npc and npc:IsA("Model") and head and head:IsA("BasePart") and torso and torso:IsA("BasePart") then
			local neck = head:FindFirstChild("NeckRigAttachment") :: Attachment?
			local lost = false
			bind(
				npc :: Model,
				head :: BasePart,
				torso :: BasePart,
				if neck then neck.CFrame.Position else Vector3.new(0, -0.6, 0),
				function()
					lost = true
				end
			)
			repeat
				task.wait(1)
			until lost
		end
		task.wait(1)
	end
end

function LobbyNpcLook:Init() end

function LobbyNpcLook:Start()
	for _, name in NPC_NAMES do
		task.spawn(resolve, name)
	end
end

return LobbyNpcLook
