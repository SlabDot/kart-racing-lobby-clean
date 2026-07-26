--@title: rewards
--@author: wharkk
--@date: 04/23/26
--[[@description: End-of-race coin payouts; players below MinLapsForPayout laps get nothing (no idle payout). ]]

return {
	-- Volts (the Coins data field, branded Volts in game).
	WinnerCoins = 50,
	LoserCoins = 25,
	-- Extra Volts for actually completing the lap goal (stacks with win/lose payout).
	FinishBonus = 15,
	MinLapsForPayout = 1,

	-- XP (see Config.Progression for the level curve).
	XPPerLap = 15,
	XPFinish = 25,
	XPWin = 50,

	-- Volts dropped per level GAINED (a 2-level jump pays twice).
	LevelUpVolts = 100,

	-- Multiplies the race payout (placement + finish bonus) for VIP owners. The pass was a one-time
	-- 250-Volt drop, which is nothing to keep paying for; this is what makes it worth owning.
	VipPayoutMultiplier = 1.5,

	-- Per-kart leveling: the kart you raced with earns XP each match (+bonus on a win) and drops
	-- Volts per kart level gained. Reward is Volts-only for now (more reward types later).
	KartXPPerMatch = 50,
	KartXPWin = 50,
	-- Volts per kart level, MULTIPLIED BY THE LEVEL REACHED (level 4 pays 4x this). A flat rate made
	-- rotating karts pay better than sticking with one: every fresh kart restarts on the cheap end of
	-- the XP curve, so a farmer collected first levels over and over.
	KartLevelUpVolts = 15,
}
