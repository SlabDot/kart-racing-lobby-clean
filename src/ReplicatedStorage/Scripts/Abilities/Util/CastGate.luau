--!strict
--@title: Abilities.Util.CastGate
--[[@description:
	The environment half of the cast gate — zone, parked grid, post-race lock, garage — asked from
	either side. The server still owns the verdict; the client asks the same question so a press it
	is going to refuse anyway is answered here instead of a round trip later.
]]

local MatchLayer = require(script.Parent.Parent.Parent:WaitForChild("MatchLayer"))
local Zones = require(script.Parent.Parent.Parent:WaitForChild("Zones"))
local KartHealthConfig = require(script.Parent.Parent.Parent.Parent:WaitForChild("Config"):WaitForChild("KartHealthConfig"))

local CastGate = {}

-- Same strings AbilityService.refuse uses, so a locally-answered press and a server-refused one are
-- named identically in logs and in NoticeConfig.Reason.Ability.
function CastGate.blocked(player: Player, kart: Instance?): string?
	local matchId = player:GetAttribute(MatchLayer.KART_ATTR)
	local inMatch = MatchLayer.isMatch(matchId :: any)
	if player:GetAttribute(Zones.TRAINING_ATTR) ~= true and not inMatch then
		return "not-racing"
	end
	if inMatch and player:GetAttribute("AbilitiesLocked") == matchId then
		return "race-over"
	end
	if player:GetAttribute(Zones.GARAGE_ATTR) == true then
		return "in-garage"
	end
	-- Deliberately NOT self-healing the way the server's copy does: a kart stuck Parked mid-race is
	-- the server's to unlock, and answering the press here would only hide it.
	if kart and kart:GetAttribute("Parked") == true then
		return "parked"
	end
	if kart and KartHealthConfig.wreckCastBlocked(kart, workspace:GetServerTimeNow()) then
		return "wrecked"
	end
	return nil
end

return CastGate
