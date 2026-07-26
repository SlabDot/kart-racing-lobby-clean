--!strict
--@title: DriverSeat
--[[@description:
	Where a kart seats its driver. The authored marker is a `SeatAnchor` Attachment on the Body; the
	Seat part is the fallback, and stays the physical weld target either way. Shared so the server
	mount and the garage podium resolve the same pose.
]]

local DriverSeat = {}

DriverSeat.AnchorName = "SeatAnchor"

function DriverSeat.part(kart: Model): BasePart?
	return kart:FindFirstChildWhichIsA("Seat", true)
end

-- Ignored when it sits nowhere near the kart: Kart1 shipped a SeatAnchor ~800 studs away, and
-- seating a driver in the sky is worse than quietly falling back to the Seat part.
function DriverSeat.anchor(kart: Model): Attachment?
	local found = kart:FindFirstChild(DriverSeat.AnchorName, true)
	if not (found and found:IsA("Attachment")) then
		return nil
	end
	local att = found :: Attachment
	local _, size = kart:GetBoundingBox()
	local reach = math.max(size.X, size.Y, size.Z)
	if (att.WorldPosition - kart:GetPivot().Position).Magnitude > reach then
		warn(`[DriverSeat] {kart.Name} SeatAnchor is off the kart; using the Seat part`)
		return nil
	end
	return att
end

-- The instance that DEFINES the sit pose, so a caller tracking a moving kart can re-read it each
-- frame rather than caching a stale CFrame.
function DriverSeat.marker(kart: Model): Instance?
	return DriverSeat.anchor(kart) or DriverSeat.part(kart)
end

function DriverSeat.poseOf(marker: Instance?): CFrame?
	if not marker then
		return nil
	end
	if marker:IsA("Attachment") then
		return marker.WorldCFrame
	end
	if marker:IsA("BasePart") then
		return marker.CFrame
	end
	return nil
end

function DriverSeat.cframe(kart: Model): CFrame?
	return DriverSeat.poseOf(DriverSeat.marker(kart))
end

return DriverSeat
