--!strict
--@title: Config
--[[
	Server-side KartService tuning knobs. Pruned for the network-ownership
	sync model — most netcode constants from the old server-sim build are
	no longer relevant (input buffer, snapshot cadence, inactivity latch).
]]

local Config = {
	-- Rate limits (Hz per player, drops above these).
	COIN_RATE = 5,
	UNSTUCK_RATE = 2,

	-- Unstuck feature.
	UNSTUCK_COOLDOWN_SECONDS = 8,

	-- Workspace folder name for spawn pads.
	SPAWNS_FOLDER_NAME = "KartSpawns",
}

return table.freeze(Config)
