--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AbilitySlotConfig
-- Single source of truth for the ability-loadout slot count. The per-slot KEYS/LABELS used to live
-- here too; they are now KeybindConfig's "abilityN" actions, so slots are rebindable and share one
-- conflict check with movement. This module stays dependency-free -- the server requires it.

local AbilitySlotConfig = {}

AbilitySlotConfig.DEFAULT_SLOTS = 3

-- Hard ceiling on slots. KeybindConfig asserts it has a default key for each one.
AbilitySlotConfig.MAX_SLOTS = 11

-- Clamp an arbitrary (admin-supplied) slot count into [DEFAULT_SLOTS, MAX_SLOTS].
-- Used by the server before widening EquippedAbilities and by clients before
-- building that many cards/binds, so a spoofed/huge N can never overflow the slot list.
function AbilitySlotConfig.clampCount(n: any): number
	if type(n) ~= "number" then
		return AbilitySlotConfig.DEFAULT_SLOTS
	end
	return math.clamp(math.floor(n), AbilitySlotConfig.DEFAULT_SLOTS, AbilitySlotConfig.MAX_SLOTS)
end

return AbilitySlotConfig
