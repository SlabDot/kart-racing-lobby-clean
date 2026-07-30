--!strict
--@title: MatchModes
--[[@description:
	Single source of truth for the Play-menu matchmaking modes. Both the client Play menu
	(mode row) and the server MatchmakingService (queue sizes + team forming) read from here.
	A mode is NvN: `teamSize` players per team, `teamCount` teams; a match needs
	teamSize * teamCount players. Add a mode = add a row.

	The Play menu finds each mode's authored tile by name — `id` capitalised plus "Button"
	("1v1" -> 1v1Button, "ffa" -> FfaButton) — so a new row also needs a tile in
	StarterGui.ModalUI.GamemodeHolder or it is config-only and never shows.
]]

export type Mode = {
	id: string,
	label: string,
	teamSize: number,
	teamCount: number,
}

local MatchModes = {}

MatchModes.List = {
	{ id = "1v1", label = "1v1", teamSize = 1, teamCount = 2 },
	{ id = "2v2", label = "2v2", teamSize = 2, teamCount = 2 },
	{ id = "3v3", label = "3v3", teamSize = 3, teamCount = 2 },
	{ id = "4v4", label = "4v4", teamSize = 4, teamCount = 2 },
	{ id = "5v5", label = "5v5", teamSize = 5, teamCount = 2 },
	{ id = "ffa", label = "Free For All", teamSize = 1, teamCount = 4 },
} :: { Mode }

function MatchModes.byId(id: string): Mode?
	for _, m in MatchModes.List do
		if m.id == id then
			return m
		end
	end
	return nil
end

function MatchModes.needed(mode: Mode): number
	return mode.teamSize * mode.teamCount
end

return MatchModes
