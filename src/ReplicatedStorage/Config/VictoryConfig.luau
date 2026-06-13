--!strict
--@title: VictoryConfig
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Registry of victory celebrations played during the winner showcase. One entry per
	celebration id; the server tags each winner with an id (see RoundService
	DEFAULT_CELEBRATION) and the client VictorySequence plays it.

	Each entry:
	  anim      — name of an Animation instance under ReplicatedStorage.VictoryAnimations
	              (editable in Studio; swap the AnimationId there, no code change).
	  vfx       — key into VictoryVfx (the cosmetic burst spawned on the winner kart).
	  placement — "seat" = driver stays welded in the kart (only mode supported today;
	              "beside" reserved for a future standing emote).

	Adding a celebration = one row here + (optionally) a new Animation instance + a new
	VictoryVfx builder. Random / per-player selection can layer on top later.
]]

local VictoryConfig = {}

VictoryConfig.Default = "cheer"

VictoryConfig.Celebrations = {
	cheer = { anim = "Cheer", vfx = "confetti", placement = "seat" },
}

-- Resolve an id to its entry, falling back to the default. Always returns a table.
function VictoryConfig.Get(id: string?)
	local entry = id and VictoryConfig.Celebrations[id]
	return entry or VictoryConfig.Celebrations[VictoryConfig.Default]
end

return VictoryConfig
