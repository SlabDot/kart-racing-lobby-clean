--@title: LobbyTrackAnimator
--[[@description:
	Plays the looping "driving the lobby track" animation on each showcase kart under
	Workspace.Lobby.Lobby Animations, locally. The karts are AnimationController-driven
	props (no Humanoid), so the clip replicates to nobody -- each client plays its own.
	No-op outside the lobby place (folder absent = nothing to do).
]]

local Workspace = game:GetService("Workspace")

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
		end
	end
end

return LobbyTrackAnimator
