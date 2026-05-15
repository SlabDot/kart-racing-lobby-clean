--[[
	Trait definitions — breakpoints and accent colors.

	`tiers` is the ascending list of unique-champion counts needed to reach
	each tier. Reaching `tiers[i]` is "tier i". A trait with count > 0 but
	below `tiers[1]` is tier 0 (inactive, shown dimmed).

	Tier 1 = bronze, 2 = silver, 3 = gold, 4 = chromatic. Colors are looked
	up in `TierColors` so reskins live in one place.

	Used by:
	  - UI/Traits.lua          (left rail rendering)
	  - (future) Combat sim    (apply trait bonuses at start of combat)
--]]

local TierColors = {
	[0] = Color3.fromRGB(120, 130, 150),    -- inactive
	[1] = Color3.fromRGB(184, 115,  51),    -- bronze
	[2] = Color3.fromRGB(192, 192, 200),    -- silver
	[3] = Color3.fromRGB(255, 196,  64),    -- gold
	[4] = Color3.fromRGB(220, 130, 240),    -- chromatic
}

local Definitions = {
	Vanguard = { tiers = { 2, 4, 6 }, color = Color3.fromRGB(180, 200, 220) },
	Ranger   = { tiers = { 2, 4 },    color = Color3.fromRGB(140, 220, 140) },
	Mage     = { tiers = { 3, 6 },    color = Color3.fromRGB(180, 140, 240) },
	Order    = { tiers = { 3, 5 },    color = Color3.fromRGB(255, 220, 120) },
	Noble    = { tiers = { 2, 4, 6 }, color = Color3.fromRGB(240, 200, 160) },
	Wild     = { tiers = { 2, 4 },    color = Color3.fromRGB(120, 200, 160) },
}

local Traits = {}
Traits.TierColors = TierColors
Traits.Definitions = Definitions

function Traits.Get(name)
	return Definitions[name]
end

-- Returns the highest tier index a count satisfies (0 = inactive but seen).
-- Also returns the next breakpoint (nil if maxed) for "1/2"-style display.
function Traits.TierFor(name, count)
	local def = Definitions[name]
	if not def or count <= 0 then return 0, nil end
	local tier = 0
	for i, threshold in ipairs(def.tiers) do
		if count >= threshold then
			tier = i
		else
			return tier, threshold
		end
	end
	return tier, nil
end

return Traits
