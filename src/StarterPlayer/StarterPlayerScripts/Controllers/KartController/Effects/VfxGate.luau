--!strict
--@title: VfxGate
--[[@description:
	Single authority every kart cosmetic-VFX driver (KartFX, NitroFlames, CollisionFX)
	consults before emitting. A kart's effects must NOT play for a viewer in a different match layer,
	or other matches' nitro trails / drift smoke / tire dust leak across the shared map. Each driver
	runs per-frame for remote karts too, so disabling emitters from LayerVisibilityController alone
	loses the race — the driver re-enables them next frame. So the drivers gate themselves here.

	Pure rule (no stored state) so it can't drift out of sync with LayerVisibilityController, which
	gates the same `MatchLayer.perceives` test for transparency/nametags. The local player's own kart
	is always allowed.

	Second rule, same shape: the player's rival-effects setting (PerfMode). "off" suppresses every kart
	but your own — the mobile default, and the cheapest single win on the client.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MatchLayer = Import("Scripts/MatchLayer")
local PerfMode = Import("PerfMode")

local VfxGate = {}

local OWNER_ATTR = "OwnerUserId"

-- True when this kart's cosmetic VFX must be suppressed for the local viewer (it's in a match layer
-- we're not viewing). Own kart is never suppressed.
function VfxGate.suppressed(kartModel: Model): boolean
	local lp = Players.LocalPlayer
	if not lp then
		return false
	end
	local owner = kartModel:GetAttribute(OWNER_ATTR)
	if owner == lp.UserId then
		return false
	end
	-- RemoteKartView also skips ATTACHING the drivers under this setting, which is where the real
	-- saving is; this is the net for whatever is already attached when the setting changes mid-race,
	-- and for the own-kart-only paths that never went through the LOD. A kart being SPECTATED is
	-- exempt: it is the only thing on screen, so stripping it leaves the viewer watching nothing.
	if PerfMode.rivalFx() == "off" and MatchLayer.spectatedOwner(lp) ~= owner then
		return true
	end
	return not MatchLayer.perceives(MatchLayer.kartLayer(kartModel), MatchLayer.perceivedLayer(lp))
end

return VfxGate
