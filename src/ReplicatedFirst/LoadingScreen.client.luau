--!strict
--@title: LoadingScreen
--[[@description:
	Boot loading screen (ReplicatedFirst). Removes the Roblox default and shows the authored animated
	"Loading" GUI — moved into PlayerGui so its Background.LocalScript can render the logo intro (it
	reads PlayerGui.Loading.AbsoluteSize; a ScreenGui left in ReplicatedFirst never renders).

	Holds until three things are true: the world has replicated (game.Loaded), the profile has landed
	(player.leaderstats, which DataService builds on load), and the logo intro has finished its run.
	Waiting on the intro as well as on readiness is the point — a fast load used to cut the animation
	off mid-flight, which is what made the screen look broken rather than quick.

	On the way out it stamps Players.LocalPlayer:SetAttribute("BootScreenDone"). That is the signal
	anything which must not start under the loading screen waits on — MusicController is the first
	such reader. A failsafe guarantees the overlay never traps the player, and stamps the attribute on
	the way past so a stuck screen can't leave the game permanently silent either.
]]

local ReplicatedFirst = game:GetService("ReplicatedFirst")
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")

ReplicatedFirst:RemoveDefaultLoadingScreen()

local FAILSAFE_SECONDS = 30
-- Don't flash past the intro on an already-cached load.
local MIN_SHOW = 2
-- Set by Background.LocalScript when the logo sequence has played out.
local INTRO_ATTR = "IntroDone"
-- Read by anything that must stay quiet until the overlay is gone.
local DONE_ATTR = "BootScreenDone"

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

-- The authored GUI only renders once it's in PlayerGui, so move it in immediately (its
-- Background.LocalScript starts in ReplicatedFirst but doesn't read AbsoluteSize until a few
-- seconds in, by which point this move has landed).
local loading = ReplicatedFirst:WaitForChild("Loading") :: ScreenGui
loading.IgnoreGuiInset = true
loading.DisplayOrder = 1000
loading.ResetOnSpawn = false
loading.Parent = playerGui

local function ready(): boolean
	return game:IsLoaded()
		and player:FindFirstChild("leaderstats") ~= nil
		and loading:GetAttribute(INTRO_ATTR) == true
end

local function fadeOut()
	local TIME = 0.5
	for _, d in loading:GetDescendants() do
		if d:IsA("ImageLabel") or d:IsA("ImageButton") then
			TweenService:Create(d, TweenInfo.new(TIME), { ImageTransparency = 1 }):Play()
		elseif d:IsA("TextLabel") or d:IsA("TextButton") then
			TweenService:Create(d, TweenInfo.new(TIME), { TextTransparency = 1, BackgroundTransparency = 1 }):Play()
		elseif d:IsA("Frame") or d:IsA("CanvasGroup") then
			TweenService:Create(d, TweenInfo.new(TIME), { BackgroundTransparency = 1 }):Play()
		end
	end
	task.wait(TIME + 0.05)
end

task.spawn(function()
	local start = os.clock()
	local deadline = start + FAILSAFE_SECONDS
	while (not ready() or os.clock() - start < MIN_SHOW) and os.clock() < deadline do
		task.wait(0.1)
	end
	if os.clock() >= deadline then
		warn(`[LoadingScreen] gave up after {FAILSAFE_SECONDS}s (loaded={game:IsLoaded()} `
			.. `data={player:FindFirstChild("leaderstats") ~= nil} intro={loading:GetAttribute(INTRO_ATTR)}); opening anyway`)
	end
	fadeOut()
	loading:Destroy()
	-- Stamped AFTER the overlay is gone, never before: everything waiting on this is waiting to be
	-- seen or heard, and a signal that fires early is the same bug as no signal at all.
	player:SetAttribute(DONE_ATTR, true)
end)
