--!nonstrict
--@title: PrizePlate
--[[@description:
	The name of what the prize wheel just gave you, hanging over the prize itself.

	A BILLBOARD, on an anchor part the caller poses. It faces the camera by itself, which is what a
	label over a thing in the world should do -- and it means ONE face rather than a plate carrying its
	own name on both sides so it is never caught edge-on.

	BARE TEXT, no card behind it. The prize is the thing being looked at, and a filled plate over it is
	a second object competing for the same moment -- so the name floats, wearing the tier's own rim
	gradient (RarityText, the treatment the garage's rarity line ships) and nothing else. What keeps it
	readable over a bright map is its outline, not a background.

	AUTHORED where the art exists: ReplicatedStorage.Assets.Templates.PrizePlate is a BillboardGui, and
	it is cloned per reveal. Its SIZE, AlwaysOnTop and the two lines' SHARE of it are written here (see
	`layout`: the plate is a fixed height in studs and the tier line has a loud state, so a template
	authored at any size still lands the same); the look itself is the designer's.

	ALWAYS ON TOP is not a taste setting, which is why it is not left to the template. The plate hangs
	PLATE_UP over the prize and the prize fills a PRIZE_SPAN sphere -- the two OVERLAP by design, and the
	prize spins and rises the whole time it is read. Depth-tested, that moving surface cuts across the
	bottom of the plate every frame (the tier line, and a refund's Volts), which reads as the text
	flickering rather than as something passing in front of it. A name for the thing you are looking at
	is not part of the scene it labels.

	THE TIER IS THE BOTTOM LINE, and only the bottom line. The name is what you won and stays plain
	white; the rarity sits under it wearing the tier's own ramp (RarityText) with the light travelling
	along it. Painting both was the name and its tier competing in the same colour for the same beat.

	TEMPLATE CONTRACT (see `stateOf` / `fill`):
	  PrizePlate            a BillboardGui
	    Main                the look. Standard / Loud instead where the art ships both (docs: two-state
	                        authored art) -- one is enabled per reveal
	    Title               TextLabel, at any depth: what you won
	    Subtitle            TextLabel, at any depth: the tier. WHITE -- the ramp arrives as a UIGradient
	                        and MULTIPLIES TextColor3, so a coloured label comes out muddy
	  Attribute `Ratio`     plate width as a share of its height; defaults to RATIO

	With no template the code-built billboard below is used instead.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RarityText = Import("RarityText")
local UIAnim = Import("UIAnim")

local PrizePlate = {}

local TEMPLATE_NAME = "PrizePlate"
-- The reveal fires several times a session and the answer never changes mid-session, so the miss is
-- said once rather than on every wheel that lands.
local warnedNoTemplate = false

local RATIO = 4.6 -- width as a share of the plate's own height

-- The outline that replaces the card. Thick enough to hold the name against a white sky or a pale
-- road, which is the whole job now that nothing sits behind the glyphs.
local INK = Color3.new(0, 0, 0)
local TITLE_STROKE, KIND_STROKE = 6, 3

-- A `loud` sub is the line the reveal is ABOUT rather than a caption under it (a refund: the prize is
-- one you already own, so what you actually got is the Volts). It takes a third of the plate and the
-- heavy face, and the name gives up the room -- which is the point, since the name is the part you
-- are not getting.
local TITLE_Y, TITLE_H = 0.7, 0.62
local KIND_Y, KIND_H = 0.7, 0.3
local LOUD_TITLE_Y, LOUD_TITLE_H = 0.64, 0.5
local LOUD_KIND_Y, LOUD_KIND_H = 0.645, 0.36

-- THE ENTRANCE. The plate arrives from under the prize with a little weight rather than fading up in
-- place: the prize has just risen out of the wheel, and a name that materialises where it already is
-- reads as a HUD label rather than as part of the payoff.
local ENTER_RISE = 16 -- pixels, and the plate is a billboard so this is its own screen space
local ENTER_SCALE = 0.86
local ENTER_SPRING = { 0.6, 4.5 }
local ENTER_FADE = 0.22
-- The tier lands a beat AFTER the name, and it is the beat this reveal is about now that the ramp only
-- runs down here. Small: the plate is already moving, and a big pop on top of the arrival is two
-- gestures fighting.
local TIER_POP, TIER_POP_AT = 1.14, 0.14

local function make(class: string, parent: Instance, props: { [string]: any }): any
	local inst = Instance.new(class)
	for key, value in props do
		inst[key] = value
	end
	inst.Parent = parent
	return inst
end

-- Studs, not pixels: a BillboardGui's Size scale IS its size in the world, so the plate keeps its
-- height however far away the wheel landed.
local function sizeFor(height: number, ratio: number): UDim2
	return UDim2.fromScale(height * ratio, height)
end

local function ratioOf(template: BillboardGui?): number
	local authored = template and template:GetAttribute("Ratio")
	return if type(authored) == "number" and authored > 0 then authored else RATIO
end

local function buildFallback(anchor: BasePart, height: number, loud: boolean?): GuiObject
	local gui = make("BillboardGui", anchor, {
		Name = "Plate",
		Size = sizeFor(height, RATIO),
		AlwaysOnTop = true,
		LightInfluence = 0,
		ClipsDescendants = false,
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
		Size = UDim2.fromScale(1, if loud then LOUD_TITLE_H else TITLE_H),
		Font = Enum.Font.GothamBlack,
		TextScaled = true,
		TextColor3 = Color3.new(1, 1, 1),
	})
	make("UIStroke", title, { Thickness = TITLE_STROKE, Color = INK, ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual })

	-- White for the same reason the title is: this is the line that wears the tier ramp now.
	local kind = make("TextLabel", root, {
		Name = "Subtitle",
		TextColor3 = Color3.new(1, 1, 1),
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, if loud then LOUD_KIND_Y else KIND_Y),
		Size = UDim2.fromScale(if loud then 1 else 0.9, if loud then LOUD_KIND_H else KIND_H),
		Font = if loud then Enum.Font.GothamBlack else Enum.Font.GothamBold,
		TextScaled = true,
	})
	make("UIStroke", kind, {
		Thickness = if loud then TITLE_STROKE else KIND_STROKE,
		Color = INK,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual,
	})

	return root
end

local function templateOf(): BillboardGui?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	local template = templates and templates:FindFirstChild(TEMPLATE_NAME)
	if template and template:IsA("BillboardGui") then
		return template
	end
	if not warnedNoTemplate then
		warnedNoTemplate = true
		warn(`[PrizePlate] no BillboardGui at ReplicatedStorage.Assets.Templates.{TEMPLATE_NAME} -- prize names use the built-in look`)
	end
	return nil
end

-- The look this reveal wears. `Main` is the one-state art the template ships today; Standard/Loud is
-- the two-state form (both ship, one is enabled) for art that wants a separate refund layout. A state
-- built by moving labels around at runtime is a state the designer cannot see in Studio.
local function stateOf(gui: BillboardGui, loud: boolean?): GuiObject
	local want = if loud then "Loud" else "Standard"
	local other = if loud then "Standard" else "Loud"
	local spare = gui:FindFirstChild(other)
	if spare and spare:IsA("GuiObject") then
		spare.Visible = false
	end
	local chosen = gui:FindFirstChild(want) or gui:FindFirstChild("Main")
	if chosen and chosen:IsA("GuiObject") then
		chosen.Visible = true
		return chosen
	end
	-- A template with no named state at all is itself the look, which is the shape a first draft has.
	-- Its own top frame is then what fades and what gets dressed.
	local only = gui:FindFirstChildWhichIsA("GuiObject")
	return only or make("Frame", gui, { Name = "Root", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1 })
end

-- The tier line, under either name: `Subtitle` is what the art ships, `Kind` is what the code-built
-- fallback called it before the rename.
local function tierLine(state: GuiObject): TextLabel?
	local label = state:FindFirstChild("Subtitle", true) or state:FindFirstChild("Kind", true)
	return if label and label:IsA("TextLabel") then label else nil
end

-- HOW THE TWO LINES SHARE THE PLATE. Written onto the authored art as well as the built-in look,
-- because the template ships ONE state: without this the tier line keeps whatever share the art gave
-- it (a fifth of the plate, read from where the wheel landed), and a refund's Volts -- the line the
-- whole reveal is about when the prize is one you already own -- get the same fifth.
local function layout(state: GuiObject, loud: boolean?)
	local title = state:FindFirstChild("Title", true)
	if title and title:IsA("TextLabel") then
		title.AnchorPoint = Vector2.new(0.5, 1)
		title.Position = UDim2.fromScale(0.5, if loud then LOUD_TITLE_Y else TITLE_Y)
		title.Size = UDim2.fromScale(1, if loud then LOUD_TITLE_H else TITLE_H)
	end
	local tier = tierLine(state)
	if tier then
		tier.AnchorPoint = Vector2.new(0.5, 0)
		tier.Position = UDim2.fromScale(0.5, if loud then LOUD_KIND_Y else KIND_Y)
		tier.Size = UDim2.fromScale(if loud then 1 else 0.9, if loud then LOUD_KIND_H else KIND_H)
	end
end

local function fill(state: GuiObject, name: string, sub: string, accent: Color3)
	-- The item's OWN casing, not shouted: "Blue Flame" is how the paint is named in config and how the
	-- garage, the toasts and the chat announce all print it, and a plate that alone says "BLUE FLAME"
	-- reads as a different item to the one you go looking for afterwards.
	local title = state:FindFirstChild("Title", true)
	if title and title:IsA("TextLabel") then
		title.Text = name
	end
	local tier = tierLine(state)
	if tier then
		tier.Text = sub
	end
	-- Held for `dress`, which runs later and is where the line is painted: a reward with no tier in the
	-- ladder (a paint, a pile of Volts) has nothing to look up and wears this instead.
	state:SetAttribute("Accent", accent)
end

-- `height` is the plate's own height in studs. Returns the ANCHOR part and the face roots the caller
-- fades and dresses -- one entry now that the plate is a billboard, kept as a list because that is
-- what the reveal loops over.
function PrizePlate.build(parent: Instance, height: number, name: string, sub: string, accent: Color3, loud: boolean?): (BasePart, { GuiObject })
	local template = templateOf()
	-- The billboard needs something in the world to hang off, and the reveal moves the plate every frame
	-- by writing this part's CFrame. Its orientation is ignored -- a billboard turns itself.
	local anchor = make("Part", parent, {
		Name = "Nameplate",
		Size = Vector3.new(0.2, 0.2, 0.2),
		Transparency = 1,
		Anchored = true,
		CanCollide = false,
		CanQuery = false,
		CanTouch = false,
		CastShadow = false,
	})
	if not template then
		local root = buildFallback(anchor, height, loud)
		fill(root, name, sub, accent)
		return anchor, { root }
	end

	local gui = template:Clone()
	gui.Name = "Plate"
	gui.Size = sizeFor(height, ratioOf(template))
	gui.AlwaysOnTop = true
	gui.Parent = anchor
	local state = stateOf(gui, loud)
	layout(state, loud)
	fill(state, name, sub, accent)
	return anchor, { state }
end

-- Give the TIER LINE its ramp and set the light moving along it. What AbilityCard.dress does for a
-- card, on the one line that names a tier -- the prize's own name stays white above it. Returns
-- stop(): a running shine holds its gradient alive, so it must be called before the reveal is torn
-- down.
function PrizePlate.dress(root: GuiObject, rarity: string?): () -> ()
	local tier = tierLine(root)
	if not tier then
		return function() end
	end
	local accent = root:GetAttribute("Accent")
	if rarity then
		RarityText.paint(tier, rarity)
	elseif typeof(accent) == "Color3" then
		-- No row in the tier list (a paint is its own colour, Volts are Volts), so the same rim shape is
		-- re-hued onto the reward's accent rather than the line being left flat white.
		RarityText.tint(tier, accent)
	end
	local gradient = tier:FindFirstChildOfClass("UIGradient")
	return UIAnim.scroll(if gradient then { gradient } else {})
end

-- The plate arriving. Move first and fade second (slideIn owns both halves) -- a tree fade racing a
-- spring is what leaves a line parked at whatever alpha the fade reached.
function PrizePlate.reveal(root: GuiObject)
	UIAnim.slideIn(root, Vector2.new(0, ENTER_RISE), {
		scale = ENTER_SCALE,
		preset = ENTER_SPRING,
		fadeTime = ENTER_FADE,
	})
	local tier = tierLine(root)
	if not tier then
		return
	end
	task.delay(TIER_POP_AT, function()
		if tier.Parent then
			UIAnim.punch(tier, TIER_POP, ENTER_SPRING)
		end
	end)
end

return PrizePlate
