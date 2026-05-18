-- SoundDefs: the only file you need to edit to swap, add, or tune a sound.
-- Audio is temporarily disabled — every caller looks up sounds by name via
-- `Defs.music[name]` / `Defs.sfx[name]`, and they all early-return on nil,
-- so leaving these tables empty kills every sound request engine-wide
-- (SoundManager preload, CombatVfx hits, casts, etc.) with zero asset hits.
--
-- To re-enable, restore entries with valid public rbxassetids. Previous
-- (broken) ids are archived in docs/archive/SoundDefs_BrokenIds.lua so
-- you can see what was wired where.

return {
    music = {},
    sfx   = {},
}
