--!strict
--@title: EffectConfig
--[[@description:
	The chips in the Effects strip (SharedUI.Effects): the boosts and events a player can be UNDER
	right now, and what each one looks like. EffectService owns which are running and for how long;
	this owns their art, so a new one is a row here plus one `EffectService.grant` call.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local IconConfig = require(ReplicatedStorage.Config.IconConfig)

export type Kind = {
	id: string,
	icon: string,
	-- What the chip reads when the effect carries no `amount`; with one it reads the multiplier
	-- ("1.2x") instead, and with neither it counts down to `endsAt`.
	label: string?,
	title: string, -- the toast / tooltip wording, and what the chip is called anywhere else
	rarity: string?, -- tier the chip's art is painted in; nil keeps the authored look
}

local EffectConfig = {}

EffectConfig.Remote = "Effects"

-- The chip the strip is authored around; every other chip is a clone of it (SharedUI.Effects).
EffectConfig.Template = "FriendBoost"

-- Longest a chip may claim to be running. A grant with no end is a chip that outlives whatever
-- turned it on -- an admin event on a server nobody restarts, say -- so everything expires.
EffectConfig.MaxSeconds = 60 * 60 * 12

EffectConfig.Kinds = {
	-- The authored chip, and the one effect that is about WHO is here rather than what an admin did.
	{ id = "friendBoost", icon = "rbxassetid://76694897217391", title = "Friend Boost" },
	{ id = "doubleVolts", icon = IconConfig.VOLTS, title = "Double Volts" },
	{ id = "doubleXp", icon = IconConfig.STAR, title = "Double XP" },
	-- Admin events. Timed, so they read as a countdown rather than a multiplier.
	{ id = "disco", icon = IconConfig.HOURGLASS, title = "Disco Party" },
} :: { Kind }

local index: { [string]: Kind } = {}
for _, kind in EffectConfig.Kinds do
	index[kind.id] = kind
end

function EffectConfig.get(id: string): Kind?
	return index[id]
end

return EffectConfig
