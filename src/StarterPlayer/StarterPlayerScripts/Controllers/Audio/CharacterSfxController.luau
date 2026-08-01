--@title: CharacterSfxController
--[[@description: Footsteps + jump for the LOCAL player's avatar. Roblox's own Running/Jumping
	sounds are muted and driven here instead, so the two authored footstep clips alternate on a
	speed-paced stride. Local-only (nothing replicates): every player hears their own feet. ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local SoundKit = require(game:GetService("ReplicatedStorage").Scripts.SoundKit)

local CharacterSfxController = {}

local FOOTSTEPS = { "Footstep 1", "Footstep 2" }
local JUMP = "Character Jump"
-- Studs of travel per step: at the default 16 walkspeed that's a step every ~0.35s.
local STRIDE = 5.6
local MIN_SPEED = 3
local STEP_VOLUME = 0.45
local PITCH_SCATTER = 0.08

-- The engine's own character cues we replace. Muted rather than destroyed: RbxCharacterSounds owns
-- them and re-plays them on state changes regardless.
local MUTED = { "Running", "Jumping" }

local player = Players.LocalPlayer

local humanoid: Humanoid? = nil
local rootPart: BasePart? = nil
local nextFoot = 1
local travelled = 0

local function muteDefaults(root: BasePart)
	for _, name in MUTED do
		local s = root:FindFirstChild(name)
		if s and s:IsA("Sound") then
			s.Volume = 0
		end
	end
end

local function emit(name: string, volume: number)
	local root = rootPart
	if not root or not root.Parent then
		return
	end
	local s = SoundKit.get(name)
	if not s then
		return
	end
	s.Volume *= volume
	s.PlaybackSpeed *= 1 - PITCH_SCATTER + math.random() * PITCH_SCATTER * 2
	s.Parent = root
	s:Play()
	s.Ended:Once(function()
		s:Destroy()
	end)
end

local function step()
	emit(FOOTSTEPS[nextFoot], STEP_VOLUME)
	nextFoot = if nextFoot == 1 then 2 else 1
end

local function onCharacter(character: Model)
	humanoid = character:WaitForChild("Humanoid", 10) :: Humanoid?
	rootPart = character:WaitForChild("HumanoidRootPart", 10) :: BasePart?
	travelled = 0
	if not (humanoid and rootPart) then
		return
	end
	muteDefaults(rootPart)
	-- The default sounds are parented in by RbxCharacterSounds, which can land after the root does.
	rootPart.ChildAdded:Connect(function()
		muteDefaults(rootPart :: BasePart)
	end)
	humanoid.Jumping:Connect(function(active: boolean)
		if active then
			emit(JUMP, 1)
		end
	end)
end

function CharacterSfxController:Init() end

function CharacterSfxController:Start()
	if player.Character then
		task.spawn(onCharacter, player.Character)
	end
	player.CharacterAdded:Connect(onCharacter)

	RunService.Heartbeat:Connect(function(dt)
		local h = humanoid
		if not h or h.Health <= 0 or not h.Parent then
			return
		end
		-- Grounded and actually walking: in a kart the character is welded and unmoving, so the
		-- MoveDirection test alone already keeps a driver's feet quiet.
		if h.FloorMaterial == Enum.Material.Air or h.MoveDirection.Magnitude < 0.1 then
			travelled = 0
			return
		end
		local speed = h.WalkSpeed * h.MoveDirection.Magnitude
		if speed < MIN_SPEED then
			travelled = 0
			return
		end
		travelled += speed * dt
		if travelled >= STRIDE then
			travelled -= STRIDE
			step()
		end
	end)
end

return CharacterSfxController
