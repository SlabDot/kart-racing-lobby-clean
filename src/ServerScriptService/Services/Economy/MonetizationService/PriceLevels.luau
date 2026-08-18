--!strict

--@title: PriceLevels
--[[@description:
	Each player's regional price multiplier. Roblox's Managed Pricing charges a player their region's
	price, not the dashboard's, so a shop quoting the dashboard number quotes one the prompt won't
	honour. GetUsersPriceLevelsAsync answers in thousandths -- 1000 is the dashboard price, 500 is half.

	Read at join and dropped on leave: Roblox asks that a level is never carried across sessions.
	Owned by Storefront, which scales every Robux number it publishes through `scale`.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")

local PriceLevels = {}

-- What a player pays the dashboard price at. Also the answer for anyone whose level hasn't landed (or
-- whose fetch failed), so an unknown region quotes the base price rather than nothing.
local BASE = 1000

local levels: { [Player]: number } = {}
local changed: ((Player) -> ())? = nil

-- Absent on older engine builds, so this is a capability check rather than a call: without it every
-- player simply stays at BASE and the shop behaves exactly as it did before regional pricing.
local supported = typeof((MarketplaceService :: any).GetUsersPriceLevelsAsync) == "function"

local function fetch(player: Player)
	if not supported then
		return
	end
	local ok, result = pcall(function()
		return (MarketplaceService :: any):GetUsersPriceLevelsAsync({ player.UserId })
	end)
	if not ok then
		warn(`[PriceLevels] {player.Name}: {result}`)
		return
	end
	for _, info in result do
		if tonumber(info.UserId) == player.UserId then
			local level = tonumber(info.PriceLevel)
			-- A zero or negative level would price the whole catalogue at nothing.
			if level and level > 0 and levels[player] ~= level then
				levels[player] = level
				if changed then
					changed(player)
				end
			end
			return
		end
	end
end

function PriceLevels.levelOf(player: Player): number
	return levels[player] or BASE
end

-- The price this player is actually charged. A 0 is left alone: it means "not on sale" everywhere else
-- in the storefront, and rounding it up to 1 would put a buy button on something that has no product.
function PriceLevels.scale(price: number, level: number): number
	if price <= 0 or level == BASE then
		return price
	end
	return math.max(1, math.round(price * level / BASE))
end

-- `onChanged` fires when a level lands after the player already has a payload, which is the common
-- case: the fetch is a web call and the client asks for its storefront the moment it boots.
function PriceLevels.Start(onChanged: (Player) -> ())
	changed = onChanged
	Players.PlayerRemoving:Connect(function(player)
		levels[player] = nil
	end)
	Players.PlayerAdded:Connect(function(player)
		task.spawn(fetch, player)
	end)
	for _, player in Players:GetPlayers() do
		task.spawn(fetch, player)
	end
end

return PriceLevels
