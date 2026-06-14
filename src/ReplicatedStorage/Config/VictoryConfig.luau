--!strict
--@title: VictoryConfig
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Registry of victory celebrations for the winner showcase. The server tags each winner
	with a celebration id and the client VictorySequence plays it. Each entry:
	  anim      — Animation instance name under ReplicatedStorage.VictoryAnimations.
	  vfx       — key into VictoryVfx (cosmetic burst on the winner kart).
	  placement — "seat" = driver welded in the kart (only mode supported today).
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
