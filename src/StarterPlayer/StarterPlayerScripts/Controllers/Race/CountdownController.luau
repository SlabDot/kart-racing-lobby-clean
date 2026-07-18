--@title: CountdownController
--[[@description: The race-start "3 / 2 / 1 / GO" overlay (SharedUI.Countdown). Ported off the old
	embedded LocalScript so behavior lives in a controller. The visuals are client-paced to the voice
	clip (numbers span CLIP_LENGTH, GO lands on its end) rather than the server's 1s ticks; the server
	GO (Countdown == 0) still owns race-start timing. Plays SoundKit "Countdown"/"Go". ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")

local Network = require(ReplicatedStorage.Scripts.Network)
local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)
local RoundConfig = require(ReplicatedStorage.Config.RoundConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))

local CountdownController = {}

local GO_SOUND = "Go"
local COUNTDOWN_SOUND = "Countdown" -- the "3-2-1" voice clip; numbers are paced across it
local CLIP_LENGTH = 2.875 -- length of the Countdown clip; GO lands on its end
local GO_INDEX = RoundConfig.CountdownTime + 1 -- the "GO" image sits right after the numbers

local root: GuiObject? -- SharedUI.Countdown; holds the "3"/"2"/"1"/"GO" images named 1..GO_INDEX
local shown: ImageLabel? = nil

local function hideAll()
	if not root then
		return
	end
	for i = 1, GO_INDEX do
		local letter = root:FindFirstChild(tostring(i))
		if letter and letter:IsA("GuiObject") then
			letter.Visible = false
		end
	end
end

-- Pop one image in: fade from transparent while it bounces down from 2x scale.
local function showLetter(index: number): ImageLabel?
	local letter = root and root:FindFirstChild(tostring(index)) :: ImageLabel?
	if not letter then
		return nil
	end
	if shown then
		shown.Visible = false
	end
	shown = letter

	local scale = letter:FindFirstChildWhichIsA("UIScale")
	letter.ImageTransparency = 1
	if scale then
		scale.Scale = 2
	end
	letter.Visible = true

	TweenService:Create(letter, TweenInfo.new(0.5), { ImageTransparency = 0 }):Play()
	if scale then
		TweenService:Create(scale, TweenInfo.new(0.45, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
	end
	return letter
end

-- Hold GO up, then fade it out so the overlay clears (skipped if a newer sequence took over).
local function fadeOutGo(go: ImageLabel)
	task.delay(1, function()
		if shown ~= go then
			return
		end
		TweenService:Create(go, TweenInfo.new(1.5), { ImageTransparency = 1 }):Play()
		task.delay(1.6, function()
			if shown == go then
				hideAll()
				shown = nil
			end
		end)
	end)
end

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

-- The server ticks Countdown down every second; the first non-zero tick just starts our own timeline
-- (which paces itself to the clip). Later ticks + the 0/GO tick are owned by that timeline.
local running = false
local function onCountdown(count: number)
	if running or type(count) ~= "number" or count <= 0 then
		return
	end
	running = true
	task.spawn(function()
		playSequence()
		running = false
	end)
end

function CountdownController:Init() end

function CountdownController:Start()
	task.spawn(function()
		root = UI.wait("Countdown", 15) :: GuiObject?
		if not root then
			warn("[CountdownController] SharedUI.Countdown missing — race-start countdown disabled")
			return
		end
		hideAll()
		Network.OnClientEvent("Countdown"):Connect(onCountdown)
	end)
end

return CountdownController
