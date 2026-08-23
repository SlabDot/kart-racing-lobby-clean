--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: Predicted
--[[@description:
	ONE SWITCH for "answer the player's input locally instead of waiting for the server to agree".

	Everything behind it is feel, never authority: the server still validates every cast, still owns
	the start-line lock, still decides who was hit. Turning it off costs a round trip on each of those
	beats and changes no outcome — which is the point, because a ranked ladder is where you want the
	honest wait and a 300ms player in a casual lobby is not.

	Off: workspace.Kart_ClientPredict = false. Unset reads as ON.

	Gates:
	  AbilityPredict     the caster's own sound / VFX / camera / card / Apply, on the keypress
	  CountdownController the start-line release, on the shared-clock GO rather than on the remote
]]

local LiveAttr = require(script.Parent:WaitForChild("LiveAttr"))

local Predicted = {}

local ATTR = "Kart_ClientPredict"

function Predicted.enabled(): boolean
	return LiveAttr.bool(ATTR, true)
end

return Predicted
