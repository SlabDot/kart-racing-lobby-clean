local GameTableStateEnum = {
	EMPTY = "EMPTY",                       -- No one at the table
	WAITING = "WAITING",                   -- One player at the table
	BEGINNING = "BEGINNING",               -- Two players at the table, waiting for the count down
	LOOPING_PRIZES = "LOOPING_PRIZES",     -- Looping Prizes
	DECISION = "DECISION",                 -- Decision Phase
	RESULTS = "RESULTS",                   -- Results Phase
	COMPLETION = "COMPLETION"              -- Completed The Game
}

local PlayerStateEnum = {
	IDLE = "IDLE",                         -- Not at a table
	WAITING = "WAITING",                   -- Waiting at a table of 1
	BEGINNING = "BEGINNING",               -- Two players at the table, waiting for the count down
	LOOPING_PRIZES = "LOOPING_PRIZES",     -- Looping Prizes
	DECISION = "DECISION",                 -- Decision Phase
	RESULTS = "RESULTS",                   -- Results Phase
	COMPLETION = "COMPLETION"              -- Completed The Game
}

local PlayerDecisionEnum = {
	SPLIT = "SPLIT",
	STEAL = "STEAL",
	CONFIRM = "CONFIRM",
}

local PlayerResultsEnum = {
	SUCCESSFUL_SPLIT = "SUCCESSFUL_SPLIT",
	FAILED_SPLIT = "FAILED_SPLIT",
	SUCCESSFUL_STEAL = "SUCCESSFUL_STEAL",
	FAILED_STEAL = "FAILED_STEAL",
}

local RevengeEnum = {
	STEALER = "STEALER",
	VICTIM = "VICTIM",
}

local LootTickSoundEnum = {
	CASH = "CASH",
	GOLD = "GOLD",
	DIAMOND = "DIAMOND",
	FIVE_MILLION_DIAMOND = "FIVE_MILLION_DIAMOND",
}

return {
	GameTableStateEnum = GameTableStateEnum,
	PlayerStateEnum = PlayerStateEnum,
	PlayerDecisionEnum = PlayerDecisionEnum,
	PlayerResultsEnum = PlayerResultsEnum,
	RevengeEnum = RevengeEnum,
	LootTickSoundEnum = LootTickSoundEnum,
}