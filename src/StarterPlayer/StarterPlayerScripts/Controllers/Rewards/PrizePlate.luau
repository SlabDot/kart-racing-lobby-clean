--!nonstrict
--@title: PrizePlate
--[[@description:
	The name of what the prize wheel just gave you, hanging over the prize itself.

	BARE TEXT, no card behind it. The prize is the thing being looked at, and a filled plate over it is
	a second object competing for the same moment -- so the name floats, wearing the tier's own rim
	gradient (RarityText, the treatment the garage's rarity line ships) and nothing else. What keeps it
	readable over a bright map is its outline, not a background.

	Built in code rather than authored because it lives on a PART's face, not in a ScreenGui -- the whole
	reveal is out in the world. It is built on BOTH faces: the caller turns it to face the camera, and a
	name that is blank from behind reads as the reveal having a wrong side.
]]

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RarityText = Import("RarityText")
local UIAnim = Import("UIAnim")

local PrizePlate = {}

local RATIO = 4.6 -- width as a share of the plate's own height

-- The outline that replaces the card. Thick enough to hold the name against a white sky or a pale
-- road, which is the whole job now that nothing sits behind the glyphs. In pixels, and the plate is a
-- fixed height in studs at a fixed PixelsPerStud, so these read the same on every reveal.
local INK = Color3.new(0, 0, 0)
local TITLE_STROKE, KIND_STROKE = 6, 3

local function make(class: string, parent: Instance, props: { [string]: any }): any
	local inst = Instance.new(class)
	for key, value in props do
		inst[key] = value
	end
	inst.Parent = parent
	return inst
end

-- A `loud` sub is the line the reveal is ABOUT rather than a caption under it (a refund: the prize is
-- one you already own, so what you actually got is the Volts). It takes a third of the plate and the
-- heavy face, and the name gives up the room -- which is the point, since the name is the part you
-- are not getting.
local TITLE_Y, KIND_Y, KIND_H = 0.72, 0.74, 0.24
local LOUD_TITLE_Y, LOUD_KIND_Y, LOUD_KIND_H = 0.66, 0.665, 0.33

local function buildFace(part: BasePart, face: Enum.NormalId, name: string, sub: string, accent: Color3, loud: boolean?): Frame
	local gui = make("SurfaceGui", part, {
		Name = "Face" .. face.Name,
		Face = face,
		LightInfluence = 0,
		PixelsPerStud = 140,
		SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud,
	})
	local root = make("Frame", gui, {
		Name = "Root",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
	})

	-- White, always: the tier arrives as a UIGradient, which MULTIPLIES TextColor3 (see RarityText).
	local title = make("TextLabel", root, {
		Name = "Title",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.fromScale(0.5, if loud then LOUD_TITLE_Y else TITLE_Y),
		Size = UDim2.fromScale(1, if loud then 0.5 else 0.62),
		Font = Enum.Font.GothamBlack,
		Text = string.upper(name),
		TextScaled = true,
		TextColor3 = Color3.new(1, 1, 1),
	})
	make("UIStroke", title, { Thickness = TITLE_STROKE, Color = INK, ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual })

	-- Kept flat rather than gradiented: the rainbow tier re-hues this line every frame, and a colour
	-- written into a label that already wears a ramp is a colour multiplied by it.
	local kind = make("TextLabel", root, {
		Name = "Kind",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, if loud then LOUD_KIND_Y else KIND_Y),
		Size = UDim2.fromScale(if loud then 1 else 0.9, if loud then LOUD_KIND_H else KIND_H),
		Font = if loud then Enum.Font.GothamBlack else Enum.Font.GothamBold,
		Text = sub,
		TextScaled = true,
		TextColor3 = accent,
	})
	make("UIStroke", kind, {
		Thickness = if loud then TITLE_STROKE else KIND_STROKE,
		Color = INK,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual,
	})

	return root
end

-- `height` is the plate's own height in studs. Returns the part and its two face roots -- the caller
-- poses the part and owns the fade, the dress and the shine.
-- `loud` promotes the sub line over the name, for a reveal whose point is the sub ("REFUNDED +49
-- VOLTS"). Left off, the plate is the same two lines it always was.
function PrizePlate.build(parent: Instance, height: number, name: string, sub: string, accent: Color3, loud: boolean?): (BasePart, { Frame })
	local h = height
	local part = make("Part", parent, {
		Name = "Nameplate",
		Size = Vector3.new(h * RATIO, h, 0.06),
		Transparency = 1,
		Anchored = true,
		CanCollide = false,
		CanQuery = false,
		CanTouch = false,
		CastShadow = false,
	})
	-- Back first: a part's Front is its -Z, and the plate hangs with its +Z toward the camera.
	return part, {
		buildFace(part, Enum.NormalId.Back, name, sub, accent, loud),
		buildFace(part, Enum.NormalId.Front, name, sub, accent, loud),
	}
end

-- Give the name its tier and set the light moving across it. What AbilityCard.dress does for a card,
-- for a face that no longer has one. Returns stop(): a running shine holds its gradient alive, so it
-- must be called before the reveal is torn down.
function PrizePlate.dress(root: Frame, rarity: string?): () -> ()
	local title = root:FindFirstChild("Title", true)
	RarityText.paint(title, rarity)
	local gradient = title and title:FindFirstChildOfClass("UIGradient")
	return UIAnim.shine(if gradient then { gradient } else {})
end

return PrizePlate
