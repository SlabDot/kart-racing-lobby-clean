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

	-- Per-kart leveling: the kart you raced with earns XP each match (+bonus on a win) and drops
	-- Volts per kart level gained. Reward is Volts-only for now (more reward types later).
	KartXPPerMatch = 50,
	KartXPWin = 50,
	KartLevelUpVolts = 75,
}
