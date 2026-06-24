--@title: PlayerData (server domains)
--[[@description: Per-domain accessor facade over DataService (the data owner). Each domain is its
	own small module under here; this aggregates them so callers do
	`local PlayerData = require(<DataService>.Domains)` then e.g. `PlayerData.Coins.TrySpend(p, 50)`.
	Pure accessors with no Init/Start — DataService still solely owns ProfileStore + the Replica.
	The win: the read-then-Increment spend guard and the EquippedAbility loadout-mirror live in ONE
	place each instead of being re-implemented across services. ]]

local Domains = {}

Domains.Coins = require(script.Coins)
Domains.Karts = require(script.Karts)
Domains.Abilities = require(script.Abilities)
Domains.Quests = require(script.Quests)
Domains.Inventory = require(script.Inventory)

return Domains
