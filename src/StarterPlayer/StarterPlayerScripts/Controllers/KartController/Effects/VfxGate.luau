--!strict
--@title: VfxGate
--[[@description:
	Single authority every kart cosmetic-VFX driver (KartFX, DriftSparks, NitroFlames, CollisionFX)
	consults before emitting. A kart's effects must NOT play for a viewer in a different match layer,
	or other matches' nitro trails / drift smoke / tire dust leak across the shared map. Each driver
	runs per-frame for remote karts too, so disabling emitters from LayerVisibilityController alone
	loses the race — the driver re-enables them next frame. So the drivers gate themselves here.

	Pure rule (no stored state) so it can't drift out of sync with LayerVisibilityController, which
	gates the same `MatchLayer.shares` test for transparency/nametags. The local player's own kart is
	always allowed.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MatchLayer = Import("Scripts/MatchLayer")

local VfxGate = {}

local OWNER_ATTR = "OwnerUserId"

-- True when this kart's cosmetic VFX must be suppressed for the local viewer (it's in a match layer
-- we're not viewing). Own kart is never suppressed.
function VfxGate.suppressed(kartModel: Model): boolean
	local lp = Players.LocalPlayer
	if not lp then
		return false
	end
	if kartModel:GetAttribute(OWNER_ATTR) == lp.UserId then
		return false
	end
	return not MatchLayer.shares(MatchLayer.kartLayer(kartModel), MatchLayer.viewLayer(lp))
end

return VfxGate
