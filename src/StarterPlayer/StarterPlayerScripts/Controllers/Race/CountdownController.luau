--@title: CountdownController
--[[@description: The race-start "3 / 2 / 1 / GO" overlay (SharedUI.Countdown). Ported off the old
	embedded LocalScript so behavior lives in a controller. The visuals are client-paced to the voice
	clip (numbers span CLIP_LENGTH, GO lands on its end) rather than the server's 1s ticks; the server
	GO (Countdown == 0) still owns race-start timing. Plays SoundKit "Countdown"/"Go". ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

local Network = require(ReplicatedStorage.Scripts.Network)
local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)
local RoundConfig = require(ReplicatedStorage.Config.RoundConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local GamepadNav = require(Controllers:WaitForChild("System"):WaitForChild("GamepadNavController"))
local InputGather = require(Controllers:WaitForChild("KartController"):WaitForChild("Input"):WaitForChild("InputGather"))
local Haptics = require(Controllers:WaitForChild("Shared"):WaitForChild("Haptics"))

local CountdownController = {}

local GO_SOUND = "Go"
local COUNTDOWN_SOUND = "Countdown" -- the "3-2-1" voice clip; numbers are paced across it
local CLIP_LENGTH = 2.875 -- length of the Countdown clip; the numbers span it
-- The horn used to fire the instant the voice clip ended, so it landed under the voice's own tail and
-- got lost. Hold a beat after "1", THEN punch GO in on its own — and loud, so it clears the voice +
-- the engines revving on the line. GO lands ~CLIP_LENGTH + GO_HOLD, still just before the server's GO.
local GO_HOLD = 0.35 -- anticipation beat between the last number and GO
local GO_VOLUME = 1 -- over the 0.5 authored default; the horn is the payoff, it should cut through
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

	UIAnim.tween(letter, TweenInfo.new(0.5), { ImageTransparency = 0 })
	if scale then
		UIAnim.tween(scale, TweenInfo.new(0.45, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 })
	end
	return letter
end

-- Hold GO up, then fade it out so the overlay clears (skipped if a newer sequence took over).
local function fadeOutGo(go: ImageLabel)
	task.delay(1, function()
		if shown ~= go then
			return
		end
		UIAnim.tween(go, TweenInfo.new(1.5), { ImageTransparency = 1 })
		task.delay(1.6, function()
			if shown == go then
				hideAll()
				shown = nil
			end
		end)
	end)
end

local function playSequence()
	-- The whole sequence still lands GO at ~CLIP_LENGTH (just before the server's GO at
	-- CountdownTime seconds), so the horn never fires after the karts are already released. The
	-- hold is carved OUT of the number pacing rather than added on top: numbers run a touch quicker,
	-- then "1" sits alone for GO_HOLD before the horn.
	local step = (CLIP_LENGTH - GO_HOLD) / RoundConfig.CountdownTime
	SoundKit.play(COUNTDOWN_SOUND, SoundService)
	for n = 1, RoundConfig.CountdownTime do
		showLetter(n)
		Haptics.tick(0.35) -- a beat per number: small motor only, so it reads as a click not a crash
		task.wait(step)
	end
	task.wait(GO_HOLD) -- hold on the last number so GO reads as its own moment, after the voice
	local go = showLetter(GO_INDEX)
	Haptics.impulse(0.7) -- GO gets the big motor: the one moment the pad should shove, not tick
	SoundKit.play(GO_SOUND, SoundService, GO_VOLUME)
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
	-- The last possible moment to be sure no picker still owns the player: 3-2-1 means every selection
	-- screen is behind us. A pointer that survives into the race eats the stick you steer with, and a
	-- leaked uiLocked is worse still — it parks the kart for the whole race with no way to clear it.
	-- Both are idempotent, so this costs nothing when nothing leaked.
	GamepadNav.releasePointer()
	InputGather.uiLocked = false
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
