--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: AbilitySlotConfig
--[[@description:
	Single source of truth for the ability-loadout SLOT COUNT and its per-slot
	keybinds/labels. Historically the loadout was a hard 3 slots (Q/E/R) baked
	into AbilityClient, AbilityHUD and the DataTemplate; this module lets that
	count grow past 3 (admin-abuse ">3 abilities" command) without duplicating
	the key list in three places.

	DEFAULT_SLOTS is the normal loadout width every profile starts at. MAX_SLOTS
	is the hard ceiling the admin can widen a target to — it equals #KEYS, since a
	slot with no key is unusable. KEYS[i]/LABELS[i] give slot i its bind + badge
	text; both arrays are index-aligned and must stay the same length.

	The keys after Q/E/R are picked to sit near WASD and not collide with drive
	(W/A/S/D), drift (LeftShift) or the charged modifier (LeftAlt): F, C, V, G,
	B, T, Y, H. Order matters — slot N uses KEYS[N], so never reorder, only
	append, or existing players' muscle memory shifts.
]]

local AbilitySlotConfig = {}

AbilitySlotConfig.DEFAULT_SLOTS = 3

-- Index-aligned bind + badge text. Append-only; slot i is KEYS[i]/LABELS[i].
AbilitySlotConfig.KEYS: { Enum.KeyCode } = {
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

AbilitySlotConfig.LABELS: { string } = {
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
