--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: Config
--[[
	Server-side KartService tuning knobs.
]]

local Config = {
	-- Rate limits (Hz per player, drops above these).
	COIN_RATE = 5,
	UNSTUCK_RATE = 2,
	EQUIP_RATE = 2,  -- KartEquipRequest cap, prevents spam-respawn

	-- Unstuck feature.
	UNSTUCK_COOLDOWN_SECONDS = 8,

	-- Fall-out recovery. Karts are anchored on Body, so FallenPartsDestroyHeight
	-- never auto-removes them — the watchdog respawns a kart whose Y drops below
	-- (FallenPartsDestroyHeight + this margin). The margin must be large enough
	-- to catch a fast fall a check-or-two BEFORE the welded driver character
	-- reaches the destroy height (else the character is gone when we try to
	-- re-mount it). Raise if karts still vanish into the void; lower only if your
	-- track legitimately has playable areas this far below the destroy height.
	FALL_RESCUE_MARGIN_STUDS = 150,

	-- Workspace folder name for spawn pads.
	SPAWNS_FOLDER_NAME = "KartSpawns",

	-- Round-based play: when false, the server does NOT auto-spawn a kart on
	-- CharacterAdded. Players stay on-foot in the lobby and RoundService becomes
	-- the sole owner of spawning (KartService:SpawnFor at race start, DespawnAll
	-- at race end). Set true to restore lobby free-roam karts.
	-- TEMPORARILY TRUE: round system is disabled (see IgnoreLoader on the
	-- Round/Map services + round controllers). Set back to false when re-enabling.
	AUTO_SPAWN_ON_CHARACTER = true,

	-- Server-side admin chat commands (/equipkart, /respawnkart, /grantkart,
	-- /listkarts). Gated by Studio / hardcoded ADMIN_USER_IDS / game creator
	-- inside AdminCommands itself. Set false to disable wiring entirely.
	ADMIN_COMMANDS_ENABLED = true,
}

return table.freeze(Config)
