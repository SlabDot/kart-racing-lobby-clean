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

return {
	"Level",
	"Wins",
	{ key = "Coins", display = "Volts" },
} :: { Entry }
