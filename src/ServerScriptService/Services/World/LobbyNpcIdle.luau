--!strict
--@title: LobbyNpcIdle
--[[@description:
	Idles the lobby's authored NPC rigs (Armin the merchant, Denis, Sunder). Each entry in NPCS names a rig and
	its clips: several are alternated on a loose timer so the NPC shifts pose instead of standing
	frozen, one just loops. Server-side so every client sees the same pose; the rigs ship an Animate
	LocalScript that never runs in Workspace, so nothing else drives them. A rig that isn't here (match
	place) is skipped.
]]

local Workspace = game:GetService("Workspace")

local LobbyNpcIdle = {}

local NPCS = {
	{ name = "Armin", ids = { 130424715731945, 128484301869806 } },
	{ name = "DenisAnim", ids = { 133087156738717 } },
	{ name = "R15Sunder", ids = { 113329831030851 } },
}

local FADE = 0.6
local DWELL_MIN, DWELL_MAX = 9, 16
-- A clip that is going to resolve does so in about a second; the ones that sit here are unmoderated or
-- wrongly owned, and waiting longer only delays the NPC's first idle.
local LOAD_TIMEOUT = 3
local FIND_TIMEOUT = 20

local rng = Random.new()

-- An animation owned by another creator loads as a track of Length 0 that plays nothing, so a clip
-- that never resolves is dropped rather than cycled into -- otherwise he freezes for a whole dwell.
local function loadTracks(animator: Animator, ids: { number }): { AnimationTrack }
	local tracks = {}
	for _, id in ids do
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
			track:Destroy()
			anim:Destroy()
		end
	end
	return tracks
end

-- A rig posed in Studio carries no Animator: the one on a live character is made by the Animate
-- script, which never runs out here.
local function animatorOf(humanoid: Humanoid): Animator
	local existing = humanoid:FindFirstChildOfClass("Animator")
	if existing then
		return existing
	end
	local animator = Instance.new("Animator")
	animator.Parent = humanoid
	return animator
end

-- An ANCHORED limb cannot be moved by its Motor6D, so a rig anchored part-by-part in Studio plays its
-- clip with nothing to show for it. Only the root keeps its anchor -- that is what holds the NPC where
-- it was placed while the joints drive everything hanging off it.
local function freeLimbs(npc: Model)
	local root = npc:FindFirstChild("HumanoidRootPart")
	for _, d in npc:GetDescendants() do
		if d:IsA("BasePart") and d ~= root then
			d.Anchored = false
		end
	end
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

local function idle(name: string, ids: { number })
	local npc = Workspace:FindFirstChild(name, true)
	local deadline = os.clock() + FIND_TIMEOUT
	while not npc and os.clock() < deadline do
		task.wait(0.5)
		npc = Workspace:FindFirstChild(name, true)
	end
	if not (npc and npc:IsA("Model")) then
		return
	end
	local humanoid = npc:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		warn(string.format("[LobbyNpcIdle] %s has no Humanoid to animate", npc:GetFullName()))
		return
	end
	freeLimbs(npc :: Model)
	local tracks = loadTracks(animatorOf(humanoid), ids)
	if #tracks > 0 then
		run(npc :: Model, tracks)
	end
end

function LobbyNpcIdle:Init() end

function LobbyNpcIdle:Start()
	for _, npc in NPCS do
		task.spawn(idle, npc.name, npc.ids)
	end
end

return LobbyNpcIdle
