-- SoundDefs: the only file you need to edit to swap, add, or tune a sound.
-- To replace a sound: find its name, paste a new rbxassetid number.
-- All sounds must be Public on Roblox (Toolbox → Audio → right-click → Copy Asset ID).

return {

    -- ── Music (looped) ────────────────────────────────────────────────────────
    music = {
        planning = { id = "rbxassetid://86865613474904",  vol = 0.32 },
        combat   = { id = "rbxassetid://114477806463649", vol = 0.45 },
        carousel = { id = "rbxassetid://111941701609029", vol = 0.28 },
        spacegod = { id = "rbxassetid://102101370136541", vol = 0.50 },
    },

    -- ── SFX ───────────────────────────────────────────────────────────────────
    sfx = {
        -- Shop / UI
        buy        = { id = "rbxassetid://112389380318497", vol = 0.70 },
        sell       = { id = "rbxassetid://71189210895658",  vol = 0.60 },
        refresh    = { id = "rbxassetid://120303101533416", vol = 0.55 },
        levelup    = { id = "rbxassetid://129690345258613", vol = 0.80 },
        lock       = { id = "rbxassetid://79690638154701",  vol = 0.40 },
        error      = { id = "rbxassetid://118336590404698", vol = 0.60 },

        -- Drag & drop
        pickup     = { id = "rbxassetid://86962675912427",  vol = 0.50 },
        place      = { id = "rbxassetid://105013608060817", vol = 0.45 },
        equip      = { id = "rbxassetid://137432449555091", vol = 0.60 },

        -- Picks / selections
        select     = { id = "rbxassetid://80268259281593",  vol = 0.75 },
        augment    = { id = "rbxassetid://115066201238877", vol = 0.80 },
        carousel   = { id = "rbxassetid://103443290817231", vol = 0.70 },
        boon       = { id = "rbxassetid://80268259281593",  vol = 0.90 },

        -- Round events
        roundstart = { id = "rbxassetid://82354205106327",  vol = 0.65 },
        win        = { id = "rbxassetid://89348877858316",  vol = 0.85 },
        loss       = { id = "rbxassetid://71497570480783",  vol = 0.75 },
        streak     = { id = "rbxassetid://70457418694641",  vol = 0.70 },
        matchwin   = { id = "rbxassetid://89348877858316",  vol = 1.00 },
        matchloss  = { id = "rbxassetid://110155231002706", vol = 0.85 },

        -- Combat — 3D-positioned, spawned from CombatVfx on the target/caster
        -- model. Volumes are intentionally low because lots of these fire at
        -- once during combat.
        -- TODO: swap these placeholder IDs (reused from UI sounds) for proper
        -- combat audio when assets are sourced.
        hit_physical = { id = "rbxassetid://105013608060817", vol = 0.25 },
        hit_magic    = { id = "rbxassetid://115066201238877", vol = 0.25 },
        cast         = { id = "rbxassetid://80268259281593",  vol = 0.45 },
        crit         = { id = "rbxassetid://129690345258613", vol = 0.50 },
        death        = { id = "rbxassetid://71189210895658",  vol = 0.40 },
    },
}
