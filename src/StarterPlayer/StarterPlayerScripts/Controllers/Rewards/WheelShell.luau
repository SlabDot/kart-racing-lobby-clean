--!nonstrict
--@title: WheelShell
--[[@description:
	The prize wheel itself — the lid that lifts off and blows away, and the bowl left behind.

	Both WheelBox models are built as mirrored pairs along their axle (two tyre rings, two inner discs,
	a hub between them), which is the whole reason the wheel can open at all: `build` reads that split
	off each part's local Z and everything after is a push along the axle. Only the LID half ever moves.
	The wheel lands flat on the ground with its axle standing up, so the other half is the bowl the
	prize climbs out of — it stays where it fell and fades where it sits, and a symmetric split would
	drive it through the floor.

	Nothing here knows about rewards or timing — the caller poses it.
]]

local WheelShell = {}

-- The shell is knocked well back on the clone. A camera child is lit by the sun but takes no shadow
-- from the world, so it renders at full daylight wherever the player is standing — and at Brightness 3
-- the Metal gold saturates into a flat sheet with no tread on it. This is presentation only; the model
-- in Workspace keeps its colours. THE knob for how bright the wheel reads: raise toward 1 to lighten.
local TINT = 0.4

-- The two parts the artist named on the Golden shell, and what they mean: `Seal` is the front cap a
-- tap is aimed at, `BackSeal` is the wall behind the cavity that stays put so the prize comes out of
-- something rather than out of nowhere. A shell with neither name falls back to geometry (frontmost
-- disc, and anything straddling the middle), which is how the unlabelled Standard wheel still opens.
local LID_NAME = "Seal"
local FLOOR_NAME = "BackSeal"
local LID_LEAD = 1.9 -- how much further than the rest of its half the lid travels
local SIDE_DEADZONE = 0.25 -- studs of local Z within which a part is the floor, not a half

local GAP = 0.5 -- widest seam, as a share of the wheel's radius
local TWIST = 0.5 -- radians the lid turns as it lifts, like a screw top coming off
local PUSH = 3.2 -- how far the lid's debris travels, in radii

export type Piece = {
	part: BasePart,
	offset: CFrame,
	z: number, -- local Z along the axle: which half, and how far out on it
	side: number, -- -1 / 0 (the floor) / +1
	lead: number, -- travel multiplier; 0 for the floor, LID_LEAD for the lid
	dir: Vector3,
	tumble: Vector3,
}

export type Shell = {
	model: Model,
	radius: number,
	pieces: { Piece },
}

local function clamp01(x: number): number
	return math.clamp(x, 0, 1)
end

local function easeOutQuad(u: number): number
	return 1 - (1 - u) ^ 2
end

-- `span` is the diameter the wheel should fill, in studs.
function WheelShell.build(template: Model, span: number, parent: Instance): Shell
	local model = template:Clone()
	local _, raw = model:GetBoundingBox()
	-- ScaleTo is ABSOLUTE against the model's authored size, and a template comes out of Studio wearing
	-- whatever scale the artist left on it (the wheels ship at 3.775). Multiply its own.
	local factor = span / math.max(raw.X, raw.Y)
	model:ScaleTo(model:GetScale() * factor)
	model.Parent = parent

	local origin = model:GetPivot()
	local pieces: { Piece } = {}
	for _, part in model:GetDescendants() do
		if not part:IsA("BasePart") then
			continue
		end
		local c = part.Color
		part.Color = Color3.new(c.R * TINT, c.G * TINT, c.B * TINT)
		local offset = origin:ToObjectSpace(part.CFrame)
		local z = offset.Position.Z
		local floor = part.Name == FLOOR_NAME or math.abs(z) < SIDE_DEADZONE
		table.insert(pieces, {
			part = part,
			offset = offset,
			z = z,
			side = if floor then 0 else math.sign(z),
			lead = if floor then 0 else 1,
			dir = Vector3.zero,
			tumble = Vector3.zero,
		})
	end

	local lid = nil
	for _, piece in pieces do
		if piece.part.Name == LID_NAME then
			lid = piece
			break
		end
		if piece.side > 0 and (lid == nil or piece.z > lid.z) then
			lid = piece
		end
	end
	if lid then
		lid.lead = LID_LEAD
	end

	-- Only the fan-out is arbitrary. Spread by INDEX rather than radially from the centre: the shell is
	-- a stack of concentric discs, so a radial push would barely move any of them.
	for i, piece in pieces do
		local a = (i / #pieces) * math.pi * 2
		piece.dir = Vector3.new(math.cos(a) * 0.4, math.sin(a) * 0.4, if piece.side == 0 then -0.5 else piece.side * 1.6)
		piece.tumble = Vector3.new(math.cos(a * 3), math.sin(a * 2), math.cos(a)) * 6
	end

	return { model = model, radius = math.max(raw.X, raw.Y) * factor * 0.5, pieces = pieces }
end

-- Shut (`crack` 0) through the lid lifted as far as it goes (1). Only the lid's half rises; the bowl
-- is sitting on the ground and has nowhere to go.
function WheelShell.pose(shell: Shell, cf: CFrame, crack: number)
	local gap = crack * shell.radius * GAP
	local twist = crack * TWIST
	for _, piece in shell.pieces do
		if piece.side > 0 then
			piece.part.CFrame = cf
				* CFrame.new(0, 0, gap * piece.lead)
				* CFrame.Angles(0, 0, twist * piece.lead)
				* piece.offset
		else
			piece.part.CFrame = cf * piece.offset
		end
	end
end

-- The lid coming off, `since` seconds after it blew, arcing under a world `gravity` so it has weight.
-- The bowl stays put and fades out from under the prize once the prize is clear of it.
function WheelShell.blow(shell: Shell, cf: CFrame, since: number, gravity: Vector3?)
	local blown = clamp01(since / 0.6)
	local eased = easeOutQuad(blown)
	local fall = (gravity or Vector3.zero) * (since * since)
	for _, piece in shell.pieces do
		if piece.side > 0 then
			local push = eased * shell.radius * PUSH * piece.lead
			piece.part.CFrame = (cf
				* CFrame.new(piece.dir * push)
				* CFrame.Angles(piece.tumble.X * blown, piece.tumble.Y * blown, piece.tumble.Z * blown)
				* piece.offset) + fall
			piece.part.Transparency = math.min(1, blown * 1.5)
		else
			piece.part.CFrame = cf * piece.offset
			piece.part.Transparency = clamp01((since - 0.6) / 0.8)
		end
	end
end

return WheelShell
