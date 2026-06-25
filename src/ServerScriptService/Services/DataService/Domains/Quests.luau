--@title: PlayerData.Quests
--@description: Daily-quest set + play streak accessors over DataService.

local DataService = require(script.Parent.Parent)

local Quests = {}

function Quests.Get(player: Player)
	local q = DataService:Get(player, "Quests")
	return if type(q) == "table" then q else { Day = "", Progress = {}, Claimed = {} }
end

function Quests.Set(player: Player, quests: { Day: string, Progress: { [string]: number }, Claimed: { [string]: boolean } })
	DataService:Set(player, "Quests", quests)
end

function Quests.GetStreak(player: Player)
	local s = DataService:Get(player, "Streak")
	return if type(s) == "table" then s else { Count = 0, LastDay = "" }
end

function Quests.SetStreak(player: Player, count: number, lastDay: string)
	DataService:Set(player, "Streak", { Count = count, LastDay = lastDay })
end

return Quests
