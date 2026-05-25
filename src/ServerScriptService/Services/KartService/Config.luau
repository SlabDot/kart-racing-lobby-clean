--!strict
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

	-- Workspace folder name for spawn pads.
	SPAWNS_FOLDER_NAME = "KartSpawns",

	-- Server-side admin chat commands (/equipkart, /respawnkart, /grantkart,
	-- /listkarts). Gated by Studio / hardcoded ADMIN_USER_IDS / game creator
	-- inside AdminCommands itself. Set false to disable wiring entirely.
	ADMIN_COMMANDS_ENABLED = true,
}

return table.freeze(Config)
