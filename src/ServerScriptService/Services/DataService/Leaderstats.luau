--!strict

--@title: Leaderstats
--@author: wharkk
--@date: 04/22/26
--[[@description:
	List of top level DataTemplate fields to mirror into Roblox's
	leaderstats Folder. Order here controls the order shown on the
	in game leaderboard.

	The value type is inferred from the initial value in DataTemplate:
		number  -> NumberValue
		string  -> StringValue
		boolean -> BoolValue

	Example:
		return { "Coins", "Gems" }
]]

return {
	-- "Coins",
	"Coins",
} :: { string }
