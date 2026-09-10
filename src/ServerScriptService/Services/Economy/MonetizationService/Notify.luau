--!strict

--@title: Notify
--[[@description:
	Tells a player what a RECEIPT just handed them. Every Volts buy answers itself on its own result
	remote, so the client can compose that toast from what it asked for -- but a Robux purchase is
	granted inside ProcessReceipt with nothing going back to the surface that prompted it, which is why
	buying a wheel or a skin for Robux used to be answered by silence.

	Rewards travel, wording does not: the sentence is composed on the client (Shared/RewardNotice) so
	one voice covers this and the Volts paths both.

	The remote is created by MonetizationService. Anything else that hands a player something the
	client cannot see coming reaches it through `Import("Notify")` -- the admin wheel gift does.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local CatalogKinds = require(ReplicatedStorage.Config.CatalogKinds)

local Notify = {}

Notify.REMOTE = "RewardGranted"

function Notify.granted(player: Player, rewards: { CatalogKinds.Reward })
	if #rewards == 0 then
		return -- a grant that gave nothing has nothing to celebrate; the caller pays it back instead
	end
	Network:FireClient(Notify.REMOTE, player, { rewards = rewards })
end

-- The same door for something the player EARNED: a level-up, a ranked tier. It travels apart from
-- `granted` for one word -- the client's composer says "Bought" over an item, which is true of a till
-- and a lie about a reward ladder.
function Notify.earned(player: Player, rewards: { CatalogKinds.Reward })
	if #rewards == 0 then
		return
	end
	Network:FireClient(Notify.REMOTE, player, { rewards = rewards, earned = true })
end

-- The same door for a grant nobody paid for: an admin handing wheels out. `by` is the giver's display
-- name, and it is what turns the card from "you got a wheel" (which reads as a bug) into news. Same
-- remote on purpose -- one channel for "the server just gave you something", one composer at the far
-- end.
function Notify.gifted(player: Player, rewards: { CatalogKinds.Reward }, by: string)
	if #rewards == 0 or #by == 0 then
		return
	end
	Network:FireClient(Notify.REMOTE, player, { rewards = rewards, by = by })
end

-- The duplicate-refund half of the same door: a developer product is consumable, so an item already
-- owned is paid back rather than granted (ProductHandlers). The player still spent Robux, so they are
-- owed the news.
function Notify.refunded(player: Player, kind: string, id: string, volts: number)
	Network:FireClient(Notify.REMOTE, player, { refund = { kind = kind, id = id, volts = volts } })
end

return Notify
