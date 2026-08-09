--!nonstrict
--@title: PrizePlate
--[[@description:
	The bar that names what the prize wheel just gave you, hanging over the prize itself.

	Built in code rather than authored because it lives on a PART's face, not in a ScreenGui — the whole
	reveal is out in the world. The node names are the shared card's (Glow, Main and its UIStroke) so
	AbilityCard paints this the same tier art, and runs the same shine, as every other card in the game.
	It is built on BOTH faces: the caller turns it to face the camera, and a plate that is blank from
	behind reads as the reveal having a wrong side.
]]

local PrizePlate = {}

local RATIO = 4.6 -- width as a share of the plate's own height

local function make(class: string, parent: Instance, props: { [string]: any }): any
	local inst = Instance.new(class)
	for key, value in props do
		inst[key] = value
	end
	inst.Parent = parent
	return inst
end

local function buildFace(part: BasePart, face: Enum.NormalId, name: string, sub: string, accent: Color3): Frame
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

	local glow = make("Frame", root, {
		Name = "Glow",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(1.05, 1.18),
		BackgroundColor3 = Color3.new(1, 1, 1),
		BackgroundTransparency = 0.4,
	})
	make("UICorner", glow, { CornerRadius = UDim.new(0.4, 0) })
	make("UIGradient", glow, {})

	local main = make("Frame", root, {
		Name = "Main",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(1, 1, 1),
	})
	make("UICorner", main, { CornerRadius = UDim.new(0.28, 0) })
	make("UIGradient", main, {})
	local stroke = make("UIStroke", main, {
		Thickness = 4,
		Color = Color3.new(1, 1, 1),
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
	make("UIGradient", stroke, {})

	make("TextLabel", main, {
		Name = "Title",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0.08),
		Size = UDim2.fromScale(0.92, 0.55),
		Font = Enum.Font.GothamBlack,
		Text = string.upper(name),
		TextScaled = true,
		TextColor3 = Color3.new(1, 1, 1),
	})
	make("TextLabel", main, {
		Name = "Kind",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.fromScale(0.5, 0.93),
		Size = UDim2.fromScale(0.82, 0.26),
		Font = Enum.Font.GothamBold,
		Text = sub,
		TextScaled = true,
		TextColor3 = accent,
	})
	return root
end

-- `height` is the plate's own height in studs. Returns the part and its two face roots — the caller
-- poses the part and owns the fade, the dress and the shine.
function PrizePlate.build(parent: Instance, height: number, name: string, sub: string, accent: Color3): (BasePart, { Frame })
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
		buildFace(part, Enum.NormalId.Back, name, sub, accent),
		buildFace(part, Enum.NormalId.Front, name, sub, accent),
	}
end

return PrizePlate
