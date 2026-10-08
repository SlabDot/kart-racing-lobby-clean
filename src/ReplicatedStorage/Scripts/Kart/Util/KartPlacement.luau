--!strict
--@title: KartPlacement
--[[@description:
	Where a kart actually is, and whether its Body is allowed to answer that.

	A kart whose rider is DRAWN (PlayerRider) is parked 150k studs out the instant it spawns, Body and
	all -- the server stopped moving it once its driver stopped being a welded character. So
	`Body.Position` is the parking lot, not the track, and every reader that used it as "where the kart
	is" broke at once: streaming focus, the local integrator's seed, the lap seam, the camera. Ask here
	instead of reading Body.

	Pure helper: no Init/Start, required on demand.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local MatchLayer = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("MatchLayer"))

local KartPlacement = {}

local RIDER_ATTR = "RiderAvatar"
KartPlacement.RIDER_ATTR = RIDER_ATTR

-- Folder in each PlayerGui that DummyRider fills with only the bodies that client can see.
KartPlacement.RIDER_RIGS = "_RiderRigs"

--- Client: the published body named by a kart's RiderAvatar, or nil until the server has sent it.
function KartPlacement.riderTemplate(name: string): Model?
	local gui = Players.LocalPlayer and Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	local box = gui and gui:FindFirstChild(KartPlacement.RIDER_RIGS)
	local rig = box and box:FindFirstChild(name)
	return if rig and rig:IsA("Model") then rig else nil
end

--- Is this kart's driver drawn by every client rather than welded in? The same attribute
--- PlayerRider.seat stamps, read off the kart so a mixed grid answers per kart.
function KartPlacement.isDrawn(kart: Instance?): boolean
	if not kart then
		return false
	end
	local avatar = kart:GetAttribute(RIDER_ATTR)
	return typeof(avatar) == "string" and #avatar > 0
end

--- Mirrors PlayerRider.park's own condition: drawn AND on a match layer. A free-roam or training kart
--- is seen by distance and is never parked, so its Body is honest.
---
--- SERVER-SIDE TRUTH ONLY. The park is a server PivotTo; every client then draws the kart at its real
--- pose by writing Body.CFrame each frame (OwnKartView / RemoteKartView), so on a client the Body is
--- exactly where the kart appears -- which is why `Karts.getBody` reads it directly there. Answering
--- true on the client would take a correct answer away from every local caller.
function KartPlacement.isParked(kart: Instance?): boolean
	if not RunService:IsServer() or not KartPlacement.isDrawn(kart) then
		return false
	end
	return MatchLayer.isMatch(MatchLayer.kartLayer(kart :: Instance))
end

--- The kart's Body, but ONLY when it is standing where the kart is. nil for a parked kart, so a caller
--- that would have fallen back to it gets no answer instead of a wrong one -- which is the honest
--- result: the next pose packet has a real position.
function KartPlacement.bodyOf(kart: Instance?): BasePart?
	if not kart or KartPlacement.isParked(kart) then
		return nil
	end
	local body = kart:FindFirstChild("Body")
	return if body and body:IsA("BasePart") then body :: BasePart else nil
end

--- Best position available from the KART ITSELF, for callers with no access to the sim state (the
--- client, or a server path that runs before the registry answers). SnapPosition is the server's own
--- last authoritative write and PoseOrigin is the spawn point; both are stamped before the kart is
--- parented, so they are there from the first frame the kart exists.
function KartPlacement.position(kart: Instance?): Vector3?
	if not kart then
		return nil
	end
	local snap = kart:GetAttribute("SnapPosition")
	if typeof(snap) == "Vector3" then
		return snap
	end
	local origin = kart:GetAttribute("PoseOrigin")
	if typeof(origin) == "Vector3" then
		return origin
	end
	local body = KartPlacement.bodyOf(kart)
	return if body then body.Position else nil
end

--- Where this player's match STARTS: the grid centre Match stamps when the arena is ready, cleared on
--- the way back to the lobby. The right fallback for "we need a position and the player has none" --
--- which is now the ordinary case, not an edge one: a racer whose rider is drawn has no character to
--- ask, and their kart is parked. The alternative on those paths was the world origin, ~100k studs
--- from any arena, which reads to the player as being dropped into the void.
function KartPlacement.matchStart(player: Player): Vector3?
	local grid = player:GetAttribute("MatchGridPos")
	return if typeof(grid) == "Vector3" then grid else nil
end

return KartPlacement
