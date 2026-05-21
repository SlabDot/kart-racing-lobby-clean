--!nonstrict
-- Audio/Stinger: one-shot musical cues (level up, victory, jumpscare) that
-- automatically duck the running Music track for the cue's duration. The
-- stinger itself plays through the Music bus so the user's Music slider
-- still controls it.
--
-- Stinger.play(ReplicatedStorage.Sounds.Victory, { duck = 0.25, restoreSecs = 1.5 })

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService      = game:GetService("SoundService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Audio    = Packages.Audio
local Mixer    = require(Audio.Mixer)
local Music    = require(Audio.Playback.Music)

local Stinger = {}

local DEFAULT_DUCK         = 0.3
local DEFAULT_RESTORE_SECS = 1.25
local DUCK_FADE            = 0.4

function Stinger.play(template: Sound, opts): Sound?
	if not (typeof(template) == "Instance" and template:IsA("Sound")) then
		warn("Audio.Stinger.play: expected a Sound template")
		return nil
	end
	opts = opts or {}

	local duck        = opts.duck or DEFAULT_DUCK
	local restoreSecs = opts.restoreSecs or DEFAULT_RESTORE_SECS

	local clone = template:Clone()
	clone.Volume = opts.volume or template.Volume
	clone.SoundGroup = Mixer.group(opts.bus or "Music")
	clone.Parent = SoundService

	Music.duck(duck, DUCK_FADE)
	clone:Play()

	clone.Ended:Once(function()
		Music.unduck(restoreSecs)
		clone:Destroy()
	end)
	-- Safety: stinger that never fires Ended (looped templates etc.)
	clone.Stopped:Once(function()
		Music.unduck(restoreSecs)
		if clone.Parent then clone:Destroy() end
	end)

	return clone
end

return Stinger
