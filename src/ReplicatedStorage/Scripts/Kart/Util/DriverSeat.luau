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

-- The driver-pose offset this kart's animation pack asks for: SeatFix studs then SeatRot degrees,
-- in seat-local space. Shared because it must be baked into the seat weld SERVER-side -- a client
-- writing weld.C0 moves the rider on that screen only, so a locally-applied offset leaves every
-- other player watching a driver stood in the ground.
-- Pack resolution mirrors DriverAnimator: the kart's DriverAnims attribute, else its KartId.
local DEFAULT_PACK = "Kart4"

function DriverSeat.packOffset(kart: Model?): CFrame
	if not kart then
		return CFrame.identity
	end
	local root = game:GetService("ReplicatedStorage"):FindFirstChild("DriverAnimations")
	if not root then
		return CFrame.identity
	end
	local attr = kart:GetAttribute("DriverAnims")
	local kartId = kart:GetAttribute("KartId")
	local wanted = if typeof(attr) == "string" and #attr > 0
		then attr
		elseif typeof(kartId) == "string" then kartId
		else DEFAULT_PACK
	local pack = root:FindFirstChild(wanted) or root:FindFirstChild(DEFAULT_PACK)
	if not pack then
		return CFrame.identity
	end
	local fix = pack:GetAttribute("SeatFix")
	local rot = pack:GetAttribute("SeatRot")
	local out = if typeof(fix) == "Vector3" then CFrame.new(fix) else CFrame.identity
	if typeof(rot) == "Vector3" then
		out *= CFrame.fromEulerAnglesYXZ(math.rad(rot.X), math.rad(rot.Y), math.rad(rot.Z))
	end
	return out
end

return DriverSeat
