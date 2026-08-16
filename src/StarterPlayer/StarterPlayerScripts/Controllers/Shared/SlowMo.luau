--!strict
--@title: SlowMo
--[[@description:
	Bullet time, as dressing. The kart is genuinely slowed by a server-stamped SpeedCap; this is what
	makes that read as TIME slowing rather than as being debuffed — the SFX bus drops an octave, the
	grade cools and desaturates, and the lens pulls in. The sound is the half that sells it.

	Nothing here scales dt. The kart's render clock may only slew inside its warp band against the
	server (docs/kart netcode), so faking bullet time in the timebase would desync the pose stream.

	Raised by the tutorial's staged beats. `stop()` is what a player pressing the taught ability
	looks like, so the whole thing has to come down in one call from anywhere.
]]

local Lighting = game:GetService("Lighting")
local TweenService = game:GetService("TweenService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local SoundKit = Import("Scripts/SoundKit")
local MatchScene = Import("Scripts/MatchScene")
local CameraPunch = Import("CameraPunch")
local PerfMode = Import("PerfMode")

local SlowMo = {}

local GRADE_NAME = "SlowMoGrade"
local PITCH_NAME = "SlowMoPitch"
-- An octave, not a rate: a PitchShiftSoundEffect leaves every sound playing at its own speed and just
-- lowers it, which is what stops the engine loop from turning into a stutter.
local OCTAVE = 0.72
local SATURATION, CONTRAST = -0.45, 0.08
local TINT = Color3.fromRGB(212, 224, 255)
local IN_TIME, OUT_TIME = 0.15, 0.35
local FOV_IN, FOV_OUT = -5, 4
-- The rig backs off as time drops, which is what puts the thing ahead INSIDE the frame instead of
-- filling it. This is the "look at the wall" beat: the camera never turns — a wall is only ever
-- staged inside a narrow cone dead ahead, so it is already on screen, and swinging the view off the
-- player's steering while they are about to jump is the one thing a driving camera must not do.
local DOLLY = 4
local FOCUS_RADIUS = 34 -- the mark is the CASTER's spot; the slab sits ~14 studs nearer
local MARK_WAIT = 1.5   -- how long to keep looking for a prop that is still arriving
local MARK_COLOR = Color3.fromRGB(255, 214, 92)

-- Bumped by every start and every stop, so a window that ends early cannot be taken down a second
-- time by its own expiry timer.
local token = 0
local grade: ColorCorrectionEffect? = nil
local pitch: PitchShiftSoundEffect? = nil
local mark: Highlight? = nil

-- Outline whatever was just dropped at `focus`. The prop is client-local (an ability's OnActivated
-- runs on every client), so it is simply the nearest part in this scene's props folder — no id to
-- pass across and nothing for the server to hold a reference to.
--
-- An outline rather than an arrow or a marker: the wall is already on screen by the time this runs,
-- and the job is to say THAT is the thing, not to point off into the road.
local function nearestPropTo(focus: Vector3): BasePart?
	local props = MatchScene.localPropsParent()
	if not props then
		return nil
	end
	local best, bestDist = nil, FOCUS_RADIUS * FOCUS_RADIUS
	for _, d in props:GetDescendants() do
		if d:IsA("BasePart") then
			local off = d.Position - focus
			local sq = off.X * off.X + off.Z * off.Z
			if sq < bestDist then
				best, bestDist = d, sq
			end
		end
	end
	return best
end

-- Outline whatever was dropped at `focus`. The prop is client-local (an ability's OnActivated runs on
-- every client), so it is simply the nearest part in this scene's props folder - there is no id to
-- pass across and nothing for the server to hold a reference to.
--
-- POLLED, because the window opens on the CAST: the slab is still rising out of the ground (and the
-- cast may still be in flight) when this first looks, so a single glance finds nothing and the one
-- thing the player is meant to be looking at goes unmarked.
local function markAt(focus: Vector3, mine: number)
	task.spawn(function()
		local deadline = os.clock() + MARK_WAIT
		while token == mine and os.clock() < deadline do
			local part = nearestPropTo(focus)
			if part then
				local h = Instance.new("Highlight")
				h.Name = "SlowMoMark"
				h.FillTransparency = 0.85
				h.OutlineTransparency = 0
				h.FillColor = MARK_COLOR
				h.OutlineColor = MARK_COLOR
				h.DepthMode = Enum.HighlightDepthMode.Occluded
				h.Adornee = part.Parent :: any
				h.Parent = part
				mark = h
				return
			end
			task.wait(0.1)
		end
	end)
end

-- Fade a piece of the dressing out and let it go. Destroyed rather than left at rest: both live in
-- shared containers (Lighting, the SFX bus), and a spent PitchShiftSoundEffect sitting on the bus at
-- octave 1 is a DSP stage every sound in the game keeps paying for.
local function fadeOutAndDestroy(inst: Instance?, props: { [string]: any })
	if not inst then
		return
	end
	local tween = TweenService:Create(inst, TweenInfo.new(OUT_TIME), props)
	tween.Completed:Once(function()
		inst:Destroy()
	end)
	tween:Play()
end

function SlowMo.start(seconds: number, focus: Vector3?)
	token += 1
	local mine = token

	-- ALREADY RUNNING: extend the window, never rebuild it. The tutorial raises this twice on the same
	-- beat — once as the player closes on the wall, again when the key appears — and tearing the pitch
	-- shift down and back up between them is an audible bump on what is meant to be one continuous
	-- drop.
	if grade or pitch then
		if seconds > 0 then
			task.delay(seconds, function()
				if token == mine then
					SlowMo.stop()
				end
			end)
		end
		return
	end

	local group = SoundKit.sfxGroup()
	if group then
		local p = Instance.new("PitchShiftSoundEffect")
		p.Name = PITCH_NAME
		p.Octave = 1
		p.Parent = group
		pitch = p
		TweenService:Create(p, TweenInfo.new(IN_TIME), { Octave = OCTAVE }):Play()
	end

	-- Skipped rather than softened on a phone: this is a full-screen post effect on the one device
	-- that cannot spare one, and the pitch drop carries the moment on its own.
	if not PerfMode.on() then
		local c = Instance.new("ColorCorrectionEffect")
		c.Name = GRADE_NAME
		c.Saturation = 0
		c.Contrast = 0
		c.TintColor = Color3.new(1, 1, 1)
		c.Parent = Lighting
		grade = c
		TweenService:Create(c, TweenInfo.new(IN_TIME), {
			Saturation = SATURATION, Contrast = CONTRAST, TintColor = TINT,
		}):Play()
	end

	CameraPunch.fov(FOV_IN)
	CameraPunch.dolly(DOLLY)
	if focus then
		markAt(focus, mine)
	end

	if seconds > 0 then
		task.delay(seconds, function()
			if token == mine then
				SlowMo.stop()
			end
		end)
	end
end

function SlowMo.stop()
	if not (grade or pitch or mark) then
		return
	end
	token += 1
	if mark then
		mark:Destroy()
		mark = nil
	end
	fadeOutAndDestroy(pitch, { Octave = 1 })
	fadeOutAndDestroy(grade, { Saturation = 0, Contrast = 0, TintColor = Color3.new(1, 1, 1) })
	pitch, grade = nil, nil
	CameraPunch.fov(FOV_OUT)
end

return SlowMo
