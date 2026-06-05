--@title: enums
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Shared frozen string-enum tables for cross-script contracts (one authoritative
	source for vocabularies the server and client must agree on).
]]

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
