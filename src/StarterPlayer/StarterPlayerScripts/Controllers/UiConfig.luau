--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: UiConfig
--[[@description:
	One switchboard for the optional client UI. Each flag turns a menu/overlay ON or OFF
	in ONE place — flip a flag and the controller hides its opener + skips its keybind/build.
	The core race HUDs (RaceHUD, KartHUD speedo, AbilityHUD, MobileHud, Scoreboard, Voting,
	RaceFlow, RaceResults, AnnounceBanner, WrongWay) are always on and not listed here.

	To re-enable something later: set its flag to true (no other change needed).
]]

return {
	-- Player menus
	CarSelector = true, -- kart select (Tab) — the kept menu
	-- (Shop/AbilityShop/Quests/TeamSwitch/KartSwitch were deleted — re-add a flag here
	--  if you ever rebuild one.)

	-- Single debug overlay (DebugHUD); KartDebug is retired. Off by default.
	Debug = false,
}
