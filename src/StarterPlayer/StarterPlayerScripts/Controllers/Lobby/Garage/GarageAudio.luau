--!nonstrict
--@title: GarageAudio
--[[@description:
	The garage's voice: open/close, the podium reveal thud, panel ticks and the buy/equip payoffs.
	Every cue resolves by name through SoundKit, so a missing library entry is silently skipped and
	the garage keeps working. Pure helper — no Init/Start, required on demand.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local Debris = game:GetService("Debris")

local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)
local RarityConfig = require(ReplicatedStorage.Config.RarityConfig)

local GarageAudio = {}

-- Names as they exist in ReplicatedStorage.Sounds.SoundLibrary. "Close Ui" is spelled exactly like
-- that in the library -- do not "fix" the casing here, SoundKit looks it up by name.
local OPEN, CLOSE = "Open UI", "Close Ui"
local TICK = "Lap" -- 0.44s, the shortest thing in the library: reads as a UI tick, not a race cue
local THUD = "Land" -- the podium disc settling
local BUY = "Purchase"
local DENY = "Wrong Way" -- 0.94s race warning; the closest thing the library has to a refusal

-- The reveal's three channels land ~0.16-0.22s in (GarageShowroom.step), so the thud is delayed to hit
-- WITH the landing instead of announcing a lift that hasn't happened yet.
local THUD_DELAY = 0.14

-- Cycling can outrun the sounds -- holding an arrow fires a cue every few frames, and un-gated that
-- stacks into mush and drowns the music. One cue per window, newest wins.
local MIN_GAP = 0.07
local lastAt = 0

-- `layered` exempts a cue from the gap: it is a second voice deliberately stacked on the one just
-- played (GarageAudio.close), not a repeat racing it.
local function playTuned(name: string, volume: number, speed: number?, layered: boolean?)
	if not layered then
		local now = os.clock()
		if now - lastAt < MIN_GAP then
			return
		end
		lastAt = now
	end
	local sound = SoundKit.get(name) -- get, not play: we need the handle to tune it before it starts
	if not sound then
		return -- library entry missing; the garage is silent here rather than broken
	end
	sound.Volume = volume
	if speed then
		sound.PlaybackSpeed = speed
	end
	sound.Parent = SoundService -- UI cues are non-positional
	sound:Play()
	Debris:AddItem(sound, math.max(sound.TimeLength / (speed or 1) + 0.25, 3))
end

function GarageAudio.open()
	playTuned(OPEN, 0.55)
end

-- Whoosh + click, matching every other panel's dismissal (Shared/UiSound.close): the whoosh alone was
-- indistinguishable from the open cue under the garage's fade-out, the click cuts through it.
function GarageAudio.close()
	playTuned(CLOSE, 0.5)
	playTuned(TICK, 0.45, 1.6, true)
end

-- Stepping through the panel (an ability, a paint, a skin) -- nothing moves in the world, so this is
-- the only feedback. Pitched up a touch so it reads as a UI blip rather than the lap cue it is.
function GarageAudio.tick()
	playTuned(TICK, 0.28, 1.35)
end

-- Karts <-> abilities: a bigger move than stepping within a list, so it gets the open cue pitched up
-- rather than the tick.
function GarageAudio.tab()
	playTuned(OPEN, 0.4, 1.2)
end

-- A kart switch drives the podium, so the sound is the platform landing rather than a UI blip. Pitch
-- rises with rarity, so cycling up the roster audibly climbs.
function GarageAudio.kartReveal(rarity: string?)
	local rank = RarityConfig.rank(rarity)
	local speed = 0.92 + (rank - 1) * 0.05
	task.delay(THUD_DELAY, function()
		playTuned(THUD, 0.6, speed)
	end)
end

-- The payoff. Summon Rarity 1..4 are ~1.2s fanfares -- far too long to fire on every arrow press, so
-- they are reserved for actually committing to something. Mythic (rank 5) shares the top fanfare.
function GarageAudio.equipped(rarity: string?)
	playTuned("Summon Rarity " .. math.clamp(RarityConfig.rank(rarity), 1, 4), 0.5)
end

function GarageAudio.bought()
	playTuned(BUY, 0.6)
end

-- Refused: the price is right there and the button did nothing, so silence reads as a broken button.
-- "Wrong Way" is the library's only negative cue (a race warning); pitched down it stops sounding like
-- a lap event and lands as a flat "no". Swap the name here if a dedicated deny sound ever ships.
function GarageAudio.denied()
	playTuned(DENY, 0.45, 0.85)
end

return GarageAudio
