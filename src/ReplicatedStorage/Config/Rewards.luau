--@title: rewards
--@author: wharkk
--@date: 04/23/26
--[[@description: End-of-race coin payouts; players below MinLapsForPayout laps get nothing (no idle payout). ]]

local Rewards = {
	-- Volts (the Coins data field, branded Volts in game).
	-- FALLBACKS. Every matchmaking mode has its own numbers in Rewards.Modes below and these are only
	-- reached by a match with no mode id -- keep them in the same shape as a mode row.
	WinnerCoins = 5,
	LoserCoins = 2,
	-- Extra Volts for actually completing the lap goal (stacks with win/lose payout).
	FinishBonus = 0,

	-- THE ROUND'S CEILING. The most Volts one race can pay a player, whatever it is made of: bolts off
	-- the road, the placement, an account level, a kart level. Enforced in Match.payout, which is the
	-- one place that sees all four -- and spent in the order a player earned them, so the bolts they
	-- watched themselves collect are never the part taken away.
	--
	-- Added 2026-08-31. The parts had each been tuned against the race payout and never against each
	-- other, and together they had drifted to 37-49 a race -- two thirds of it from the road and the
	-- two level drips rather than from finishing anywhere in particular. TrackVoltsPerRace and
	-- LevelUpVolts were halved in the same pass; this is the backstop that keeps the next tuning
	-- honest, and the number VIP cannot buy past.
	MaxVoltsPerRace = 30,

	-- ANTI-FARM GATE. Under this many completed laps a player is paid NOTHING for the match -- not the
	-- win, not the loss, not the finish bonus -- however it ended. A bot parked on the grid wins its
	-- share of a team match by doing nothing at all, and an idle payout is the whole reason to write
	-- one. Volts earned DURING the race (laps, overtime, bolts off the road) are unaffected: each
	-- already required the player to do the thing.
	MinLapsForPayout = 1,

	-- XP (see Config.Progression for the level curve).
	XPPerLap = 15,
	XPFinish = 25,
	XPWin = 50,

	-- Where a player's VERY FIRST race leaves them, as a fraction of the level-1 bar -- the numbers
	-- above would carry most first races clean past level 2. Half is the whole point: the win screen's
	-- bar stops in the middle with level 2's reward drawn beside it, so the first thing a new player
	-- learns about levelling is what the next race is worth. Applied once, to a level-1 account with
	-- no XP at all (Match.payout).
	FirstRaceXPFill = 0.5,

	-- ...and the SECOND race finishes that level, whatever it earned. The half-full bar is the tutorial's
	-- closing promise -- one more race -- and the honest curve does not keep it: 3 laps and a finish is
	-- 70 XP against the 125 still owed, so a promise made in two races was paid in four. A top-up, never
	-- a cut: a race worth more than the rest of the bar keeps its own XP. Level 1 only.
	SecondRaceFinishesLevel1 = true,

	-- Volts dropped per level GAINED (a 2-level jump pays twice). Flat against a curve that gets
	-- steadily more expensive (Progression.xpToNext), so this decays on its own: at ~120 XP a race it is
	-- a level every ~1 race at level 1 and every ~5 by level 20. What it must NOT be is large -- at 100
	-- it paid ~29 Volts a race to a level-10 account, more than the whole race did.
	-- Halved from 20 on 2026-08-14: at 20 a level-1 account earned 24 Volts a race from levelling alone
	-- against 21 from the race itself, so the first hours of the game paid more for existing than racing.
	-- Halved again 10 -> 5 on 2026-08-31: see MaxVoltsPerRace.
	LevelUpVolts = 5,

	-- Fallbacks for a match whose mode has no row in Rewards.Modes below (ffa, a dev match, training).
	-- A NAMED mode should always have its own row -- these exist so an unlisted one still pays something
	-- rather than silently paying nothing.
	OvertimeVolts = 3,

	-- THE TRACK. Bolts swept up during the finale (VoltDropConfig.Finale), and the most any one racer
	-- can bank from them in a single race. Landing an ability used to pay, which made the reliable way
	-- to earn "pick the softest target and hit them eight times" rather than "drive". The road pays
	-- instead: it costs a line, it can be taken from you, and it runs out. Past the cap a racer simply
	-- stops collecting -- the bolt stays on the road for somebody who still can.
	--
	-- Halved 20 -> 10 on 2026-08-31: at 20 the road paid more than winning a 5v5 did, so the race's own
	-- result was the small half of its payout. See MaxVoltsPerRace.
	TrackVoltsPerRace = 10,

	-- Multiplies the race payout (placement + finish bonus) for VIP owners. The pass was a one-time
	-- 250-Volt drop, which is nothing to keep paying for; this is what makes it worth owning.
	VipPayoutMultiplier = 1.5,

	-- ...and the same again for a HARD map (MapConfig.HasObstacles). The variant is all risk today --
	-- same payout, boulders and barrels on top -- so the ballot's red tile needs a reason to be picked.
	-- Multiplies the placement + finish bonus only, like VIP does; laps, overtime and bolts are paid
	-- live at face value, and the race's Volt ceiling still caps the total.
	HardMapPayoutMultiplier = 1.5,

	-- A FIELD OF BOTS PAYS LESS, scaled by how much of it was AI: a full human grid pays 1x, an
	-- all-bot field pays this. Farming Volts against AI is the cheapest exploit in a racer and it needs
	-- no anti-cheat to answer -- the payout answers it, and a player who just wants a quiet race with
	-- bots still gets one, and still gets paid, without anyone being flagged or grabbed for it.
	BotFieldPayoutFloor = 0.35,

	-- Per-kart leveling: the kart you raced with earns XP each match (+bonus on a win) and drops
	-- Volts per kart level gained. Reward is Volts-only for now (more reward types later).
	KartXPPerMatch = 50,
	KartXPWin = 50,
	-- Volts per kart level, MULTIPLIED BY THE LEVEL REACHED (level 4 pays 4x this). A flat rate made
	-- rotating karts pay better than sticking with one: every fresh kart restarts on the cheap end of
	-- the XP curve, so a farmer collected first levels over and over.
	KartLevelUpVolts = 2,
	-- ...but the multiplier has to STOP. Level cost climbs linearly (Progression.xpToNext) and so did
	-- the payout, which cancelled out into a permanent ~45 Volts a race that grew instead of tapering --
	-- more than the race itself paid, forever. Capping the multiplier keeps the anti-farm shape (a
	-- rotator still collects 1x, 2x, 3x and never reaches the cap) while letting the rising cost of a
	-- level do what it was always meant to do.
	--
	-- Halved to 2 and the cap pulled 6 -> 4 on 2026-08-14. The two knobs together decided where the
	-- curve PEAKS, and at 4/6 the peak sat at kart level 6 paying 10.7 Volts a race -- half a race, and
	-- still climbing over the first six levels rather than tapering from the start. At 2/4 it peaks at
	-- 4.6 around level 4 and falls away from there, which is the drip this was always described as.
	KartLevelVoltsMaxLevel = 4,
}

-- Volts for reaching kart level `level`. One door, because the garage advertises the NEXT level's
-- reward off the same numbers -- a cap applied only at the payout would have it promise more than the
-- race pays.
function Rewards.kartLevelVolts(level: number): number
	local scale = math.min(math.max(1, math.floor(level)), Rewards.KartLevelVoltsMaxLevel or math.huge)
	return (Rewards.KartLevelUpVolts or 0) * scale
end

-- PER-MODE PAYOUTS. Keyed by MatchModes id; that file owns the same modes' timers, so a new mode needs
-- a row in both. `second` is only read where a mode has THREE OR MORE teams — in a 2-team mode second
-- place IS the loser, so the row's `lose` is what pays.
--   win / second / lose  are the end-of-race payout, and are gated on MinLapsForPayout above.
--   overtime  is paid live during the race (Round/Race/RaceVolts), as are track pickups --
--   those pay their own face value (VoltDropConfig.Finale), the same in every mode.
Rewards.Modes = {
	["1v1"] = { win = 5, lose = 2, overtime = 3 },
	["1v1v1"] = { win = 6, second = 4, lose = 2, overtime = 4 },
	["2v2"] = { win = 7, lose = 3, overtime = 4 },
	-- Tutorial 2v2. Pays a shade under a real 2v2 and its LOSE rate is generous on purpose: a first
	-- race that ends in nothing is a first race that teaches nobody to come back.
	["beginners"] = { win = 6, lose = 4, overtime = 4 },
	["3v3"] = { win = 9, lose = 4, overtime = 5 },
	["4v4"] = { win = 10, lose = 4, overtime = 6 },
	["2v2v2"] = { win = 10, second = 7, lose = 3, overtime = 5 },
	["5v5"] = { win = 10, lose = 3, overtime = 5 },

	-- A series pays ONCE, for the whole best-of-three, so it pays about double its one-race twin --
	-- three rounds of racing for a single 1v1's five Volts is the worst rate in the game.
	["series1v1"] = { win = 11, lose = 4, overtime = 3 },
	["series2v2"] = { win = 14, lose = 6, overtime = 4 },
	["series3v3"] = { win = 18, lose = 8, overtime = 5 },

	-- Ranked pays the same Volts as its unranked twin: the trophies are the reward, and paying more
	-- here would make ranked the grind rather than the ladder.
	["ranked1v1"] = { win = 5, lose = 2, overtime = 3 },
	["ranked2v2"] = { win = 7, lose = 3, overtime = 4 },
	["ranked3v3"] = { win = 9, lose = 4, overtime = 5 },
} :: { [string]: { [string]: number } }

-- The numbers for `modeId`, falling back to the flat ones above for a match with no mode (a dev match,
-- an unlisted mode). Never returns nil: a payout path must always have something to pay.
function Rewards.forMode(modeId: string?): { [string]: number }
	local row = if modeId then Rewards.Modes[modeId] else nil
	if row then
		return row
	end
	return {
		win = Rewards.WinnerCoins,
		lose = Rewards.LoserCoins,
		overtime = Rewards.OvertimeVolts,
	}
end

return Rewards
