--!nonstrict
--@title: GarageAudio
--[[@description:
	The garage's voice: open/close, the podium reveal thud, panel ticks and the buy/equip payoffs.
	WHICH cue and how it's tuned is the garage's business; playing it is Shared/UiSound's, so the
	throttle and the SFX routing are the same ones every other panel uses. Pure helper, no Init/Start.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Controllers = script:FindFirstAncestor("Controllers")
local RarityConfig = require(ReplicatedStorage.Config.RarityConfig)
local UiSound = require(Controllers:WaitForChild("Shared"):WaitForChild("UiSound"))
local MusicController = require(Controllers:WaitForChild("Audio"):WaitForChild("MusicController"))

local GarageAudio = {}

-- The garage is its own room: the lobby track has no business under it, but cutting a song dead is
-- worse than hearing it — so the Music group fades and the track goes on playing behind the silence
-- (MusicController.SetSilenced), and you come back to where it got to. SFX are untouched: the whole
-- point is that the podium thud, the sprays and the buys are the only things left to hear.
local MUSIC_KEY = "Garage"
local MUSIC_OUT = 1.1 -- slower than the entrance, so the fade outlives the panels flying in
local MUSIC_IN = 1.6 -- slower still coming back: the lobby should swell, not snap on

-- Names as they exist in ReplicatedStorage.Sounds.SoundLibrary; the shared open/close/tick come from
-- UiSound so a panel can't drift from the rest of the game on the cues everything shares.
local THUD = "Land" -- the podium disc settling
local BUY = "Purchase"
local DENY = "Wrong Way" -- 0.94s race warning; the closest thing the library has to a refusal

-- The reveal's three channels land ~0.08-0.11s in (GarageShowroom.step), so the thud is delayed to hit
-- WITH the landing instead of announcing a lift that hasn't happened yet.
local THUD_DELAY = 0.07

function GarageAudio.open()
	UiSound.play(UiSound.OPEN, 0.55)
end

function GarageAudio.close()
	UiSound.close() -- the shared whoosh + click; the click is what cuts through the garage's fade-out
end

-- Balanced against the garage's held-resources flag, not its open/close cues: an Open that throws
-- part-way still tears down, and the music has to come back with everything else or the lobby stays
-- silent for the rest of the session.
function GarageAudio.holdMusic(on: boolean)
	MusicController:SetSilenced(MUSIC_KEY, on, if on then MUSIC_OUT else MUSIC_IN)
end

-- Stepping through the panel (an ability, a paint, a skin) -- nothing moves in the world, so this is
-- the only feedback. Pitched up a touch so it reads as a UI blip rather than the lap cue it is.
function GarageAudio.tick()
	UiSound.play(UiSound.TICK, 0.28, 1.35)
end

-- Every garage button presses with this, bound once in GarageHud, so a control that does nothing
-- audible on its own (Customize, the arrows, the sub-mode rail) still answers the press. Cues that
-- follow it -- tab, bought, equipped, denied -- are layered so the throttle doesn't eat them as
-- repeats of this one.
function GarageAudio.click()
	UiSound.play(UiSound.TICK, 0.3, 1.6)
end

-- Karts <-> abilities: a bigger move than stepping within a list, so it gets the open cue pitched up
-- rather than the tick.
function GarageAudio.tab()
	UiSound.play(UiSound.OPEN, 0.4, 1.2, true)
end

-- A kart switch drives the podium, so the sound is the platform landing rather than a UI blip. Pitch
-- rises with rarity, so cycling up the roster audibly climbs.
function GarageAudio.kartReveal(rarity: string?)
	local rank = RarityConfig.rank(rarity)
	local speed = 0.92 + (rank - 1) * 0.05
	task.delay(THUD_DELAY, function()
		UiSound.play(THUD, 0.6, speed)
	end)
end

-- The payoff. Summon Rarity 1..4 are ~1.2s fanfares -- far too long to fire on every arrow press, so
-- they are reserved for actually committing to something. Mythic (rank 5) shares the top fanfare.
function GarageAudio.equipped(rarity: string?)
	UiSound.play("Summon Rarity " .. math.clamp(RarityConfig.rank(rarity), 1, 4), 0.5, nil, true)
end

function GarageAudio.bought()
	UiSound.play(BUY, 0.6, nil, true)
end

-- Buying a WRAP or a SKIN, where the product IS paint: the can rattles, then it sprays. Replaces the
-- generic Purchase chime on those two buys only — a kart and an ability still get the chime, so the
-- can is what tells you which kind of thing you just bought without reading anything.
--
-- The two halves are separate because they belong to different moments: the rattle is the PRESS (the
-- can being shaken, before the server has answered), and the hiss belongs to the paint actually
-- landing — GarageSpray fires it on the frame its jets open, so the sound is what the cans are doing.
-- `kind` picks the hiss: "wrap" and "skin" have their own so the two don't blur together.
local SHAKE = "Spray Can Shake"
local SPRAY = { wrap = "Spraypaint", skin = "Spray Paint v2" }
local SPRAY_DELAY = 0.22 -- the rattle has to finish winding up before the hiss starts

function GarageAudio.canShake()
	UiSound.play(SHAKE, 0.45, nil, true)
end

function GarageAudio.hiss(kind: string?)
	UiSound.play(SPRAY[kind or "wrap"] or SPRAY.wrap, 0.55, nil, true)
end

-- Both halves in one, for a paint that arrives with no press behind it (a crate, a gift).
function GarageAudio.sprayed(kind: string)
	GarageAudio.canShake()
	task.delay(SPRAY_DELAY, function()
		GarageAudio.hiss(kind)
	end)
end

-- The unlock is two cues, not one: the charge is what the fanfare lands ON. Dropped well below its
-- normal pitch so the open whoosh reads as something winding up rather than a panel arriving — and
-- deeper the rarer the item, so the wind-up already tells you how big the payoff is going to be.
function GarageAudio.unlockCharge(rarity: string?)
	UiSound.play(UiSound.OPEN, 0.42, 0.82 - RarityConfig.rank(rarity) * 0.04, true)
end

-- The charge whoosh is a transient: it announces the wind-up and is gone, leaving the rest of the
-- charge silent for the fanfare to land in. This is the BED under it — it swells for the whole charge
-- so the payoff arrives on a build. The library has no wind, so it's the engine's air loop pitched far
-- down, where it reads as rushing air rather than as a car; looped because the top tiers' charge can
-- outlast the clip. Fades rather than cuts, so it is still under the first beat of the fanfare.
local WIND = "Engine Air Loop"
local WIND_PITCH = 0.45
local WIND_PEAK = 0.5
local WIND_FADE = 0.25

function GarageAudio.unlockWind(rarity: string?, duration: number)
	local wind = UiSound.play(WIND, 0, WIND_PITCH, true)
	if not wind then
		return
	end
	wind.Looped = true
	local peak = WIND_PEAK * (0.8 + RarityConfig.rank(rarity) * 0.04)
	TweenService:Create(wind, TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
		Volume = peak,
	}):Play()
	task.delay(duration, function()
		if not wind.Parent then
			return
		end
		TweenService:Create(wind, TweenInfo.new(WIND_FADE), { Volume = 0 }):Play()
		-- Dropped as soon as it is silent: UiSound's reap is sized off the CLIP, and a 9s loop slowed to
		-- 0.45 would otherwise sit in SoundService for twenty seconds after nobody can hear it.
		task.delay(WIND_FADE, function()
			wind:Destroy()
		end)
	end)
end

-- The payoff, one tier louder than an equip's — this is the biggest thing that happens in the garage.
function GarageAudio.unlocked(rarity: string?)
	UiSound.play("Summon Rarity " .. math.clamp(RarityConfig.rank(rarity), 1, 4), 0.75, nil, true)
	UiSound.play(UiSound.REWARD, 0.3, 1.2, true)
end

-- Refused: the price is right there and the button did nothing, so silence reads as a broken button.
-- "Wrong Way" is the library's only negative cue (a race warning); pitched down it stops sounding like
-- a lap event and lands as a flat "no". Swap the name here if a dedicated deny sound ever ships.
function GarageAudio.denied()
	UiSound.play(DENY, 0.45, 0.85, true)
end

return GarageAudio
