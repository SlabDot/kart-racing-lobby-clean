--@title: RaceBannerController
--[[@description: The full-screen race banners, all on one authored frame (SharedUI.RaceBanner).
	Config.BannerConfig picks the word + line art, its size, sting and motion profile; the motion
	itself lives here. Every profile draws its rule in first, left to right, and lands the word on it a
	beat LATER; they differ in how the word arrives:
		slam  — VICTORY / DEFEAT, drops in oversized and overshoots into place
		alert — OVERTIME, streaks in sideways and throbs while it sits
		pop   — +1 LAP, springs up small and floats away over the road
	Triggers:
		VICTORY / DEFEAT — ShowBanner, sent per racer as PostRace opens, ahead of the win panel
		ROUND WON / ROUND LOST — the same remote on a series round break, the lesser pair of the above
		OVERTIME         — RaceOvertime, when the buzzer finds the leaders tied on laps
		+1 LAP           — LapUpdated, on the local player's own lap (not during sudden death)
		HIT! / ROLLED! / KNOCKOUT! — KartHitFeedback, on the authored MatchTop.Placement, for the attacker
		OVERTAKE! +N XP  — KartOvertake, on the same label, when the server pays a new best place
		-N HP            — damageTaken, called by KartImpactFXController when your own kart is hit
	/banner <kind> plays any of them on demand. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")

local Network = require(ReplicatedStorage.Scripts.Network)
local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)
local BannerConfig = require(ReplicatedStorage.Config.BannerConfig)
local KartHealthConfig = require(ReplicatedStorage.Config.KartHealthConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local HitVignette = require(Controllers:WaitForChild("Shared"):WaitForChild("HitVignette"))
local CameraPunch = require(Controllers:WaitForChild("Shared"):WaitForChild("CameraPunch"))
local CameraShake = require(Controllers:WaitForChild("Shared"):WaitForChild("CameraShake"))
local Log = require(ReplicatedStorage.Scripts.Log)

local RaceBannerController = {}

local player = Players.LocalPlayer

-- Roughly a third quicker across the board than the first pass. These banners interrupt a race, and
-- a beat that reads as weighty on the first viewing reads as a wait on the twentieth.
local HOLD = 1.7

-- Every profile is TWO beats: the rule draws itself in first, left to right, and the word lands on it
-- once the stroke has all but finished. The *_WORD_LAG below are those gaps, measured from the frame
-- the stroke starts. Shrinking one back toward 0 merges the two beats into one again.
local LINE_DRAW = 0.28 -- how long the stroke takes to run the full width
local LINE_DRAW_FAST = 0.18 -- the +1 LAP tick, which has no time to spare
-- slam.
local WORD_DROP = 0.24
local SLAM_WORD_LAG = 0.18
-- Exit: a squash of anticipation, then it launches up and out. A banner that only fades leaves the
-- screen feeling abandoned — and this one is handing over to the win panel, so it has to clear with
-- intent. Total exit is DIP_TIME + OUT_TIME; the server's lead before the podium is sized to it.
local DIP_TIME = 0.07
local OUT_TIME = 0.28
local LINE_OUT_TIME = 0.2 -- the rule clears first, so the word is the last thing to leave

local WORD_START_SCALE = 1.9
local WORD_DROP_HEIGHT = 0.16 -- scale units above its rest pose
local WORD_TILT = -4
local DRIFT_SCALE = 1.03 -- slow swell across the hold, so it isn't a frozen sticker
local EXIT_DIP = 0.94
local EXIT_SCALE = 1.3
local EXIT_RISE = 0.07 -- scale units it travels up on the way out
local EXIT_TILT = 3

-- alert. A siren rather than a verdict: it arrives from off-frame at speed and never settles, because
-- sudden death hasn't settled either.
local ALERT_IN = 0.16
local ALERT_ENTER_X = -0.55 -- scale units left of home it flies in from
local ALERT_EXIT_X = 0.55
local ALERT_TILT = -6
local ALERT_OUT = 0.18
local ALERT_THROB = 1.055
local ALERT_PERIOD = 0.5
local ALERT_THROB_LEAD = 0.18 -- the impact punch owns the frame's UIScale until here
local ALERT_WORD_LAG = 0.2

-- pop. A score popup: this one fires mid-race over the road, so it must read as a tick, not a result.
local POP_IN = 0.22
local POP_WORD_LAG = 0.12
local POP_START_SCALE = 0.35
local POP_ENTER_DROP = 0.05 -- scale units below home it springs up from
local POP_FLOAT = 0.03 -- how far it drifts up across the hold
local POP_OUT = 0.22
local POP_EXIT_RISE = 0.09
local POP_EXIT_SCALE = 1.14

-- InOut, NOT Out. Every *Out* ease is front-loaded — measured, a Quart Out put 60% of the stroke's
-- width on screen in its first 0.06s, which is why this read as the line appearing rather than being
-- drawn. InOut keeps the middle of the sweep at a near-constant pace, so the eye can follow the tip
-- across. The duration is a distant second to the easing here; don't "fix" a snappy line by lengthening
-- it while it still eases Out.
local DRAW = TweenInfo.new(LINE_DRAW, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)
local DRAW_FAST = TweenInfo.new(LINE_DRAW_FAST, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)
local SLAM = TweenInfo.new(WORD_DROP, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local DIP = TweenInfo.new(DIP_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
-- Quart In, not Back In: the dip above IS the anticipation, and Back would add a second one.
local OUT = TweenInfo.new(OUT_TIME, Enum.EasingStyle.Quart, Enum.EasingDirection.In)
local LINE_OUT = TweenInfo.new(LINE_OUT_TIME, Enum.EasingStyle.Quart, Enum.EasingDirection.In)

local STREAK_IN = TweenInfo.new(ALERT_IN, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local STREAK_OUT = TweenInfo.new(ALERT_OUT, Enum.EasingStyle.Quart, Enum.EasingDirection.In)
local SPRING_UP = TweenInfo.new(POP_IN, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local LIFT_OUT = TweenInfo.new(POP_OUT, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local POP_FADE_IN = TweenInfo.new(POP_IN * 0.35)

-- The damage-taken pop: the +1 LAP motion on a TextLabel.
local HIT_TEXT_HOLD = 0.6
-- Longer than a damage pop so the XP line under the word gets read.
local PLACE_HOLD = 0.9
-- Damage you take sits centred, well clear of the KartHUD speed stack and the ability bar below it.
local TAKEN_TEXT_Y = 0.65
local HIT_TEXT_SIZE = UDim2.fromScale(0.24, 0.052)
-- Damage at which a popup is at its biggest; from HIT_SHAKE_DAMAGE it also rattles.
local HIT_FULL_DAMAGE = 40
local HIT_MAX_GROW = 0.3
local HIT_TILT = 10
local HIT_SHAKE_DAMAGE = 25
local HIT_SHAKE_X = 0.02
local COMBINE_PUNCH = 1.3
local HIT_COMBINE_SECONDS = POP_IN + HIT_TEXT_HOLD
local TILT_SETTLE = TweenInfo.new(0.4, Enum.EasingStyle.Elastic, Enum.EasingDirection.Out)
local SHAKE = TweenInfo.new(0.04, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, 3, true)
local HIT_TEXT_FONT = Font.new("rbxassetid://11702779517", Enum.FontWeight.ExtraBold, Enum.FontStyle.Italic)
-- The colour is the message: damage is red top to bottom (never gold, that reads as a lap), a roll orange, a knockout violet.
local function vertical(top: Color3, mid: Color3, bottom: Color3): ColorSequence
	return ColorSequence.new({
		ColorSequenceKeypoint.new(0, top),
		ColorSequenceKeypoint.new(0.45, mid),
		ColorSequenceKeypoint.new(1, bottom),
	})
end
local DAMAGE_GRADIENT = vertical(Color3.fromRGB(255, 125, 115), Color3.fromRGB(255, 35, 30), Color3.fromRGB(190, 0, 0))
local ROLL_GRADIENT = vertical(Color3.fromRGB(255, 235, 170), Color3.fromRGB(255, 150, 20), Color3.fromRGB(235, 90, 0))
local KNOCKOUT_GRADIENT = vertical(Color3.fromRGB(245, 200, 255), Color3.fromRGB(190, 60, 255), Color3.fromRGB(110, 0, 200))
local OVERTAKE_GRADIENT = vertical(Color3.fromRGB(205, 255, 215), Color3.fromRGB(60, 230, 110), Color3.fromRGB(0, 165, 70))

local root: GuiObject? = nil
local word: ImageLabel? = nil
local line: ImageLabel? = nil
local wordHome: UDim2? = nil
local lineHome: UDim2? = nil
local lineHomePos: UDim2? = nil
local lineAnchor: Vector2? = nil
local lineClip: Frame? = nil
local wordScale: UIScale? = nil
local generation = 0
local overtime = false

type Popup = { holder: Frame, label: TextLabel, stroke: UIStroke, gradient: UIGradient, scale: UIScale,
	gen: number, kind: string?, amount: number, shownAt: number, home: UDim2 }
local takenPop: Popup? = nil
local lastBigPopAt = -math.huge

type Placement = { label: TextLabel, xp: TextLabel?, stroke: UIStroke?, xpStroke: UIStroke?, gradient: UIGradient,
	scale: UIScale, rotation: number, gen: number, kind: string?, xpTotal: number, shownAt: number }
local placement: Placement? = nil

local function hidePop(pop: Popup?)
	if pop then
		pop.gen += 1
		pop.kind = nil
		pop.holder.Visible = false
	end
end

local function hidePlacement()
	local pl = placement
	if pl then
		pl.gen += 1
		pl.kind = nil
		pl.label.Visible = false
	end
end

local sting: Sound? = nil
local sting2: Sound? = nil
local dash: Sound? = nil
local stopThrob: (() -> ())? = nil

local function stopSting()
	if sting then
		sting:Destroy()
		sting = nil
	end
	if sting2 then
		sting2:Destroy()
		sting2 = nil
	end
	if dash then
		dash:Destroy()
		dash = nil
	end
end

local function stopPulse()
	if stopThrob then
		stopThrob()
		stopThrob = nil
	end
end

local function hide()
	generation += 1
	overtime = false -- any phase edge ends the sudden-death window
	stopSting()
	stopPulse()
	if root then
		root.Visible = false
	end
	hidePlacement()
	hidePop(takenPop)
end

-- The Line keeps the AUTHORED width and takes its height from the art's own aspect, so every
-- banner's rule spans the same span whatever the upload's proportions (and whatever the screen's).
-- Recomputed per reveal rather than cached: it depends on the frame's pixel size, which moves with
-- the window and with HudScale.
-- Settings > Interface. Off (the default) is the small corner pose the config authors; on restores the
-- full-frame banner the art was drawn at. Read per reveal, so a flip lands on the next lap.
local function bigBanners(): boolean
	return player:GetAttribute("Setting_BigBanners") == true
end

local function restScale(art: any): number
	if bigBanners() and art.bigScale then
		return art.bigScale
	end
	return tonumber(art.scale) or 1
end

local function lineSizeFor(art: any): UDim2
	-- No rule authored: there is no home size to scale from, and this value is only ever read by
	-- openLine/collapseLine, which do nothing without one. Returning zero keeps the Ctx honest rather
	-- than dereferencing a nil and taking the whole banner down with it.
	if not lineHome then
		return UDim2.new()
	end
	local widthScale = (lineHome :: UDim2).X.Scale * restScale(art)
	local frame = (root :: GuiObject).AbsoluteSize
	local aspect = tonumber(art.lineAspect)
	if not aspect or aspect <= 0 or frame.X <= 0 or frame.Y <= 0 then
		return lineHome :: UDim2
	end
	return UDim2.fromScale(widthScale, (widthScale * frame.X / aspect) / frame.Y)
end

type Ctx = {
	gui: GuiObject,
	word: ImageLabel,
	line: ImageLabel?, -- the rule is optional art; see the bind at the foot of this file
	scale: UIScale,
	home: UDim2,
	linePos: UDim2,
	lineSize: UDim2,
	rest: number,
	hold: number,
	art: any,
	gen: number,
}

local function alive(c: Ctx): boolean
	return generation == c.gen and c.gui.Parent ~= nil
end

-- 2D (parented to SoundService): the banner is screen space, so it must not pan or attenuate with
-- wherever the kart happens to be.
local function playSting(c: Ctx)
	local art = c.art
	if art.sound then
		sting = SoundKit.play(art.sound, SoundService, art.soundVolume)
		if sting and art.soundSpeed then
			sting.PlaybackSpeed = art.soundSpeed
		end
	end
	-- Second clip on the SAME beat, not after it: the lap tick is a chime plus a flourish, and a
	-- flourish that waits its turn is just a second event. Speed is the dial that lets a 1.2s fanfare
	-- fit a beat that's over in well under a second.
	local extra = art.sting2
	if extra then
		sting2 = SoundKit.play(extra.name, SoundService, extra.volume)
		if sting2 and extra.speed then
			sting2.PlaybackSpeed = extra.speed
		end
	end
end

-- No-ops when the banner has no rule. The word beat still runs, so a banner authored as a bare word
-- plays in full rather than not at all.
-- The word waits for the rule to draw. With no rule there is nothing to wait for, so the gap
-- collapses — otherwise deleting the Line in Studio would leave the word arriving late for no
-- visible reason, which reads as lag rather than as choreography.
local function wordLag(c: Ctx, base: number): number
	return if c.line then base else 0
end

local function collapseLine(c: Ctx, info: TweenInfo)
	local ln, clip = c.line, lineClip
	if not (ln and clip and c.art.line) then
		return
	end
	UIAnim.tween(clip, info, { Size = UDim2.new(UDim.new(0, 0), c.lineSize.Y) })
	UIAnim.tween(ln, info, { ImageTransparency = 1 })
end

-- The rule is a SEPARATE beat, not part of the word's: it stays off-screen entirely until the word has
-- landed and held, then DRAWS ITSELF IN from the left, like a stroke pulled across the frame. `at` is
-- the gap after the word settles, and it wants to be long enough to read as a second event.
--
-- It is revealed through a CLIPPING MASK rather than by growing the ImageLabel. The line art is
-- ScaleType.Stretch, so a narrow box squashes the whole dash into it instead of showing its left end —
-- widening that box un-squashes the art in place, which is why it read as appearing rather than
-- arriving. The mask is anchored to its left edge and only its WIDTH moves; the art inside is pinned at
-- full pixel size and never scales, so what you see is more of the same stroke, uncovered left to right.
local function openLine(c: Ctx, at: number, info: TweenInfo)
	local clip = lineClip
	-- ...or the banner is a word on its own (BannerConfig.line omitted), which is a beat it does not have.
	if not (c.line and clip and c.art.line) then
		return
	end
	local anchor = lineAnchor :: Vector2
	local home = c.linePos
	local frame = c.gui.AbsoluteSize

	clip.AnchorPoint = Vector2.new(0, anchor.Y)
	clip.Position = UDim2.new(home.X.Scale - anchor.X * c.lineSize.X.Scale, home.X.Offset, home.Y.Scale, home.Y.Offset)
	clip.Size = UDim2.new(UDim.new(0, 0), c.lineSize.Y)
	local ln = c.line :: ImageLabel
	clip.ZIndex = ln.ZIndex
	ln.Size = UDim2.fromOffset(c.lineSize.X.Scale * frame.X, c.lineSize.Y.Scale * frame.Y)
	ln.ImageTransparency = 0

	task.delay(at, function()
		if not alive(c) then
			return
		end
		if c.art.lineSound then
			dash = SoundKit.play(c.art.lineSound, SoundService, c.art.lineVolume)
		end
		UIAnim.tween(clip, info, { Size = c.lineSize })
	end)
end

local function playSlam(c: Ctx)
	c.word.Position = c.home + UDim2.fromScale(0, -WORD_DROP_HEIGHT)
	c.word.ImageTransparency = 1
	c.word.Rotation = WORD_TILT
	c.scale.Scale = WORD_START_SCALE * c.rest

	openLine(c, 0, DRAW)
	task.delay(wordLag(c, SLAM_WORD_LAG), function()
		if not alive(c) then
			return
		end
		UIAnim.tween(c.word, SLAM, { Position = c.home, Rotation = 0 })
		UIAnim.tween(c.scale, SLAM, { Scale = c.rest })
		UIAnim.tween(c.word, TweenInfo.new(0.1), { ImageTransparency = 0 })
	end)

	-- Impact: the frame kicks under the landing word, or the drop reads as a slide.
	local impactAt = wordLag(c, SLAM_WORD_LAG) + WORD_DROP * 0.55
	task.delay(impactAt, function()
		if not alive(c) then
			return
		end
		playSting(c)
		UIAnim.punch(c.gui, 1.07)
	end)

	task.delay(impactAt + 0.3, function()
		if not alive(c) then
			return
		end
		UIAnim.tween(c.scale, TweenInfo.new(c.hold, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Scale = DRIFT_SCALE * c.rest })
	end)

	task.delay(wordLag(c, SLAM_WORD_LAG) + WORD_DROP + c.hold, function()
		if not alive(c) then
			return
		end
		collapseLine(c, LINE_OUT)
		UIAnim.tween(c.scale, DIP, { Scale = EXIT_DIP * c.rest }, function()
			if not alive(c) then
				return
			end
			UIAnim.tween(c.scale, OUT, { Scale = EXIT_SCALE * c.rest })
			UIAnim.tween(c.word, OUT, {
				ImageTransparency = 1,
				Rotation = EXIT_TILT,
				Position = c.home + UDim2.fromScale(0, -EXIT_RISE),
			})
		end)
		task.delay(DIP_TIME + OUT_TIME, function()
			if generation == c.gen then
				c.gui.Visible = false
			end
		end)
	end)
end

-- The rule slashes in, the word streaks after it from the left and punches square on top, then the
-- whole thing breathes on a fast cycle and streaks off right. Nothing about it comes to rest.
local function playAlert(c: Ctx)
	c.word.Position = c.home + UDim2.fromScale(ALERT_ENTER_X * c.rest, 0)
	c.word.ImageTransparency = 1
	c.word.Rotation = ALERT_TILT
	c.scale.Scale = c.rest

	openLine(c, 0, DRAW)
	task.delay(wordLag(c, ALERT_WORD_LAG), function()
		if not alive(c) then
			return
		end
		UIAnim.tween(c.word, STREAK_IN, { Position = c.home, Rotation = 0 })
		UIAnim.tween(c.word, TweenInfo.new(ALERT_IN * 0.4), { ImageTransparency = 0 })
	end)

	task.delay(wordLag(c, ALERT_WORD_LAG) + ALERT_IN * 0.7, function()
		if not alive(c) then
			return
		end
		playSting(c)
		UIAnim.punch(c.gui, 1.09)
	end)

	-- The throb owns the frame's UIScale, so it may not start until the punch has sprung back.
	task.delay(wordLag(c, ALERT_WORD_LAG) + ALERT_IN + ALERT_THROB_LEAD, function()
		if not alive(c) then
			return
		end
		stopPulse()
		stopThrob = UIAnim.pulse(c.gui, ALERT_THROB, ALERT_PERIOD)
	end)

	task.delay(wordLag(c, ALERT_WORD_LAG) + ALERT_IN + c.hold, function()
		if not alive(c) then
			return
		end
		stopPulse()
		collapseLine(c, STREAK_OUT)
		UIAnim.tween(c.word, STREAK_OUT, {
			ImageTransparency = 1,
			Rotation = -ALERT_TILT,
			Position = c.home + UDim2.fromScale(ALERT_EXIT_X * c.rest, 0),
		})
		task.delay(ALERT_OUT, function()
			if generation == c.gen then
				c.gui.Visible = false
			end
		end)
	end)
end

-- Springs up from under its home, drifts a little further up while it sits, then lifts away and fades.
-- No dip, no launch: this fires while the player is driving and must not pull the eye off the road.
local function playPop(c: Ctx)
	c.word.Position = c.home + UDim2.fromScale(0, POP_ENTER_DROP)
	c.word.ImageTransparency = 1
	c.word.Rotation = 0
	c.scale.Scale = POP_START_SCALE * c.rest

	openLine(c, 0, DRAW_FAST)
	task.delay(wordLag(c, POP_WORD_LAG), function()
		if not alive(c) then
			return
		end
		UIAnim.tween(c.word, SPRING_UP, { Position = c.home })
		UIAnim.tween(c.scale, SPRING_UP, { Scale = c.rest })
		UIAnim.tween(c.word, TweenInfo.new(POP_IN * 0.35), { ImageTransparency = 0 })
	end)

	task.delay(wordLag(c, POP_WORD_LAG) + POP_IN * 0.5, function()
		if not alive(c) then
			return
		end
		playSting(c)
		UIAnim.punch(c.gui, 1.05)
	end)

	task.delay(wordLag(c, POP_WORD_LAG) + POP_IN, function()
		if not alive(c) then
			return
		end
		UIAnim.tween(c.word, TweenInfo.new(c.hold, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
			Position = c.home + UDim2.fromScale(0, -POP_FLOAT),
		})
	end)

	task.delay(wordLag(c, POP_WORD_LAG) + POP_IN + c.hold, function()
		if not alive(c) then
			return
		end
		collapseLine(c, LIFT_OUT)
		UIAnim.tween(c.scale, LIFT_OUT, { Scale = POP_EXIT_SCALE * c.rest })
		UIAnim.tween(c.word, LIFT_OUT, {
			ImageTransparency = 1,
			Position = c.home + UDim2.fromScale(0, -POP_EXIT_RISE),
		})
		task.delay(POP_OUT, function()
			if generation == c.gen then
				c.gui.Visible = false
			end
		end)
	end)
end

local PROFILES: { [string]: (Ctx) -> () } = { slam = playSlam, alert = playAlert, pop = playPop }

-- Every pose below is relative to what the designer authored, so resizing or moving the art in Studio
-- changes the banner without touching this.
local function play(kind: string)
	local art = BannerConfig[kind]
	if not art then
		warn(`[RaceBanner] no banner named '{kind}' in BannerConfig`)
		return
	end

	-- The wash goes up with the word, not after it: it is the colour of the beat, and a banner that
	-- lands on a plain screen has already spent the moment by the time a tint catches up. Ahead of
	-- the art guard below on purpose — the screen should still flash gold on a win in a place where
	-- SharedUI.RaceBanner was never authored.
	local v = art.vignette
	if v then
		HitVignette.pulse(v.color, v.strength, v.hold)
	end
	local p = art.punch
	if p and player:GetAttribute("Setting_ReducedMotion") ~= true then
		if p.fov then CameraPunch.fov(p.fov) end
		if p.dolly then CameraPunch.dolly(p.dolly) end
		if p.shake then CameraShake.impulse(p.shake) end
	end

	-- Only the WORD is required. This guard used to demand the rule and every value derived from it
	-- (lineHome / lineHomePos / lineAnchor / lineClip), all of which are nil when the art has no Line
	-- — so with the rule deleted this returned here and no banner played at all, and no sting sounded
	-- with it. Making the bind tolerate a missing Line was not enough on its own; this is the second
	-- gate on the same assumption.
	local gui, w = root, word
	if not (gui and w and wordHome and wordScale) then
		return
	end
	local l = line
	generation += 1
	stopSting() -- a second banner cuts the first one's sting rather than layering onto it
	stopPulse()

	w.Image = art.word
	if l then
		-- A word-only banner leaves the authored rule switched OFF rather than assigning a nil Image,
		-- and the line beats above stand down on the same test.
		l.Visible = art.line ~= nil
		if art.line then
			l.Image = art.line
		end
	end
	-- OURS TO SET. Nothing else owns this frame's visibility, so the authored rest state decided
	-- whether banners worked at all — exactly the fault the countdown overlay had.
	gui.Visible = true

	local home = wordHome :: UDim2
	local linePos = lineHomePos or UDim2.new()
	-- BigBanners drops both: that setting plays every banner centred at the authored size, and a
	-- roaming x is the first thing somebody who asked for big obvious banners does not want.
	local big = bigBanners() and art.bigScale
	local at = if big then nil else art.pos
	local band = if big then nil else art.posX
	if at or band then
		local nx = if band
			then band.min + math.random() * (band.max - band.min)
			else (tonumber(at and at.x) or home.X.Scale)
		local ny = tonumber(at and at.y) or home.Y.Scale
		local shift = UDim2.fromScale(nx - home.X.Scale, ny - home.Y.Scale)
		home += shift
		linePos += shift
	end

	local profile = PROFILES[tostring(art.motion)] or playSlam
	profile({
		gui = gui,
		word = w,
		line = l,
		scale = wordScale :: UIScale,
		home = home,
		linePos = linePos,
		lineSize = lineSizeFor(art),
		rest = restScale(art),
		hold = art.hold or HOLD,
		art = art,
		gen = generation,
	})
end

local function weightOf(amount: number): number
	return math.clamp(amount / HIT_FULL_DAMAGE, 0, 1)
end

-- Bigger hits land bigger and tilted, settling back; from HIT_SHAKE_DAMAGE the word rattles in place.
local function punchPop(pop: Popup, weight: number)
	local grow = 1 + HIT_MAX_GROW * weight
	pop.holder.Size = UDim2.fromScale(HIT_TEXT_SIZE.X.Scale * grow, HIT_TEXT_SIZE.Y.Scale * grow)
	pop.label.Rotation = (if math.random() < 0.5 then -1 else 1) * HIT_TILT * (0.4 + 0.6 * weight)
	TweenService:Create(pop.label, TILT_SETTLE, { Rotation = 0 }):Play()
	pop.label.Position = UDim2.fromScale(0, 0)
	if weight * HIT_FULL_DAMAGE >= HIT_SHAKE_DAMAGE then
		TweenService:Create(pop.label, SHAKE, { Position = UDim2.fromScale(HIT_SHAKE_X, 0) }):Play()
	end
end

local function holdAndLift(pop: Popup, gen: number)
	local home = pop.home
	UIAnim.tween(pop.holder, TweenInfo.new(HIT_TEXT_HOLD, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
		Position = home + UDim2.fromScale(0, -POP_FLOAT),
	})
	task.delay(HIT_TEXT_HOLD, function()
		if pop.gen ~= gen or not pop.holder.Parent then
			return
		end
		UIAnim.tween(pop.scale, LIFT_OUT, { Scale = POP_EXIT_SCALE })
		UIAnim.tween(pop.label, LIFT_OUT, { TextTransparency = 1 })
		UIAnim.tween(pop.stroke, LIFT_OUT, { Transparency = 1 })
		UIAnim.tween(pop.holder, LIFT_OUT, { Position = home + UDim2.fromScale(0, -POP_EXIT_RISE) })
		task.delay(POP_OUT, function()
			if pop.gen == gen then
				pop.holder.Visible = false
				pop.kind = nil
			end
		end)
	end)
end

-- playPop's beats on a TextLabel: springs up, drifts up while it holds, lifts away. A new one cuts the last.
local function showPop(pop: Popup, text: string, gradient: ColorSequence, weight: number, kind: string, x: number, y: number)
	pop.gen += 1
	local gen = pop.gen
	pop.kind = kind
	pop.shownAt = os.clock()
	pop.home = UDim2.fromScale(x, y)
	pop.label.Text = text
	pop.gradient.Color = gradient
	pop.label.TextTransparency = 1
	pop.stroke.Transparency = 1
	pop.holder.Position = pop.home + UDim2.fromScale(0, POP_ENTER_DROP)
	pop.scale.Scale = POP_START_SCALE
	pop.holder.Visible = true
	punchPop(pop, weight)
	UIAnim.tween(pop.holder, SPRING_UP, { Position = pop.home })
	UIAnim.tween(pop.scale, SPRING_UP, { Scale = 1 })
	UIAnim.tween(pop.label, POP_FADE_IN, { TextTransparency = 0 })
	UIAnim.tween(pop.stroke, POP_FADE_IN, { Transparency = 0 })
	task.delay(POP_IN, function()
		if pop.gen == gen and pop.holder.Parent then
			holdAndLift(pop, gen)
		end
	end)
end

-- Hits landing while the last damage pop still shows add up on it: the number climbs and re-punches.
local function addDamage(pop: Popup?, prefix: string, suffix: string, amount: number, x: number, y: number)
	if not pop then
		return
	end
	if pop.kind == "damage" and os.clock() - pop.shownAt < HIT_COMBINE_SECONDS then
		pop.gen += 1
		pop.amount += amount
		pop.shownAt = os.clock()
		pop.label.Text = `{prefix}{math.round(pop.amount)} {suffix}`
		pop.gradient.Color = DAMAGE_GRADIENT
		pop.label.TextTransparency = 0
		pop.stroke.Transparency = 0
		pop.holder.Position = pop.home
		pop.scale.Scale = COMBINE_PUNCH
		UIAnim.tween(pop.scale, SPRING_UP, { Scale = 1 })
		punchPop(pop, weightOf(pop.amount))
		holdAndLift(pop, pop.gen)
		return
	end
	pop.amount = amount
	showPop(pop, `{prefix}{math.round(amount)} {suffix}`, DAMAGE_GRADIENT, weightOf(amount), "damage", x, y)
end

local function fadePlacement(pl: Placement, info: TweenInfo?, alpha: number)
	for _, text in { pl.label, pl.xp } do
		if info then UIAnim.tween(text, info, { TextTransparency = alpha }) else text.TextTransparency = alpha end
	end
	for _, stroke in { pl.stroke, pl.xpStroke } do
		if info then UIAnim.tween(stroke, info, { Transparency = alpha }) else stroke.Transparency = alpha end
	end
end

-- Animates scale, tilt and fade only: the authored Position is the designer's, never written.
local function showPlacement(text: string, gradient: ColorSequence, kind: string, xp: number, weight: number)
	local pl = placement
	if not pl then
		return
	end
	local clock = os.clock()
	local combine = pl.kind == kind and clock - pl.shownAt < POP_IN + PLACE_HOLD
	pl.gen += 1
	local gen = pl.gen
	pl.kind, pl.shownAt = kind, clock
	pl.xpTotal = if combine then pl.xpTotal + xp else xp
	pl.label.Text = text
	pl.gradient.Color = gradient
	if pl.xp then
		pl.xp.Visible = pl.xpTotal > 0
		pl.xp.Text = `+{pl.xpTotal} XP`
	end
	pl.label.Visible = true
	pl.label.Rotation = pl.rotation + (if math.random() < 0.5 then -1 else 1) * HIT_TILT * (0.4 + 0.6 * weight)
	TweenService:Create(pl.label, TILT_SETTLE, { Rotation = pl.rotation }):Play()
	if combine then
		pl.scale.Scale = COMBINE_PUNCH
		fadePlacement(pl, nil, 0)
	else
		pl.scale.Scale = POP_START_SCALE
		fadePlacement(pl, nil, 1)
		fadePlacement(pl, POP_FADE_IN, 0)
	end
	UIAnim.tween(pl.scale, SPRING_UP, { Scale = 1 + HIT_MAX_GROW * weight })
	task.delay(POP_IN + PLACE_HOLD, function()
		if pl.gen ~= gen or not pl.label.Parent then
			return
		end
		UIAnim.tween(pl.scale, LIFT_OUT, { Scale = POP_EXIT_SCALE })
		fadePlacement(pl, LIFT_OUT, 1)
		task.delay(POP_OUT, function()
			if pl.gen == gen then
				pl.label.Visible = false
				pl.kind = nil
			end
		end)
	end)
end

local function onHitFeedback(kind: any, amount: any)
	local clock = os.clock()
	if kind == "wreck" or kind == "roll" then
		lastBigPopAt = clock
		showPlacement(if kind == "wreck" then "KNOCKOUT!" else "ROLLED!",
			if kind == "wreck" then KNOCKOUT_GRADIENT else ROLL_GRADIENT, kind, 0, 1)
	elseif kind == "hit" and clock - lastBigPopAt >= POP_IN + PLACE_HOLD then
		showPlacement("HIT!", DAMAGE_GRADIENT, kind, 0, weightOf(tonumber(amount) or 0))
	end
end

local function onOvertake(payload: any)
	if type(payload) == "table" then
		showPlacement("OVERTAKE!", OVERTAKE_GRADIENT, "overtake", math.max(tonumber(payload.xp) or 0, 0), 0.5)
	end
end

local function bindPlacement()
	local top = UI.wait("MatchTop", 15)
	local label = top and top:FindFirstChild("Placement")
	if not (label and label:IsA("TextLabel")) then
		warn("[RaceBanner] MatchTop.Placement missing: overtake and hit words disabled")
		return
	end
	local xp = label:FindFirstChild("Xp")
	local xpLabel = if xp and xp:IsA("TextLabel") then xp else nil
	local gradient = label:FindFirstChildWhichIsA("UIGradient")
	if not gradient then
		gradient = Instance.new("UIGradient")
		gradient.Rotation = 90
		gradient.Parent = label
	end
	local scale = label:FindFirstChildWhichIsA("UIScale")
	if not scale then
		scale = Instance.new("UIScale")
		scale.Parent = label
	end
	placement = {
		label = label, xp = xpLabel, stroke = label:FindFirstChildWhichIsA("UIStroke"),
		xpStroke = xpLabel and xpLabel:FindFirstChildWhichIsA("UIStroke"), gradient = gradient, scale = scale,
		rotation = label.Rotation, gen = 0, kind = nil, xpTotal = 0, shownAt = -math.huge,
	}
	-- Authored visible as a preview; left up, it sat on screen all race.
	hidePlacement()
end

local function buildPopup(parent: Instance, name: string): Popup
	local holder = Instance.new("Frame")
	holder.Name = name
	holder.AnchorPoint = Vector2.new(0.5, 0.5)
	holder.Size = HIT_TEXT_SIZE
	holder.BackgroundTransparency = 1
	holder.ZIndex = 32
	holder.Visible = false
	local scale = Instance.new("UIScale")
	scale.Parent = holder
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.FontFace = HIT_TEXT_FONT
	label.TextScaled = true
	label.TextColor3 = Color3.new(1, 1, 1)
	label.ZIndex = 32
	label.Text = ""
	label.Parent = holder
	local gradient = Instance.new("UIGradient")
	gradient.Rotation = 90
	gradient.Color = DAMAGE_GRADIENT
	gradient.Parent = label
	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.new(0, 0, 0)
	stroke.StrokeSizingMode = Enum.StrokeSizingMode.ScaledSize
	stroke.Thickness = 0.07
	stroke.LineJoinMode = Enum.LineJoinMode.Round
	stroke.Parent = label
	holder.Parent = parent
	return { holder = holder, label = label, stroke = stroke, gradient = gradient, scale = scale,
		gen = 0, kind = nil, amount = 0, shownAt = -math.huge, home = UDim2.new() }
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

-- Your own kart took `amount` from anything (a kart, a wall, an ability): a -n HP pop, centred at TAKEN_TEXT_Y.
function RaceBannerController.damageTaken(amount: number)
	if amount >= 1 then
		addDamage(takenPop, "-", "HP", amount, 0.5, TAKEN_TEXT_Y)
	end
end

function RaceBannerController:Init() end

function RaceBannerController:Start()
	-- Ahead of the art because these are the race's beats, not the banner's — with the connections
	-- downstream of a missing SharedUI.RaceBanner, a place without that frame lost the screen wash
	-- and the lap cue along with the word. play() no-ops its art half on its own.
	Network.onClient("RaceOvertime", onOvertime)
	Network.onClient("ShowBanner", onShowBanner)
	Network.onClient("LapUpdated", onLapUpdated)
	Network.onClient(KartHealthConfig.HitFeedbackRemote, onHitFeedback)
	Network.onClient("KartOvertake", onOvertake)
	Network.onClient("RoundPhase", hide)
	task.spawn(bindPlacement)

	task.spawn(function()
		root = UI.wait("RaceBanner", 15) :: GuiObject?
		if not root then
			warn("[RaceBanner] SharedUI.RaceBanner missing — race banners disabled")
			return
		end
		word = root:FindFirstChild("Word") :: ImageLabel?
		-- The rule is OPTIONAL art. It used to be required, so deleting the Line in Studio disabled
		-- every banner in the game rather than just dropping the stroke — a missing decoration should
		-- never take the words with it.
		line = root:FindFirstChild("Line") :: ImageLabel?
		if not word then
			warn("[RaceBanner] SharedUI.RaceBanner needs a Word ImageLabel — banners disabled")
			return
		end
		if not line then
			Log.print("[RaceBanner] no Line under RaceBanner; playing the word beats only")
		end
		-- The authored rest pose is the target every reveal springs back to, so it's captured once
		-- rather than written into the code.
		-- A sibling of the banner, not a child: the banner hides its own frame, and a hit popup outlives that.
		takenPop = buildPopup(root.Parent or root, "DamageTakenPopup")
		wordHome = word.Position
		if line then
			lineHome = line.Size
			lineHomePos = line.Position
			lineAnchor = line.AnchorPoint
		end
		wordScale = word:FindFirstChildWhichIsA("UIScale")
		if not wordScale then
			local s = Instance.new("UIScale")
			s.Parent = word
			wordScale = s
		end
		-- Built here rather than authored: it carries no art of its own and its whole geometry is
		-- derived from the Line's, so having it in Studio would only be one more thing to keep in sync
		-- when the Line moves. Reparenting the authored Line is safe — StarterGui is cloned per player.
		if line then
			local clip = Instance.new("Frame")
			clip.Name = "LineClip"
			clip.BackgroundTransparency = 1
			clip.BorderSizePixel = 0
			clip.ClipsDescendants = true
			clip.Parent = root
			line.AnchorPoint = Vector2.zero
			line.Position = UDim2.fromScale(0, 0)
			line.Parent = clip
			lineClip = clip
		end
		hide()
	end)
end

return RaceBannerController
