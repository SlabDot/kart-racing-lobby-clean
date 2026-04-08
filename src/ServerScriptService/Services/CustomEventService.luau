local CustomEventService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local AnalyticsService = game:GetService("AnalyticsService")

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local PlayerDecisionEnum = Enums.PlayerDecisionEnum
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- New Bats
function CustomEventService.LogCustomEvent_CompletedGame(
	player,
	player1_decision,
	player2_decision,
	player1_AppliedSuperRoll,
	player2_AppliedSuperRoll,
	chosenPrize
)
	-- Determine outcome
	local outcome
	if player1_decision == PlayerDecisionEnum.SPLIT and player2_decision == PlayerDecisionEnum.SPLIT then
		outcome = "BothSplit"
	elseif player1_decision == PlayerDecisionEnum.STEAL and player2_decision == PlayerDecisionEnum.STEAL then
		outcome = "BothSteal"
	else
		outcome = "OneStealOneSplit"
	end

	-- Count super rolls
	local superRollCount = 0
	if player1_AppliedSuperRoll then superRollCount += 1 end
	if player2_AppliedSuperRoll then superRollCount += 1 end

	AnalyticsService:LogCustomEvent(
		player,
		"GameCompleted",
		1,
		{
			[Enum.AnalyticsCustomFieldKeys.CustomField01.Name] = outcome,
			[Enum.AnalyticsCustomFieldKeys.CustomField02.Name] = "SuperRolls:" .. superRollCount,
			[Enum.AnalyticsCustomFieldKeys.CustomField03.Name] = chosenPrize
		}
	)
end
--------------------------------------------------------------------------------------------------------------


return CustomEventService
