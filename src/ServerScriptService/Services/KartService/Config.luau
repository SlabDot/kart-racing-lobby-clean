--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: Config
--[[
	Server-side KartService tuning knobs.
]]

local RunService = game:GetService("RunService")

local Config = {
	-- Rate limits (Hz per player, drops above these).
	COIN_RATE = 5,
	UNSTUCK_RATE = 2,
	EQUIP_RATE = 2,  -- KartEquipRequest cap, prevents spam-respawn

	-- Teams a client may pick through KartSetTeam; anything else is ignored.
	LEGAL_TEAMS = table.freeze({ Red = true, Blue = true, FFA = true } :: { [string]: true }),

	-- The debug coin remote only works in Studio.
	DEBUG_COIN_REMOTE_ENABLED = RunService:IsStudio(),

	-- Unstuck feature.
	UNSTUCK_COOLDOWN_SECONDS = 8,

	-- Fall watchdog respawns a kart whose Y drops below (FallenPartsDestroyHeight
	-- + this margin). Must be large enough to catch a fast fall BEFORE the welded
	-- driver character reaches the destroy height, else there's no character to
	-- re-mount.
	FALL_RESCUE_MARGIN_STUDS = 150,

	-- When false, no auto-spawn on CharacterAdded; RoundService owns spawning
	-- (lobby stays on-foot, karts spawn at race start on the map's pads). True
	-- restores lobby free-roam karts. False now that the round system is live.
	AUTO_SPAWN_ON_CHARACTER = false,

	-- Server-side admin chat commands (gated inside AdminCommands). False to
	-- disable wiring entirely.
	ADMIN_COMMANDS_ENABLED = true,
}

return table.freeze(Config)
