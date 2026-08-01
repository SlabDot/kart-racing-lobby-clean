--@title: RaceBannerController
--[[@description: The full-screen race banners, all on one authored frame (SharedUI.RaceBanner).
	Config.BannerConfig picks the word + line art, size and sting; the slam is animated here (the
	word drops onto a line that wipes open under it). Triggers:
		VICTORY / DEFEAT — ShowBanner, sent per racer as PostRace opens, ahead of the win panel
		OVERTIME         — RaceOvertime, when the buzzer finds the leaders tied on laps
		+1 LAP           — LapUpdated, on the local player's own lap (not during sudden death)
	/banner <kind> plays any of them on demand. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

local Network = require(ReplicatedStorage.Scripts.Network)
local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)
local BannerConfig = require(ReplicatedStorage.Config.BannerConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))

local RaceBannerController = {}

local player = Players.LocalPlayer

local HOLD = 2.4
-- The line opens FIRST and the word lands on it: the wipe is the wind-up, the slam is the beat.
local LINE_OPEN = 0.26
local WORD_LEAD = 0.08 -- the word starts falling while the line is still opening
local WORD_DROP = 0.34
local FLARE = 0.16 -- the line's overshoot as the word lands
-- Exit: a squash of anticipation, then it launches up and out. A banner that only fades leaves the
-- screen feeling abandoned — and this one is handing over to the win panel, so it has to clear with
-- intent. Total exit is DIP_TIME + OUT_TIME; the server's lead before the podium is sized to it.
local DIP_TIME = 0.09
local OUT_TIME = 0.4
local LINE_OUT_TIME = 0.3 -- the rule clears first, so the word is the last thing to leave

local WORD_START_SCALE = 1.9
local WORD_DROP_HEIGHT = 0.16 -- scale units above its rest pose
local WORD_TILT = -4
local DRIFT_SCALE = 1.03 -- slow swell across the hold, so it isn't a frozen sticker
local EXIT_DIP = 0.94
local EXIT_SCALE = 1.3
local EXIT_RISE = 0.07 -- scale units it travels up on the way out
local EXIT_TILT = 3
local FLARE_WIDTH = 1.08

local WIPE = TweenInfo.new(LINE_OPEN, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local SLAM = TweenInfo.new(WORD_DROP, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local FLARE_OUT = TweenInfo.new(FLARE, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local DIP = TweenInfo.new(DIP_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
-- Quart In, not Back In: the dip above IS the anticipation, and Back would add a second one.
local OUT = TweenInfo.new(OUT_TIME, Enum.EasingStyle.Quart, Enum.EasingDirection.In)
local LINE_OUT = TweenInfo.new(LINE_OUT_TIME, Enum.EasingStyle.Quart, Enum.EasingDirection.In)

local root: GuiObject? = nil
local word: ImageLabel? = nil
local line: ImageLabel? = nil
local wordHome: UDim2? = nil
local lineHome: UDim2? = nil
local wordScale: UIScale? = nil
local generation = 0
local overtime = false

local sting: Sound? = nil

local function stopSting()
	if sting then
		sting:Destroy()
		sting = nil
	end
end

local function hide()
	generation += 1
	overtime = false -- any phase edge ends the sudden-death window
	stopSting()
	if root then
		root.Visible = false
	end
end

-- The Line keeps the AUTHORED width and takes its height from the art's own aspect, so every
-- banner's rule spans the same span whatever the upload's proportions (and whatever the screen's).
-- Recomputed per reveal rather than cached: it depends on the frame's pixel size, which moves with
-- the window and with HudScale.
local function restScale(art: any): number
	return tonumber(art.scale) or 1
end

local function lineSizeFor(art: any): UDim2
	local widthScale = (lineHome :: UDim2).X.Scale * restScale(art)
	local frame = (root :: GuiObject).AbsoluteSize
	local aspect = tonumber(art.lineAspect)
	if not aspect or aspect <= 0 or frame.X <= 0 or frame.Y <= 0 then
		return lineHome :: UDim2
	end
	return UDim2.fromScale(widthScale, (widthScale * frame.X / aspect) / frame.Y)
end

-- One banner, in four beats: the line wipes open (wind-up), the word drops onto it oversized and
-- overshoots into its authored pose (the beat), both swell slowly through the hold, then the whole
-- thing bursts outward and fades. Every pose is relative to what the designer authored, so resizing
-- the art in Studio changes the banner without touching this.
local function play(kind: string)
	local gui, w, l = root, word, line
	if not (gui and w and l and wordHome and lineHome and wordScale) then
		return
	end
	local art = BannerConfig[kind]
	if not art then
		warn(`[RaceBanner] no banner named '{kind}' in BannerConfig`)
		return
	end
	generation += 1
	stopSting() -- a second banner cuts the first one's sting rather than layering onto it
	local myGen = generation
	local home = wordHome :: UDim2
	local lineSize = lineSizeFor(art)
	local scale = wordScale :: UIScale
	-- Every scale below is a MULTIPLE of the banner's resting size, so a small banner slams, swells
	-- and exits with the same proportions as a full-size one.
	local rest = restScale(art)

	w.Image = art.word
	l.Image = art.line

	w.Position = home + UDim2.fromScale(0, -WORD_DROP_HEIGHT)
	w.ImageTransparency = 1
	w.Rotation = WORD_TILT
	scale.Scale = WORD_START_SCALE * rest
	l.Size = UDim2.new(UDim.new(0, 0), lineSize.Y)
	l.ImageTransparency = 0
	gui.Visible = true

	UIAnim.tween(l, WIPE, { Size = lineSize })
	task.delay(WORD_LEAD, function()
		if generation ~= myGen or not w.Parent then
			return
		end
		UIAnim.tween(w, SLAM, { Position = home, Rotation = 0 })
		UIAnim.tween(scale, SLAM, { Scale = rest })
		UIAnim.tween(w, TweenInfo.new(0.1), { ImageTransparency = 0 })
	end)

	-- Impact: the frame kicks and the line flares wider, then settles — the word landing has to hit
	-- something, or the drop reads as a slide.
	local impactAt = WORD_LEAD + WORD_DROP * 0.55
	task.delay(impactAt, function()
		if generation ~= myGen or not gui.Parent then
			return
		end
		if art.sound then
			-- 2D (parented to SoundService): the banner is screen space, so it must not pan or
			-- attenuate with wherever the kart happens to be.
			sting = SoundKit.play(art.sound, SoundService, art.soundVolume)
		end
		UIAnim.punch(gui, 1.07)
		UIAnim.tween(l, FLARE_OUT, { Size = UDim2.new(UDim.new(lineSize.X.Scale * FLARE_WIDTH, 0), lineSize.Y) }, function()
			if generation == myGen then
				UIAnim.tween(l, TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Size = lineSize })
			end
		end)
	end)

	local hold = art.hold or HOLD
	task.delay(impactAt + 0.3, function()
		if generation ~= myGen or not w.Parent then
			return
		end
		UIAnim.tween(scale, TweenInfo.new(hold, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Scale = DRIFT_SCALE * rest })
	end)

	task.delay(WORD_LEAD + WORD_DROP + hold, function()
		if generation ~= myGen or not gui.Parent then
			return
		end
		UIAnim.tween(l, LINE_OUT, { ImageTransparency = 1, Size = UDim2.new(UDim.new(0, 0), lineSize.Y) })
		UIAnim.tween(scale, DIP, { Scale = EXIT_DIP * rest }, function()
			if generation ~= myGen or not w.Parent then
				return
			end
			UIAnim.tween(scale, OUT, { Scale = EXIT_SCALE * rest })
			UIAnim.tween(w, OUT, {
				ImageTransparency = 1,
				Rotation = EXIT_TILT,
				Position = home + UDim2.fromScale(0, -EXIT_RISE),
			})
		end)
		task.delay(DIP_TIME + OUT_TIME, function()
			if generation == myGen then
				gui.Visible = false
			end
		end)
	end)
end

local function onOvertime()
	overtime = true
	play("Overtime")
end

-- "+1 LAP" on the local player's own lap, nobody else's. Silent during sudden death: a lap there
-- isn't worth +1, it IS the win, and VICTORY is already a beat behind it.
local function onLapUpdated(payload: any)
	if type(payload) ~= "table" or overtime then
		return
	end
	if payload.userId == player.UserId and (payload.lap or 0) > 0 then
		play("Lap1")
	end
end

local function onShowBanner(payload: any)
	local kind = if type(payload) == "table" then payload.kind else payload
	if type(kind) ~= "string" then
		return
	end
	if kind == "off" then
		hide()
		return
	end
	play(kind)
end

function RaceBannerController:Init() end

function RaceBannerController:Start()
	task.spawn(function()
		root = UI.wait("RaceBanner", 15) :: GuiObject?
		if not root then
			warn("[RaceBanner] SharedUI.RaceBanner missing — race banners disabled")
			return
		end
		word = root:FindFirstChild("Word") :: ImageLabel?
		line = root:FindFirstChild("Line") :: ImageLabel?
		if not (word and line) then
			warn("[RaceBanner] SharedUI.RaceBanner needs a Word and a Line ImageLabel")
			return
		end
		-- The authored rest pose is the target every reveal springs back to, so it's captured once
		-- rather than written into the code.
		wordHome = word.Position
		lineHome = line.Size
		wordScale = word:FindFirstChildWhichIsA("UIScale")
		if not wordScale then
			local s = Instance.new("UIScale")
			s.Parent = word
			wordScale = s
		end
		hide()

		-- One thread each: OnClientEvent WaitForChilds a server-created remote, so connecting two of
		-- them in a row means the second never happens until the first remote exists.
		task.spawn(function()
			Network.OnClientEvent("RaceOvertime"):Connect(onOvertime)
		end)
		task.spawn(function()
			Network.OnClientEvent("ShowBanner"):Connect(onShowBanner)
		end)
		task.spawn(function()
			Network.OnClientEvent("LapUpdated"):Connect(onLapUpdated)
		end)
		Network.OnClientEvent("RoundPhase"):Connect(hide)
	end)
end

return RaceBannerController
