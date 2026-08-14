--!strict

--@title: Notify
--[[@description:
	Tells a player what a RECEIPT just handed them. Every Volts buy answers itself on its own result
	remote, so the client can compose that toast from what it asked for -- but a Robux purchase is
	granted inside ProcessReceipt with nothing going back to the surface that prompted it, which is why
	buying a wheel or a skin for Robux used to be answered by silence.

	Rewards travel, wording does not: the sentence is composed on the client (Shared/RewardNotice) so
	one voice covers this and the Volts paths both.

	Wired up by MonetizationService (which owns the remote); do not require directly.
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

-- The duplicate-refund half of the same door: a developer product is consumable, so an item already
-- owned is paid back rather than granted (ProductHandlers). The player still spent Robux, so they are
-- owed the news.
function Notify.refunded(player: Player, kind: string, id: string, volts: number)
	Network:FireClient(Notify.REMOTE, player, { refund = { kind = kind, id = id, volts = volts } })
end

return Notify
