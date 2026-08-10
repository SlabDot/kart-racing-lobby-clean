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
-- Purpose-built cues for the ability picker. Committing to an ability is not the same gesture as
-- moving between tabs, and it should not share the navigation tick.
UiSound.ABILITY = "Ability Cast"
UiSound.DENIED = "Ability Denied"
UiSound.FANFARE = "Victory Sting" -- 3.9s payoff, for finishing a WHOLE thing (not a single reward)

local MIN_GAP = 0.05
local lastAt = 0

-- A dead or private id never fires Loaded, so the reap can't wait on it forever.
local LOAD_GRACE = 10

-- TimeLength reads 0 until the asset streams in, so a lifetime measured on a COLD clone is always the
-- 3s floor -- and a cue slower than that to arrive gets destroyed before it is ever heard, while one
-- that arrives at 2s is heard late. Both are the same bug, and the rarely-played cues (the unlock
-- fanfares) are exactly the ones that are cold. So the clock starts when the sound is actually ready.
local function reap(sound: Sound, speed: number?)
	Debris:AddItem(sound, math.max(sound.TimeLength / (speed or 1) + 0.25, 3))
end

local function reapWhenLoaded(sound: Sound, speed: number?)
	if sound.IsLoaded then
		reap(sound, speed)
		return
	end
	local done = false
	local function once()
		if done then
			return
		end
		done = true
		reap(sound, speed)
	end
	sound.Loaded:Once(once)
	task.delay(LOAD_GRACE, once)
end

-- `layered` exempts a cue from the throttle: it is a second voice deliberately stacked on the one
-- just played (UiSound.close), not a repeat racing it.
local function emit(sound: Sound, volume: number?, speed: number?, layered: boolean?): Sound?
	local now = os.clock()
	if not layered then
		if now - lastAt < MIN_GAP then
			sound:Destroy()
			return nil
		end
		lastAt = now
	end
	sound.Volume = volume or 0.5
	if speed then
		sound.PlaybackSpeed = speed
	end
	sound.Parent = SoundService -- UI cues are non-positional
	sound:Play()
	reapWhenLoaded(sound, speed)
	return sound
end

-- `layered` is the same exemption emit() takes: a cue deliberately stacked on the one just played (a
-- payoff under a button's click), not a repeat racing it, so the throttle must not eat it.
function UiSound.play(name: string, volume: number?, speed: number?, layered: boolean?): Sound?
	-- A missing LIBRARY entry is already skipped rather than raised (see the header) — but a missing
	-- CONSTANT is not: UiSound.Typo is nil, and nil reaches SoundKit.get as a name and throws from
	-- inside a cue, taking the caller's click handler down with it. The whole point of this module is
	-- that a sound can never be the thing that breaks a button, so name it and carry on.
	if type(name) ~= "string" then
		warn(`[UiSound] play() called with a {typeof(name)} name — a UiSound.* constant that does not exist?`)
		return nil
	end
	local sound = SoundKit.get(name) -- get, not play: the handle is needed to tune it before it starts
	return if sound then emit(sound, volume, speed, layered) else nil
end

-- Same, but falls back to a raw asset id when the library has no `name` yet — mirrors
-- Assets.playSoundWithFallback on the ability side, so a cue can ship before its asset is authored.
-- Adding the library entry later swaps it with no code change.
function UiSound.playWithFallback(name: string, fallbackId: string, volume: number?, speed: number?): Sound?
	return emit(SoundKit.get(name) or SoundKit.fromId(fallbackId), volume, speed)
end

-- THE DISMISSAL CUE: the whoosh with a click layered on top. The whoosh is the panel leaving; the
-- click is the button you pressed, and it's the half that stays audible under the exit animation.
-- Every panel calls this rather than picking its own, so closing anything sounds the same.
local WHOOSH_VOL = 0.5
local CLICK_VOL, CLICK_PITCH = 0.45, 1.6
function UiSound.close(): Sound?
	local whoosh = UiSound.play(UiSound.CLOSE, WHOOSH_VOL)
	local click = SoundKit.get(UiSound.TICK)
	if click then
		emit(click, CLICK_VOL, CLICK_PITCH, true)
	end
	return whoosh
end

return UiSound
