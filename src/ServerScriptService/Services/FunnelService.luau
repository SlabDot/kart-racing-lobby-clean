local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local AnalyticsService = game:GetService("AnalyticsService")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Helper Function

--[[
Generate a funnel id for a funnel meant to track lifetime progress.
]]
function module.GetStableFunnelId(player, funnelName)
	return tostring(player.UserId) .. "_" .. funnelName
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Funnel for Name Tag Upgrade
function module.HandleFunnel_NameTagUpgrade(player, newLevel)
	-- Upgraded Tag
	AnalyticsService:LogFunnelStepEvent(
		player,
		"NameTag_Upgrade",
		module.GetStableFunnelId(player, "NameTag_Upgrade"),
		newLevel
	)
end
--------------------------------------------------------------------------------------------------------------


return module
