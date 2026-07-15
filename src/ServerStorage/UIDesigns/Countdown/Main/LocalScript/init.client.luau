local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

local TweenService = require(script:WaitForChild("Tweener"))

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local SoundKit = require(Shared:WaitForChild("SoundKit"))
local RoundConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("RoundConfig"))

local UI = script.Parent -- Background frame holding the "3"/"2"/"1"/"GO" images (named 1..4)

-- TEMP: flip on to loop the countdown on join (Studio only) for tuning the sound-vs-visual sync.
-- Set back to false (or delete the block at the bottom) before shipping.
local AUTOPLAY_PREVIEW = false

local GO_SOUND = "Go"
local COUNTDOWN_SOUND = "Countdown" -- the "3-2-1" voice clip; numbers are paced across it
local CLIP_LENGTH = 2.875 -- length of the Countdown clip; GO lands on its end
local GO_INDEX = RoundConfig.CountdownTime + 1 -- the "GO" image sits right after the numbers

local shown: ImageLabel? = nil

local function hideAll()
	for i = 1, GO_INDEX do
		local letter = UI:FindFirstChild(tostring(i))
		if letter then
			letter.Visible = false
		end
	end
end

-- Pop one image in: fade from transparent while it bounces down from 2x scale.
local function showLetter(index: number): ImageLabel?
	local letter = UI:FindFirstChild(tostring(index)) :: ImageLabel?
	if not letter then
		return nil
	end
	if shown then
		shown.Visible = false
	end
	shown = letter

	letter.ImageTransparency = 1
	letter.UIScale.Scale = 2
	letter.Visible = true

	TweenService:Tween(letter, TweenInfo.new(0.5), { ImageTransparency = 0 })
	TweenService:TweenBounce(letter.UIScale, { Scale = 1 })
	return letter
end

-- Hold GO up, then fade it out so the overlay clears (skipped if a newer sequence took over).
local function fadeOutGo(go: ImageLabel)
	task.delay(1, function()
		if shown ~= go then
			return
		end
		TweenService:Tween(go, TweenInfo.new(1.5), { ImageTransparency = 1 })
		task.delay(1.6, function()
			if shown == go then
				hideAll()
				shown = nil
			end
		end)
	end)
end

-- The visuals are client-driven so they can be paced to the voice clip (the numbers span CLIP_LENGTH,
-- GO lands on its end) rather than the server's 1s ticks. The server GO still owns race-start timing.
local function playSequence()
	local step = CLIP_LENGTH / RoundConfig.CountdownTime
	SoundKit.play(COUNTDOWN_SOUND, SoundService)
	for n = 1, RoundConfig.CountdownTime do
		showLetter(n)
		task.wait(step)
	end
	local go = showLetter(GO_INDEX)
	SoundKit.play(GO_SOUND, SoundService)
	if go then
		fadeOutGo(go)
	end
end

-- Match.luau ticks the Countdown event down every second; the first tick just starts our own timeline.
local running = false
local function onCountdown(count: number)
	if running or count <= 0 then
		return
	end
	running = true
	task.spawn(function()
		playSequence()
		running = false
	end)
end

hideAll()
Network.OnClientEvent("Countdown"):Connect(onCountdown)

if AUTOPLAY_PREVIEW and game:GetService("RunService"):IsStudio() then
	task.spawn(function()
		while true do
			playSequence()
			task.wait(4)
		end
	end)
end
