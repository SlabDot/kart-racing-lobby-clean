--@title: CountdownController
--[[@description: The race-start "3 / 2 / 1 / GO" overlay (SharedUI.Countdown). The visuals are paced
	to the voice clip (numbers span CLIP_LENGTH, GO lands on its end) but ANCHORED to the server clock
	instant the karts are released — the scene's CountdownEndsAt. That makes the sequence a clock you
	join rather than a cutscene you replay: a spectator who starts watching on "2" gets 2-1-GO, not
	3-2-1-GO. The legacy reserved match place has no per-match scene and still ticks a remote; a tick
	is read as "GO is `count` seconds away" and runs the same timeline. Plays SoundKit "Countdown"/"Go". ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

local Network = require(ReplicatedStorage.Scripts.Network)
local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)
local RoundConfig = require(ReplicatedStorage.Config.RoundConfig)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local Predicted = require(ReplicatedStorage.Scripts.Kart.Util.Predicted)
local Tweener = require(ReplicatedStorage.Scripts.Tweener)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local SeriesTop = Import("SeriesTop")

local Controllers = script:FindFirstAncestor("Controllers")
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))
local Loop = require(Controllers:WaitForChild("Shared"):WaitForChild("Loop"))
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
-- The number lands from ABOVE its size: it starts at START_SCALE and eases back down past its resting
-- size. Slamming down is the beat — grown in from nothing it reads as a label arriving instead.
local START_SCALE = 2
local SLAM_TIME = 0.45
local FADE_IN = 0.5
-- Tune in later than this past the horn and the countdown is simply over — showing GO to someone
-- who arrived mid-first-lap is worse than showing them nothing.
local GO_LATE_GRACE = 1
-- How often we look for a countdown to join. Polled rather than bound to the attribute because the
-- scene we care about changes under us (a spectator cycles matches), and re-binding a signal per
-- target is more moving parts than one cheap FindFirstChild.
local WATCH_INTERVAL = 0.1

local player = Players.LocalPlayer

local root: GuiObject? -- SharedUI.Countdown; holds the "3"/"2"/"1"/"GO" images named 1..GO_INDEX
local shown: ImageLabel? = nil

-- RESOLVED BY PATH, AND VALIDATED. "Countdown" is not a unique name any more: the quest board, the
-- stock shop and the hourly shelf each ship a restock CLOCK whose digits are a TextLabel called
-- Countdown, and UI.wait's recursive lookup makes no promise about which of the four it returns --
-- it handed back the daily-task clock. Every number was then written into a label with no images
-- under it, so the overlay played its voice and its horn and drew nothing at all.
--
-- The numbered images are what makes a node THE overlay, so that is what this asks, rather than
-- trusting either the name or the container on its own.
local CONTAINER = "SharedUI"

local function isOverlay(node: Instance?): boolean
	return node ~= nil and node:IsA("GuiObject") and node:FindFirstChild("1") ~= nil
end

local function findRoot(timeout: number): GuiObject?
	local deadline = os.clock() + timeout
	while true do
		local container = UI.get(CONTAINER)
		local node = container and container:FindFirstChild("Countdown")
		if not isOverlay(node) then
			node = nil
			-- Wherever else the art may have been re-parented to, but still only a node carrying numbers.
			local gui = player:FindFirstChild("PlayerGui")
			for _, d in if gui then gui:GetDescendants() else {} do
				if d.Name == "Countdown" and isOverlay(d) then
					node = d
					break
				end
			end
		end
		if node then
			return node :: GuiObject
		end
		if os.clock() >= deadline then
			return nil
		end
		task.wait(0.1)
	end
end

-- THE ROOT'S VISIBILITY IS OURS. Nothing else owns it: SharedUI.Countdown is a plain Frame in a
-- container. So the authored rest state decided whether the overlay worked — with the frame switched
-- off in Studio the numbers were
-- still being made Visible inside an invisible parent, which is a countdown you can hear and cannot
-- see. Owning it here means the art can rest either way.
-- A SERIES LETTERS THE COUNT INTO ITS OWN PLATE (SeriesTop, the authored `Countdown` label at the top),
-- so drawing the full-screen numbers as well is the same count twice on one screen. Only the DRAWING
-- stands down: the sequence still runs, which is what plays the voice clip and the horn and what
-- releases the pointer and uiLocked -- and a leaked uiLocked parks the kart for the whole race.
-- `active()` is the plate's own "this is a series AND I have art", so a place without the plate keeps
-- the overlay.
local function plateCarriesCount(): boolean
	local ok, active = pcall(SeriesTop.active)
	return ok and active == true
end

local function setRoot(on: boolean)
	local r = root
	if r then
		r.Visible = on and not plateCarriesCount()
	end
end

local function hideAll()
	setRoot(false)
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

-- Pop one image in: fade from transparent while it bounces down from START_SCALE.
local function showLetter(index: number): ImageLabel?
	local letter = root and root:FindFirstChild(tostring(index)) :: ImageLabel?
	if not letter then
		return nil
	end
	if shown then
		shown.Visible = false
	end
	shown = letter

	letter.ImageTransparency = 1

	-- HudScale publishes the resting size as _hudBase when it manages a node; landing on a flat 1
	-- would undo the viewport fit on a phone.
	local scale = letter:FindFirstChildOfClass("UIScale")
	local base = 1
	if scale then
		local authored = scale:GetAttribute("_hudBase")
		base = if type(authored) == "number" then authored else 1
		Tweener:Stop(scale, "Scale") -- a number cut off mid-motion still owns the property
		scale.Scale = base * START_SCALE
	end
	setRoot(true) -- the frame the numbers live in, not just the number
	letter.Visible = true

	UIAnim.tween(letter, TweenInfo.new(FADE_IN), { ImageTransparency = 0 })
	if scale then
		UIAnim.tween(scale, TweenInfo.new(SLAM_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
			{ Scale = base })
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

local function waitUntil(serverT: number)
	local remaining = serverT - workspace:GetServerTimeNow()
	if remaining > 0 then
		task.wait(remaining)
	end
end

-- Bumped per sequence so a countdown that is superseded (a spectator switching to a match that is
-- also starting) can't keep driving the overlay from its own thread.
local seqGen = 0

-- `releaseAt` is the server-clock instant the karts go, on the shared clock. Every beat below is
-- placed against it rather than against elapsed local time, so joining halfway in costs nothing:
-- we work out which number is on screen right now and carry on from there.
--
-- The visual timeline is a touch SHORTER than the server's countdown (the voice clip is 2.875s
-- against 3), which is deliberate and preserved here — the horn lands just before the release
-- rather than just after it.
local function playSequence(releaseAt: number)
	seqGen += 1
	local gen = seqGen

	local startAt = releaseAt - RoundConfig.CountdownTime
	-- The hold is carved OUT of the number pacing rather than added on top: numbers run a touch
	-- quicker, then the last one sits alone for GO_HOLD before the horn.
	local step = (CLIP_LENGTH - GO_HOLD) / RoundConfig.CountdownTime
	local goAt = startAt + CLIP_LENGTH
	local elapsed = workspace:GetServerTimeNow() - startAt

	if elapsed < CLIP_LENGTH then
		-- Which number is on screen RIGHT NOW. Clamped, so arriving inside the GO_HOLD beat still
		-- shows the last number for its remainder instead of a blank screen.
		local first = math.clamp(math.floor(elapsed / step) + 1, 1, RoundConfig.CountdownTime)
		-- Seek the voice to where the numbers are, or it counts "3" over a "2" on screen. Skipped
		-- entirely once the numbers are done — only the horn is left to play.
		if elapsed < CLIP_LENGTH - GO_HOLD then
			local voice = SoundKit.play(COUNTDOWN_SOUND, SoundService)
			if voice and elapsed > 0.15 then
				voice.TimePosition = elapsed
			end
		end
		for n = first, RoundConfig.CountdownTime do
			if seqGen ~= gen then
				return
			end
			showLetter(n)
			Haptics.tick(0.35) -- a beat per number: small motor only, so it reads as a click not a crash
			waitUntil(startAt + n * step)
		end
	end

	if seqGen ~= gen then
		return
	end
	waitUntil(goAt)
	if seqGen ~= gen then
		return
	end
	local go = showLetter(GO_INDEX)
	Haptics.impulse(0.7) -- GO gets the big motor: the one moment the pad should shove, not tick
	SoundKit.play(GO_SOUND, SoundService, GO_VOLUME)
	if go then
		fadeOutGo(go)
	end
end

-- The match we're racing in, or failing that the one we're watching. A spectator receives none of a
-- match's remotes, so both cases resolve through the same door: the scene folder, which replicates to
-- anyone it's streamed to.
local function activeMatchId(): string?
	local mine = player:GetAttribute(MatchLayer.KART_ATTR)
	if typeof(mine) == "string" and mine ~= "" then
		return mine
	end
	local watched = MatchLayer.viewLayer(player)
	return if watched ~= "" then watched else nil
end

-- Which release instant we've already run, so the same countdown can't start twice. Both sources
-- describe the SAME moment — the scene attribute exactly, a remote tick to within its own latency —
-- so they dedupe against each other on the instant rather than needing to know about each other. It
-- is also what collapses the legacy tick stream (3, 2, 1 all name one release) into one sequence.
local lastRelease: number? = nil
local RELEASE_SAME = 1.5

-- THE HORN AND THE HANDBRAKE USED TO ARRIVE BY DIFFERENT ROADS. This overlay is anchored to the
-- shared server clock, so GO lands on the beat whatever the ping; the actual release is a
-- KartDriveEnable remote the server fires at the same instant, which then costs a downstream trip.
-- At 300ms that is GO on screen and a kart that will not move for another ~150ms — the player reads
-- it as the countdown being slow, because the one part of it they can check is late.
--
-- So release on the clock we are already trusting to draw the horn. The server's remote still lands a
-- moment later and still has the last word (it is what re-locks a race called off between); this only
-- decides that a race which IS starting starts for us on time. Nothing is granted that the server
-- would refuse — a kart still Parked server-side has its poses ignored either way.
local function releaseOnGo(releaseAt: number)
	if not Predicted.enabled() then
		return
	end
	task.spawn(function()
		waitUntil(releaseAt)
		-- Only ever opens the gate. A lock raised while we waited (an abandoned race) is the server's
		-- to hold, and this must not reopen it.
		if workspace:GetServerTimeNow() >= releaseAt then
			InputGather.driveEnabled = true
		end
	end)
end

local function start(releaseAt: number, racingMyself: boolean)
	if workspace:GetServerTimeNow() > releaseAt + GO_LATE_GRACE then
		return -- the horn is long gone; this is a race in progress, not a start
	end
	if lastRelease and math.abs(releaseAt - lastRelease) < RELEASE_SAME then
		return
	end
	lastRelease = releaseAt
	if racingMyself then
		releaseOnGo(releaseAt)
		-- The last possible moment to be sure no picker still owns the player: 3-2-1 means every
		-- selection screen is behind us. A pointer that survives into the race eats the stick you
		-- steer with, and a leaked uiLocked is worse still — it parks the kart for the whole race with
		-- no way to clear it. Both are idempotent, so this costs nothing when nothing leaked. NOT for a
		-- spectator: they may be driving a menu with that pointer, and no countdown should take it.
		GamepadNav.releasePointer()
		InputGather.uiLocked = false
	end
	task.spawn(playSequence, releaseAt)
end

function CountdownController:Init() end

function CountdownController:Start()
	task.spawn(function()
		root = findRoot(15)
		if not root then
			warn(`[CountdownController] no Countdown frame carrying the numbered images (1..{GO_INDEX}) `
				.. "under SharedUI — race-start countdown disabled")
			return
		end
		hideAll()

		-- Instanced matches: join whatever countdown the scene says is running — ours, or the one we
		-- are watching. This is the whole spectator path; they get no remotes at all.
		-- Gated on having a match to watch at all, which is the first thing the body used to ask.
		Loop.every(WATCH_INTERVAL, function()
			local id = activeMatchId()
			local scene = if id then MatchScene.scene(id) else nil
			local releaseAt = scene and scene:GetAttribute("CountdownEndsAt")
			if typeof(releaseAt) == "number" then
				start(releaseAt, player:GetAttribute(MatchLayer.KART_ATTR) == id)
			end
		end, {
			active = function()
				return activeMatchId() ~= nil
			end,
		})

		-- Legacy reserved match place (RoundService ticks every member): no per-match scene, so the
		-- tick is all there is. Read as "GO is `count` away" and run the same clock-anchored timeline,
		-- which means a client that only hears "2" starts at 2 rather than replaying from 3.
		Network.onClient("Countdown", function(count)
			if type(count) ~= "number" or count <= 0 then
				return
			end
			-- A tick is only worth anything where nothing better exists: it dates the release from when
			-- the packet LANDED, so it carries one trip of error the scene attribute doesn't. Where both
			-- are available the racer should be anchored to the same instant as the spectators.
			local id = activeMatchId()
			local scene = if id then MatchScene.scene(id) else nil
			if scene and typeof(scene:GetAttribute("CountdownEndsAt")) == "number" then
				return
			end
			start(workspace:GetServerTimeNow() + count, true)
		end)
	end)
end

return CountdownController
