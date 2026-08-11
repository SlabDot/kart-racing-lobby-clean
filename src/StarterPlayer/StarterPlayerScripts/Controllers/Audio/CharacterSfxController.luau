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
local nextFoot = 1
local travelled = 0

-- One reusable Sound per cue, parented to the root and replayed in place. A footstep fires ~3x a
-- second, and cloning out of the library each time costs a recursive name search, a Clone, a
-- GetDescendants route and a Destroy for a clip that is over in a fraction of a second.
local voices: { [string]: Sound } = {}
local baseVolume: { [string]: number } = {}
local basePitch: { [string]: number } = {}

local connections: { RBXScriptConnection } = {}
local stepConnection: RBXScriptConnection? = nil

local function track(c: RBXScriptConnection)
	table.insert(connections, c)
end

local function releaseCharacter()
	for _, c in connections do
		c:Disconnect()
	end
	table.clear(connections)
	if stepConnection then
		stepConnection:Disconnect()
		stepConnection = nil
	end
	table.clear(voices)
	humanoid = nil
end

local function mute(child: Instance)
	if child:IsA("Sound") and table.find(MUTED, child.Name) then
		child.Volume = 0
	end
end

local function buildVoices(root: BasePart)
	for _, name in { FOOTSTEPS[1], FOOTSTEPS[2], JUMP } do
		local s = SoundKit.get(name)
		if s then
			baseVolume[name] = s.Volume
			basePitch[name] = s.PlaybackSpeed
			s.Parent = root
			voices[name] = s
		end
	end
end

local function emit(name: string, volume: number)
	local s = voices[name]
	if not s or not s.Parent then
		return
	end
	s.Volume = baseVolume[name] * volume
	s.PlaybackSpeed = basePitch[name] * (1 - PITCH_SCATTER + math.random() * PITCH_SCATTER * 2)
	s:Play()
end

local function step()
	emit(FOOTSTEPS[nextFoot], STEP_VOLUME)
	nextFoot = if nextFoot == 1 then 2 else 1
end

local function onStep(dt: number)
	local h = humanoid
	if not h then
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
end

-- The stride accumulator only runs while the humanoid reports movement, so a seated driver,
-- a menu-idling player and a dead one all cost nothing per frame.
local function setStepping(active: boolean)
	if active == (stepConnection ~= nil) then
		return
	end
	if active then
		stepConnection = RunService.Heartbeat:Connect(onStep)
	else
		stepConnection:Disconnect()
		stepConnection = nil
		travelled = 0
	end
end

local function onCharacter(character: Model)
	releaseCharacter()

	local h = character:WaitForChild("Humanoid", 10) :: Humanoid?
	local root = character:WaitForChild("HumanoidRootPart", 10) :: BasePart?
	if not (h and root) or character.Parent == nil then
		return
	end
	humanoid = h
	travelled = 0

	for _, child in root:GetChildren() do
		mute(child)
	end
	-- The default sounds are parented in by RbxCharacterSounds, which can land after the root does.
	track(root.ChildAdded:Connect(mute))

	buildVoices(root)

	track(h.Jumping:Connect(function(active: boolean)
		if active then
			emit(JUMP, 1)
		end
	end))
	track(h.Running:Connect(function(speed: number)
		setStepping(speed >= MIN_SPEED)
	end))
	track(h.Died:Connect(function()
		setStepping(false)
	end))
end

function CharacterSfxController:Init() end

function CharacterSfxController:Start()
	if player.Character then
		task.spawn(onCharacter, player.Character)
	end
	player.CharacterAdded:Connect(onCharacter)
end

return CharacterSfxController
