--@title: LobbyTrackAnimator
--[[@description:
	Plays the looping "driving the lobby track" animation on each showcase kart under
	Workspace.Lobby.Lobby Animations, locally, and gives each one its kart's wheel trails.
	The karts are AnimationController-driven props (no Humanoid), so the clip replicates to
	nobody -- each client plays its own. No-op outside the lobby place (folder absent = nothing to do).

	Settings > Karts > Lobby Karts strips this a layer at a time (trails -> clips -> the karts
	themselves); see Shared/MotionTuning.
]]

local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MotionTuning = Import("MotionTuning")
local Transitions = Import("Transitions")
local WheelTrails = Import("WheelTrails")

local TRACK_ANIMS: { [string]: string } = {
	Kart3 = "rbxassetid://117488357018402",
	Kart4 = "rbxassetid://111127428637339",
	Kart6 = "rbxassetid://96326037716080",
	Kart7 = "rbxassetid://125268877488388",
}

-- These props have no kart state to read, and the clip never stops, so they trail unconditionally.
local DRIVING_STATE = { onGround = true, velocity = 100 }

-- The karts sit ~200 studs from LobbySpawn, past the guaranteed streaming radius, so their parts
-- arrive minutes after the model does -- and go again whenever the client is short on memory. There
-- is no frame on which binding once is correct; the loop is the mechanism, not a workaround for one.
local POLL = 1

type Bound = {
	kart: Model,
	animator: Animator,
	track: AnimationTrack?,
	trail: { detach: () -> () }?,
}

local LobbyTrackAnimator = {}

local bound: { [string]: Bound } = {}
-- A hidden kart is parented OUT of the local scene, not destroyed: the server's copy is untouched, so
-- the rung is walked back by handing the model its folder again.
local hidden: { [string]: { model: Model, parent: Instance } } = {}
local running = false

local function trackFolder(): Instance?
	local lobby = Workspace:FindFirstChild("Lobby")
	return lobby and lobby:FindFirstChild("Lobby Animations")
end

local function alive(b: Bound): boolean
	return b.kart.Parent ~= nil and b.animator.Parent ~= nil and WheelTrails.ready(b.kart)
end

local function release(kartId: string)
	local b = bound[kartId]
	if not b then
		return
	end
	bound[kartId] = nil
	if b.trail then
		b.trail.detach()
	end
	if b.track then
		if b.animator.Parent then
			b.track:Stop()
		end
		b.track:Destroy()
	end
end

local function tryBind(folder: Instance, kartId: string, animId: string)
	local kart = folder:FindFirstChild(kartId)
	if not (kart and kart:IsA("Model")) then
		return
	end
	local controller = kart:FindFirstChildOfClass("AnimationController")
	local animator = controller and controller:FindFirstChildOfClass("Animator")
	if not (animator and WheelTrails.ready(kart :: Model)) then
		return
	end

	local track: AnimationTrack? = nil
	if not MotionTuning.kartsStop("clips") then
		local anim = Instance.new("Animation")
		anim.AnimationId = animId
		track = (animator :: Animator):LoadAnimation(anim)
		;(track :: AnimationTrack).Looped = true
		;(track :: AnimationTrack):Play()
	end

	bound[kartId] = {
		kart = kart :: Model,
		animator = animator :: Animator,
		track = track,
		trail = if MotionTuning.kartsStop("trails")
			then nil
			else WheelTrails.attach(kart :: Model, DRIVING_STATE :: any, kartId, true),
	}
end

local function unhide()
	for kartId, h in hidden do
		hidden[kartId] = nil
		-- A restream while it was out hands the folder a fresh copy; ours is then the stale one and is
		-- dropped rather than parented back on top of it.
		if h.parent.Parent and not h.parent:FindFirstChild(kartId) then
			h.model.Parent = h.parent
		end
	end
end

local function hide(folder: Instance)
	for kartId in TRACK_ANIMS do
		if hidden[kartId] then
			continue
		end
		local kart = folder:FindFirstChild(kartId)
		if kart and kart:IsA("Model") then
			release(kartId)
			hidden[kartId] = { model = kart :: Model, parent = folder }
			kart.Parent = nil
		end
	end
end

local function watch()
	if running then
		return
	end
	running = true
	task.spawn(function()
		while running do
			local folder = trackFolder()
			if folder then
				if MotionTuning.kartsStop("karts") then
					hide(folder)
				else
					unhide()
					for kartId, animId in TRACK_ANIMS do
						local b = bound[kartId]
						if b and not alive(b) then
							release(kartId)
							b = nil
						end
						if not b then
							tryBind(folder, kartId, animId)
						end
					end
				end
			end
			task.wait(POLL)
		end
	end)
end

local function stop()
	running = false
	for kartId in TRACK_ANIMS do
		release(kartId)
	end
	unhide()
end

function LobbyTrackAnimator:Start()
	if not trackFolder() then
		return
	end
	-- Dropped rather than reconfigured: the poll rebinds within a second, which is what decides
	-- whether a kart gets a clip and a trail at all.
	MotionTuning.onChanged(function()
		for kartId in TRACK_ANIMS do
			release(kartId)
		end
	end)
	Transitions.register("LobbyTrackAnimator", {
		zones = { Transitions.Zone.Lobby, Transitions.Zone.Queue, Transitions.Zone.Garage },
		enter = watch,
		exit = stop,
		audit = function()
			return if next(bound) then "showcase karts still animating" else nil
		end,
	})
end

return LobbyTrackAnimator
