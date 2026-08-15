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

-- Bumped by every start and every stop, so a window that ends early cannot be taken down a second
-- time by its own expiry timer.
local token = 0
local grade: ColorCorrectionEffect? = nil
local pitch: PitchShiftSoundEffect? = nil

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

function SlowMo.start(seconds: number)
	SlowMo.stop()
	token += 1
	local mine = token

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

	if seconds > 0 then
		task.delay(seconds, function()
			if token == mine then
				SlowMo.stop()
			end
		end)
	end
end

function SlowMo.stop()
	if not (grade or pitch) then
		return
	end
	token += 1
	fadeOutAndDestroy(pitch, { Octave = 1 })
	fadeOutAndDestroy(grade, { Saturation = 0, Contrast = 0, TintColor = Color3.new(1, 1, 1) })
	pitch, grade = nil, nil
	CameraPunch.fov(FOV_OUT)
end

return SlowMo
