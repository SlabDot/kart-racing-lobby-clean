--@title: rewards
--@author: wharkk
--@date: 04/23/26
--[[@description:
	End of race coin payouts. WinnerCoins goes to the player at
	position 1 on the final scoreboard; LoserCoins goes to every
	other player who completed at least MinLapsForPayout laps.
	Anyone below that lap threshold gets nothing, so idling in a
	kart for the full round doesn't pay out.

	Tune these numbers freely; they're read fresh at each race end.
]]



return {
	WinnerCoins = 50,
	LoserCoins = 25,
	MinLapsForPayout = 1,
}
