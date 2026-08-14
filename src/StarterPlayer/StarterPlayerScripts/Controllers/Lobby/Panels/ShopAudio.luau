--!strict
--@title: ShopAudio
--[[@description:
	The shop's voice: what a buy, a refusal, a restock and a redeemed code sound like. WHICH cue and
	how it's tuned is the shop's business; playing it is Shared/UiSound's, so the throttle and the SFX
	routing are the ones every other panel uses. Same shape as GarageAudio (docs/audio.md).

	Every cue here is layered: it lands on the click that caused it, and the throttle would otherwise
	read it as that click repeating.
]]

local Controllers = script:FindFirstAncestor("Controllers")
local UiSound = require(Controllers:WaitForChild("Shared"):WaitForChild("UiSound"))

local ShopAudio = {}

-- The game's buy chime, already the garage's and the stock shelf's -- so paying for something sounds
-- the same wherever you did it. The shop used to score its own buys with Coin (the Volts PICKUP cue)
-- and Lap (the navigation blip), which made the biggest press on the page sound like walking over a
-- pickup.
local BUY = "Purchase"
-- Reserved for a bundle: 1.2s, and the only thing on this page you buy once and keep forever.
local UNLOCK = "Summon Rarity 4"

function ShopAudio.bought()
	UiSound.play(BUY, 0.6, nil, true)
end

-- A permanent unlock, one tier above an ordinary buy -- the chime with the fanfare under it. Same
-- two-cue shape as GarageAudio.unlocked, and for the same reason: one sound cannot be both the
-- everyday buy and the rare one.
function ShopAudio.unlocked()
	UiSound.play(BUY, 0.55, nil, true)
	UiSound.play(UNLOCK, 0.45, nil, true)
end

-- A paid reroll IS a purchase, but the shelf dealing itself back in is the payoff -- so the chime is
-- lighter and pitched up, and gets out of the way of the thing the player actually bought.
function ShopAudio.restocked()
	UiSound.play(BUY, 0.45, 1.15, true)
end

-- A code is a PAYOUT, not a purchase: nothing was spent, so it wears the coin rather than the till.
function ShopAudio.redeemed()
	UiSound.play(UiSound.REWARD, 0.5, 1.15, true)
end

-- Refused. DENIED ("Ability Denied") rather than the garage's pitched-down "Wrong Way": it is 0.16s
-- against 0.94s, and every refusal here also raises a toast that plays "Notif Bad" on its own. A short
-- dry nope sits UNDER that as one answer with an edge on it; a second full-length negative cue on top
-- reads as two things going wrong.
function ShopAudio.denied()
	UiSound.play(UiSound.DENIED, 0.5, nil, true)
end

return ShopAudio
