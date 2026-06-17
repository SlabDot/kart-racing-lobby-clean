--@title: enums
--@author: wharkk
--@date: 04/23/26
--[[@description: Frozen string-enum tables shared as the single source of truth for server/client vocabularies. ]]

local Enums = {}

Enums.Phase = table.freeze({
	Intermission = "Intermission",
	Voting = "Voting",
	-- Post-vote loadout pick: clients open the SelectionController (kart + 3 ability
	-- slots), choices persist via the existing equip remotes, then Loading spawns them.
	Selection = "Selection",
	Loading = "Loading",
	Countdown = "Countdown",
	Racing = "Racing",
	PostRace = "PostRace",
})

return table.freeze(Enums)
