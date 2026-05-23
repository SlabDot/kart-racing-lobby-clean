--@title: enums
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Shared string enum tables for cross-script contracts. Any time
	the server and client need to agree on a fixed vocabulary
	(phase names, states, kinds, etc.), define it here and require
	this module on both sides so there is one authoritative source
	for the strings.

	Add more frozen sub-tables as new enums come up.

	Currently holds:
		Enums.Phase - round state machine phase names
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
