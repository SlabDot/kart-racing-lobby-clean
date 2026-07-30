--!nonstrict
--@title: UiSound
--[[@description:
	Shared one-shot UI cues. Resolves by name through SoundKit (so a missing library entry is skipped,
	never an error), routes to SoundService, and throttles: holding an arrow or dragging a slider fires
	a cue every few frames, and un-gated that stacks into a buzz.

	  UiSound.play("Open UI", 0.5)
	  UiSound.play(UiSound.TICK, 0.3, 1.4)   -- pitched up reads as a UI blip
	  UiSound.playWithFallback("Ability Cast", "rbxassetid://…", 0.45, 1.2)

	Pure helper, no Init/Start. Names are as spelled in ReplicatedStorage.Sounds.SoundLibrary --
	"Close Ui" really is capitalised like that.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local Debris = game:GetService("Debris")

local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)

local UiSound = {}

UiSound.OPEN = "Open UI"
UiSound.CLOSE = "Close Ui"
UiSound.TICK = "Lap" -- 0.44s, the shortest thing in the library
UiSound.REWARD = "Coin"

local MIN_GAP = 0.05
local lastAt = 0

local function emit(sound: Sound, volume: number?, speed: number?): Sound?
	local now = os.clock()
	if now - lastAt < MIN_GAP then
		sound:Destroy()
		return nil
	end
	lastAt = now
	sound.Volume = volume or 0.5
	if speed then
		sound.PlaybackSpeed = speed
	end
	sound.Parent = SoundService -- UI cues are non-positional
	sound:Play()
	Debris:AddItem(sound, math.max(sound.TimeLength / (speed or 1) + 0.25, 3))
	return sound
end

function UiSound.play(name: string, volume: number?, speed: number?): Sound?
	local sound = SoundKit.get(name) -- get, not play: the handle is needed to tune it before it starts
	return if sound then emit(sound, volume, speed) else nil
end

-- Same, but falls back to a raw asset id when the library has no `name` yet — mirrors
-- Assets.playSoundWithFallback on the ability side, so a cue can ship before its asset is authored.
-- Adding the library entry later swaps it with no code change.
function UiSound.playWithFallback(name: string, fallbackId: string, volume: number?, speed: number?): Sound?
	return emit(SoundKit.get(name) or SoundKit.fromId(fallbackId), volume, speed)
end

return UiSound
