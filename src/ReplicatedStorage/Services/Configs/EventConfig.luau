local module = {}

module.Settings = {
	FREQUENCY = 60 * 60 * 1, -- Every hour
	DURATION = 60 * 15,  -- 15 minutes
}

--module.Settings = {
--	FREQUENCY = 60 * 60 * 1, -- every 2 minute
--	DURATION = 60 * 45,  -- 1 minute
--}


module.Attributes = {
	IS_EVENT_ACTIVE = "IsEventActive",
	LAST_EVENT_END_TIME = "LastEventEndTime",
	NEXT_EVENT_START_TIME = "NextEventStartTime",
	
	NUM_JACKPOTS = "NumJackpots",
}

module.JACKPOT_DEFAULT_WEIGHT = 1
module.JACKPOT_EVENT_WEIGHT = 10

module.SERVER_JACKPOT_MAX = 10

return module
