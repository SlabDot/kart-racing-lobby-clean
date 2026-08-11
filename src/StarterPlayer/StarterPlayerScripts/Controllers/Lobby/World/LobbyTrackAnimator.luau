--@title: LobbyTrackAnimator
--[[@description:
	Plays the looping "driving the lobby track" animation on each showcase kart under
	Workspace.Lobby.Lobby Animations, locally, and gives each one its kart's wheel trails.
	The karts are AnimationController-driven props (no Humanoid), so the clip replicates to
	nobody -- each client plays its own. No-op outside the lobby place (folder absent = nothing to do).
]]

local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local WheelTrails = Import("WheelTrails")

local TRACK_ANIMS: { [string]: string } = {
	Kart3 = "rbxassetid://117488357018402",
	Kart4 = "rbxassetid://111127428637339",
	Kart6 = "rbxassetid://96326037716080",
	Kart7 = "rbxassetid://125268877488388",
}

local LobbyTrackAnimator = {}

local function play(kart: Model, animId: string)
	local controller = kart:FindFirstChildOfClass("AnimationController")
	local animator = controller and controller:FindFirstChildOfClass("Animator")
	if not animator then
		warn("[LobbyTrackAnimator] " .. kart.Name .. " has no Animator; skipping")
		return
	end
	local anim = Instance.new("Animation")
	anim.AnimationId = animId
	local track = (animator :: Animator):LoadAnimation(anim)
	track.Looped = true
	track:Play()
end

-- These props have no kart state to read, and the clip never stops, so they trail unconditionally.
local DRIVING_STATE = { onGround = true, velocity = 100 }

local STREAM_TIMEOUT = 30

-- The karts sit far enough from spawn that streaming delivers the model (and its AnimationController)
-- before the VFX parts the trail hangs off, so attaching on the Start frame silently gets nothing.
local function trailWhenStreamedIn(kart: Model, kartId: string)
	task.spawn(function()
		local deadline = os.clock() + STREAM_TIMEOUT
		while not WheelTrails.ready(kart) do
			if not kart.Parent or os.clock() > deadline then
				warn("[LobbyTrackAnimator] " .. kartId .. " never streamed its trail anchors; no trail")
				return
			end
			task.wait(0.25)
		end
		WheelTrails.attach(kart, DRIVING_STATE :: any, kartId, true)
	end)
end

function LobbyTrackAnimator:Start()
	local lobby = Workspace:FindFirstChild("Lobby")
	local folder = lobby and lobby:FindFirstChild("Lobby Animations")
	if not folder then
		return
	end
	for name, animId in TRACK_ANIMS do
		local kart = folder:FindFirstChild(name)
		if kart and kart:IsA("Model") then
			play(kart, animId)
			trailWhenStreamedIn(kart, name)
		end
	end
end

return LobbyTrackAnimator
