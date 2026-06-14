--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AbilitySlotConfig
-- Single source of truth for the ability-loadout slot count and per-slot keybinds/labels.
-- Binds after Q/E/R avoid drive (WASD), drift (LeftShift) and the charged modifier (LeftAlt).

local AbilitySlotConfig = {}

AbilitySlotConfig.DEFAULT_SLOTS = 3

-- Index-aligned bind + badge text. Append-only; slot i is KEYS[i]/LABELS[i].
AbilitySlotConfig.KEYS = {
	Enum.KeyCode.Q,
	Enum.KeyCode.E,
	Enum.KeyCode.R,
	Enum.KeyCode.F,
	Enum.KeyCode.C,
	Enum.KeyCode.V,
	Enum.KeyCode.G,
	Enum.KeyCode.B,
	Enum.KeyCode.T,
	Enum.KeyCode.Y,
	Enum.KeyCode.H,
}

AbilitySlotConfig.LABELS = {
	"Q", "E", "R", "F", "C", "V", "G", "B", "T", "Y", "H",
}

-- Hard ceiling = number of distinct binds we have. Past this a slot has no key.
AbilitySlotConfig.MAX_SLOTS = #AbilitySlotConfig.KEYS

-- Clamp an arbitrary (admin-supplied) slot count into [DEFAULT_SLOTS, MAX_SLOTS].
-- Used by the server before widening EquippedAbilities and by clients before
-- building that many cards/binds, so a spoofed/huge N can never overflow KEYS.
function AbilitySlotConfig.clampCount(n: any): number
	if type(n) ~= "number" then
		return AbilitySlotConfig.DEFAULT_SLOTS
	end
	return math.clamp(math.floor(n), AbilitySlotConfig.DEFAULT_SLOTS, AbilitySlotConfig.MAX_SLOTS)
end

return AbilitySlotConfig
