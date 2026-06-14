--@title: enums
--@author: wharkk
--@date: 04/23/26
--[[@description: Frozen string-enum tables shared as the single source of truth for server/client vocabularies. ]]

local Enums = {}

Enums.Phase = table.freeze({
	Intermission = "Intermission",
	Voting = "Voting",
	Loading = "Loading",
	Countdown = "Countdown",
	Racing = "Racing",
	PostRace = "PostRace",
})

return table.freeze(Enums)
