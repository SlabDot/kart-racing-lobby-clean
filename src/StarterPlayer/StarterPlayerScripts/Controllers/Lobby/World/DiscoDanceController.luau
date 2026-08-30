--!strict
--@title: DiscoDanceController
--[[@description: While the Disco Party runs, a standing lobby player's character dances, swapping to
	another clip every few seconds. Only the LOCAL character: Roblox replicates a client's own Animator
	to everyone, so animating the other characters seen here would double what their owner already sent.
	Clips are loaded on demand and released with the character. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage.Config.DiscoPartyConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local Shared = Controllers:WaitForChild("Shared")
local Conns = require(Shared:WaitForChild("Conns"))
local Loop = require(Shared:WaitForChild("Loop"))
local PlayerState = require(Shared:WaitForChild("PlayerState"))

local DiscoDanceController = {}

local player = Players.LocalPlayer

local clips: { Animation } = {}
local tracks: { AnimationTrack } = {}
local loadedFor: Model? = nil
local playing: AnimationTrack? = nil
local index = 0
local nextSwitch = 0

local function partyIsOn(): boolean
	if Workspace:GetAttribute(Config.Attr) == nil then
		return false
	end
	local ends = Workspace:GetAttribute(Config.EndsAttr)
	return typeof(ends) == "number" and os.time() < ends
end

local function stopDance()
	if playing then
		playing:Stop(Config.DanceFade)
		playing = nil
	end
end

local function drop()
	stopDance()
	for _, track in tracks do
		track:Destroy()
	end
	for _, clip in clips do
		clip:Destroy()
	end
	table.clear(tracks)
	table.clear(clips)
	loadedFor = nil
	index = 0
end

local function load(character: Model): boolean
	if loadedFor == character then
		return #tracks > 0
	end
	drop()

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local animator = humanoid and humanoid:FindFirstChildOfClass("Animator")
	if not animator then
		return false
	end
	loadedFor = character

	for _, id in Config.DanceAnims do
		local clip = Instance.new("Animation")
		clip.AnimationId = `rbxassetid://{id}`
		local ok, track = pcall(function()
			return (animator :: Animator):LoadAnimation(clip)
		end)
		if ok and track then
			track.Priority = Enum.AnimationPriority.Action
			track.Looped = true
			table.insert(clips, clip)
			table.insert(tracks, track)
		else
			clip:Destroy()
		end
	end

	-- A respawn destroys the rig and every track loaded on it; without this the next character dances
	-- against a table of dead tracks, and the party looks broken for whoever fell off the map.
	Conns.onRelease(character, function()
		if loadedFor == character then
			drop()
		end
	end)
	return #tracks > 0
end

-- Never over a walk, a jump or a seat: a dance played on a moving character is a player sliding across
-- the lobby in a T-pose, and Action priority means it would win.
local function canDance(humanoid: Humanoid): boolean
	if humanoid.Health <= 0 or humanoid.SeatPart ~= nil then
		return false
	end
	if humanoid.MoveDirection.Magnitude > 0.05 then
		return false
	end
	local state = humanoid:GetState()
	return state == Enum.HumanoidStateType.Running or state == Enum.HumanoidStateType.RunningNoPhysics
end

local function pick()
	local count = #tracks
	if count == 0 then
		return
	end
	local choice = if count > 1 then (index + math.random(count - 1) - 1) % count + 1 else 1
	local track = tracks[choice]
	stopDance()
	index = choice
	track:Play(Config.DanceFade)
	playing = track
	local low, high = Config.DanceSwitch[1], Config.DanceSwitch[2]
	nextSwitch = os.clock() + low + math.random() * (high - low)
end

local function step()
	local on = partyIsOn()
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")

	if not (on and character and humanoid and PlayerState.isLobby() and canDance(humanoid)) then
		stopDance()
		if not on then
			drop()
		end
		return
	end

	if not load(character :: Model) then
		return
	end
	if not playing or os.clock() >= nextSwitch then
		pick()
	end
end

function DiscoDanceController:Start()
	-- `or loadedFor`: a gate of plain partyIsOn parks the loop the instant the party expires, and the
	-- dance would hold for the rest of the session. Every path out has to leave one more tick.
	Loop.every(0.25, step, { active = function()
		return partyIsOn() or loadedFor ~= nil
	end, idle = 2 })
	Workspace:GetAttributeChangedSignal(Config.Attr):Connect(step)
end

return DiscoDanceController
