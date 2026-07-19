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

-- opts.pressScale: depressed scale (default 0.92). Buttons with no named shine layer animate scale only.
function PressFx.attach(frame: GuiObject, opts: { pressScale: number? }?): { down: () -> (), up: () -> () }
	opts = opts or {}
	local pressScale = opts.pressScale or 0.92
	local scale = ensureScale(frame)
	local shine = findShine(frame)
	-- The authored rims are ScaledSize: Thickness is a FRACTION of the button, not pixels (~0.04 = a
	-- hairline). So the lit state flips the stroke to FixedSize, sets a real pixel thickness, and the
	-- release restores the exact authored mode + value. Thickness is snapped (not sprung): a px value left
	-- animating under ScaledSize would render enormous mid-transition.
	local restMode = if shine then shine.StrokeSizingMode else Enum.StrokeSizingMode.ScaledSize
	local restThick = if shine then shine.Thickness else 0

	local function down()
		spr.target(scale, SNAP[1], SNAP[2], { Scale = pressScale })
		if shine then
			-- Real pixels now (FixedSize): a thin rim that scales with the rendered button, phone→tablet.
			local px = math.clamp(frame.AbsoluteSize.Y * 0.03, 1.5, 3)
			shine.StrokeSizingMode = Enum.StrokeSizingMode.FixedSize
			shine.Thickness = px
		end
	end

	local function up()
		spr.target(scale, SNAP[1], SNAP[2], { Scale = 1 })
		if shine then
			shine.StrokeSizingMode = restMode
			shine.Thickness = restThick
		end
	end

	return { down = down, up = up }
end

return PressFx
