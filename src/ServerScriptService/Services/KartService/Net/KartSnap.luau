--!strict
--@title: KartSnap
--@description: Tells everyone the server just moved a kart, so the driver resets to the new spot and
-- spectators jump there instead of sliding.

local KartSnap = {}

function KartSnap.publish(model: Model, position: Vector3, yaw: number, velocity: Vector3?)
	model:SetAttribute("SnapPosition", position)
	model:SetAttribute("SnapYaw", yaw)
	model:SetAttribute("SnapVelocity", velocity or Vector3.zero)
	model:SetAttribute("SnapTimestamp", workspace:GetServerTimeNow())
	-- The driver only reloads the Snap values when this changes, so it has to go last.
	model:SetAttribute("UnstuckTick", (tonumber(model:GetAttribute("UnstuckTick")) or 0) + 1)
end

return KartSnap
