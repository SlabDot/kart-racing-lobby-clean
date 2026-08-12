--!strict

--@title: GamepassList
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Gamepasses by name (the name is the key used everywhere, not the raw asset id), in the shape
	Gamepasses.luau wants: Id (Roblox gamepass asset id) and GiftProductId (optional dev product at
	the same price; gifting prompts it and its receipt awards the pass to the recipient).

	Derived from ShopConfig.Gamepasses -- add a pass THERE, in one row, alongside how it presents in
	the shop and what owning it awards. A row with no id yet is skipped: SyncAll would otherwise ask
	Roblox about pass 0 on every join.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ShopConfig = require(ReplicatedStorage.Config.ShopConfig)

export type Entry = {
	Id: number,
	GiftProductId: number?,
	Replaces: string?, -- owning this pass answers HasGamepass for the named older pass too
}

local list: { [string]: Entry } = {}

for _, pass in ShopConfig.Gamepasses do
	if pass.id > 0 then
		list[pass.name] = { Id = pass.id, GiftProductId = pass.giftProductId, Replaces = pass.replaces }
	end
end

return list
