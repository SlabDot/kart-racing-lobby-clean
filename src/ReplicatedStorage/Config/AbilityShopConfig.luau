--!strict
--@title: AbilityShopConfig
--[[@description:
	Volts price per ability id, shared by AbilityService (buy validation) and
	AbilityShopController (price tags). Starters are listed at 0; an ability missing from
	this table sells at DefaultPrice. Disabled abilities are unbuyable (server checks the
	catalog flag, not price).
]]

return {
	DefaultPrice = 500,

	Prices = {
		-- Starters (owned from the first join).
		Jump = 0,
		BalloonBoost = 0,
		GiantMode = 0,

		-- Roster.
		NitroBoost = 400,
		MiniMode = 400,
		DiveStomp = 450,
		Magnetizer = 500,
		Shield = 500,
		TNTDrop = 500,
		CloneCar = 550,
		Invisibility = 600,
		BEWARE = 700,
		Rocket = 800,
		BlackHole = 900,
	} :: { [string]: number },
}
