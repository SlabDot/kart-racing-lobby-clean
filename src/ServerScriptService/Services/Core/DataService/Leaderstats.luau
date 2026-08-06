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

-- EMPTY, and it has to stay that way. The Roblox player list is off for the session
-- (LeaderboardController), but a leaderstats folder holding exactly ONE stat is also rendered by the
-- engine as CoreGui.RobloxGui.TopRightContainer.OneStatFrame — a bare number in the topbar that no
-- CoreGuiType flag hides and that sat on top of our own chrome. The wallet on screen is the authored
-- Volts pill (CurrencyHudController), and every other public field reaches clients as a player
-- ATTRIBUTE (DataService.PUBLIC_ATTRS). Adding a row here puts that topbar text back.
return {} :: { Entry }
