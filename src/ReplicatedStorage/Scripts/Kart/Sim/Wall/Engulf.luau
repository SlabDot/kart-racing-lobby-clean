--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: Engulf
--[[@description:
	Fully-inside-geometry test. Both depenetration probes need a face to push off:
	rays and shapecasts alike never report the part they START inside, so a kart whose
	CENTRE is buried in a solid (teleport, a moving part closing over it, a deep tunnel)
	reads as perfectly clear and stays stuck. liftOut returns how far UP the kart must
	travel to clear the part it is buried in -- up is the one escape direction that needs
	no contact normal.
]]

local CollectionService = game:GetService("CollectionService")

local WallClassify = require(script.Parent.WallClassify)

local Engulf = {}

-- Candidate query box around the chassis centre. Small: a part only qualifies if it
-- swallows the centre itself, never one merely leaning on the kart (that is the
-- depenetration probes' job, and they push horizontally where it looks right).
local PROBE_BOX = Vector3.one * 0.2
local CLEAR_SKIN = 0.5

local function extentAlong(cf: CFrame, size: Vector3, axis: Vector3): number
	local half = size / 2
	return math.abs(cf.RightVector:Dot(axis)) * half.X
		+ math.abs(cf.UpVector:Dot(axis)) * half.Y
		+ math.abs(cf.LookVector:Dot(axis)) * half.Z
end

-- Block parts ONLY, same reason WallProbe.probeShape restricts itself: `part.Size` IS the
-- geometry for a block, but merely a bounding box for a mesh/union/wedge. A track mesh's box
-- swallows the open air the kart legitimately falls through, and a false positive here floats
-- the kart (it forces the air branch every tick) -- far worse than the stuck case this fixes.
local function centreInside(part: BasePart, centre: Vector3): boolean
	if not (part:IsA("Part") and part.Shape == Enum.PartType.Block) then
		return false
	end
	local p = part.CFrame:PointToObjectSpace(centre)
	local half = part.Size / 2
	return math.abs(p.X) <= half.X and math.abs(p.Y) <= half.Y and math.abs(p.Z) <= half.Z
end

-- Upward distance that would put the kart's underside above whatever it is buried in,
-- plus the part responsible (deepest wins). nil when the centre is in open air.
function Engulf.liftOut(centre: Vector3, halfHeight: number, overlapParams: OverlapParams): (number?, BasePart?)
	local best = 0
	local bestPart: BasePart? = nil
	for _, part in workspace:GetPartBoundsInBox(CFrame.new(centre), PROBE_BOX, overlapParams) do
		-- Solids only. A non-collidable volume (trigger/zone) is safe to sit inside -- the
		-- sweep ignores it from within too -- and ejecting out of one would fire every tick
		-- a kart drove through a region marker.
		if not part.CanCollide or CollectionService:HasTag(part, WallClassify.KART_PROBE_TAG) then
			continue
		end
		if not centreInside(part, centre) then
			continue
		end
		local topY = part.Position.Y + extentAlong(part.CFrame, part.Size, Vector3.yAxis)
		local lift = topY + halfHeight + CLEAR_SKIN - centre.Y
		if lift > best then
			best = lift
			bestPart = part
		end
	end
	if bestPart == nil then
		return nil, nil
	end
	return best, bestPart
end

return Engulf
