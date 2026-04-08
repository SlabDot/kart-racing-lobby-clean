local DailyQuestConfig = {
	
	-- Quest Definitions
	Quests = {
		
		FriendDuels = {
			Title = "Duel with a Friend",
			
			Goal = 1,
		},
		
		PlayTime = {
			Title = "Play for 15 Minutes",
			
			Goal = 60 * 15, -- 15 minutes in seconds
		},
		
		MatchesPlayed = {
			Title = "Split 10 Times",
			
			Goal = 10,
		}
	},
	
	ResetInterval = 86400,
}

return DailyQuestConfig