--!strict

--@title: Leaderstats
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Top-level DataTemplate fields to mirror into the leaderstats Folder, in
	display order. Value type (Number/String/Bool Value) inferred from the
	initial value in DataTemplate. An entry is either a plain key string or
	{ key, display } when the board should show a different name than the data
	key (e.g. the Coins field is branded "Volts" in game).
]]

export type Entry = string | { key: string, display: string }

-- Volts ONLY. This list is the Roblox player list, and that board is meant to read as one number.
-- Level and WinStreak still reach every client — as player ATTRIBUTES (DataService.PUBLIC_ATTRS) —
-- so the overhead plate, queue cards and boards keep working with no column of their own.
return {
	{ key = "Coins", display = "Volts" },
} :: { Entry }
