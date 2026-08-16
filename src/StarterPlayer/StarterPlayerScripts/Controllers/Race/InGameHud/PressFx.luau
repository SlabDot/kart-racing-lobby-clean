--@title: InGameHud.PressFx
--[[@description:
	Spring-based press feedback for the HUD's touch / ability buttons. A press does two things: a quick
	scale "depress", and — if the button ships a dedicated shine outline (the authored ShinyOutline /
	Outershine layers, which rest at 0 thickness) — that outline lights up while held and fades back on
	release. down()/up() are driven by the caller, so it fits both hold buttons (gas/brake/steer: down on
	touch-begin, up on touch-end) and tap buttons (an ability card: down/up around the tap).

	Scale is applied to the passed node, so for a button laid out by a UIListLayout (the ability cards)
	pass its INNER frame, not the card itself, or the layout reflows on every press.
]]

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local spr = Import("spr")

local PressFx = {}

local SNAP = { 0.7, 11 } -- damping ratio, frequency — snappy, barely overshoots
local SHINE_HOSTS = { "ShinyOutline", "Outershine", "Shine" } -- authored rim layers, searched in order

local function ensureScale(gui: GuiObject): UIScale
	local s = gui:FindFirstChildOfClass("UIScale")
	if not s then
		s = Instance.new("UIScale")
		s.Parent = gui
	end
	return s
end

local function findShine(frame: GuiObject): UIStroke?
	for _, name in SHINE_HOSTS do
		local host = frame:FindFirstChild(name, true)
		if host then
			local stroke = host:FindFirstChildOfClass("UIStroke")
			if stroke then
				return stroke
			end
		end
	end
	return nil
end

-- The button's face: the authored art these controls put the fill on (Gas/Base/Main/Main). Tinting it
-- is what gives a HELD button a sustained state — scale and shine both read as "pressed just now",
-- which is wrong for a control like drift that you hold down for seconds at a time.
local function findFace(frame: GuiObject): ImageLabel?
	for _, d in frame:GetDescendants() do
		if d:IsA("ImageLabel") and d.Name == "Main" then
			return d
		end
	end
	return nil
end

-- opts.pressScale: depressed scale (default 0.92). Buttons with no named shine layer animate scale only.
-- opts.holdTint: colour the button's face takes WHILE HELD, restoring its authored tint on release.
-- opts.shine: the rim to light, for art that carries one under a name this doesn't know (an ability
-- card's rim is the card's OWN stroke, not a dedicated shine layer).
-- opts.with: sibling layers that make up one button and must depress together. The pedals are a single
-- nested frame, but a card is a rim + a fill + a name drawn side by side, and moving only the fill reads
-- as the card twitching — while scaling the CARD is what a UIListLayout would reflow on.
function PressFx.attach(frame: GuiObject, opts: { pressScale: number?, holdTint: Color3?,
	shine: UIStroke?, with: { GuiObject }? }?): { down: () -> (), up: () -> () }
	opts = opts or {}
	local pressScale = opts.pressScale or 0.92
	local scales = { ensureScale(frame) }
	for _, node in opts.with or {} do
		table.insert(scales, ensureScale(node))
	end
	local shine = opts.shine or findShine(frame)
	local face = if opts.holdTint then findFace(frame) else nil
	local faceRest = if face then face.ImageColor3 else nil
	-- The authored rims are ScaledSize: Thickness is a FRACTION of the button, not pixels (~0.04 = a
	-- hairline). So the lit state flips the stroke to FixedSize, sets a real pixel thickness, and the
	-- release restores the exact authored mode + value. Thickness is snapped (not sprung): a px value left
	-- animating under ScaledSize would render enormous mid-transition.
	local restMode = if shine then shine.StrokeSizingMode else Enum.StrokeSizingMode.ScaledSize
	local restThick = if shine then shine.Thickness else 0

	local function down()
		for _, scale in scales do
			spr.target(scale, SNAP[1], SNAP[2], { Scale = pressScale })
		end
		if face and opts.holdTint then
			spr.target(face, 1, 12, { ImageColor3 = opts.holdTint })
		end
		if shine then
			-- Real pixels now (FixedSize): a thin rim that scales with the rendered button, phone→tablet.
			local px = math.clamp(frame.AbsoluteSize.Y * 0.03, 1.5, 3)
			shine.StrokeSizingMode = Enum.StrokeSizingMode.FixedSize
			shine.Thickness = px
		end
	end

	local function up()
		for _, scale in scales do
			spr.target(scale, SNAP[1], SNAP[2], { Scale = 1 })
		end
		if face and faceRest then
			spr.target(face, 1, 12, { ImageColor3 = faceRest })
		end
		if shine then
			shine.StrokeSizingMode = restMode
			shine.Thickness = restThick
		end
	end

	return { down = down, up = up }
end

return PressFx
