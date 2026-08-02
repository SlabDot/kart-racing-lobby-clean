--!strict
--@title: LobbyNpcIdle
--[[@description:
	Idles the lobby's Armin merchant. Two authored idle clips, alternated on a loose timer so he
	shifts pose instead of standing frozen at the ability shop. Server-side so every client sees the
	same pose; the rig ships an Animate LocalScript that never runs in Workspace, so nothing else
	drives it. No NPC found (match place) = nothing to animate.
]]

local Workspace = game:GetService("Workspace")

local LobbyNpcIdle = {}

local NPC_NAME = "Armin"
local IDLE_IDS = { 130424715731945, 136053275150418 }
local FADE = 0.6
local DWELL_MIN, DWELL_MAX = 9, 16
local LOAD_TIMEOUT = 10

local rng = Random.new()

-- An animation owned by another creator loads as a track of Length 0 that plays nothing, so a clip
-- that never resolves is dropped rather than cycled into -- otherwise he freezes for a whole dwell.
local function loadTracks(animator: Animator): { AnimationTrack }
	local tracks = {}
	for _, id in IDLE_IDS do
		local anim = Instance.new("Animation")
		anim.AnimationId = "rbxassetid://" .. id
		anim.Parent = animator
		local track = animator:LoadAnimation(anim)
		track.Looped = true
		track.Priority = Enum.AnimationPriority.Idle
		local deadline = os.clock() + LOAD_TIMEOUT
		while track.Length == 0 and os.clock() < deadline do
			task.wait(0.1)
		end
		if track.Length > 0 then
			table.insert(tracks, track)
		else
			warn(string.format("[LobbyNpcIdle] animation %d never loaded (not owned by this game?)", id))
			track:Destroy()
			anim:Destroy()
		end
	end
	return tracks
end

local function run(npc: Model, tracks: { AnimationTrack })
	local index = 1
	tracks[index]:Play(FADE)
	while #tracks > 1 and npc.Parent do
		task.wait(rng:NextNumber(DWELL_MIN, DWELL_MAX))
		local previous = tracks[index]
		index = index % #tracks + 1
		tracks[index]:Play(FADE)
		previous:Stop(FADE)
	end
end

function LobbyNpcIdle:Init() end

function LobbyNpcIdle:Start()
	task.spawn(function()
		local npc = Workspace:FindFirstChild(NPC_NAME, true)
		local deadline = os.clock() + 20
		while not npc and os.clock() < deadline do
			task.wait(0.5)
			npc = Workspace:FindFirstChild(NPC_NAME, true)
		end
		if not (npc and npc:IsA("Model")) then
			return
		end
		local humanoid = npc:FindFirstChildOfClass("Humanoid")
		local animator = humanoid and humanoid:FindFirstChildOfClass("Animator")
		if not animator then
			warn(string.format("[LobbyNpcIdle] %s has no Humanoid/Animator to animate", npc:GetFullName()))
			return
		end
		local tracks = loadTracks(animator :: Animator)
		if #tracks == 0 then
			return
		end
		run(npc :: Model, tracks)
	end)
end

return LobbyNpcIdle
