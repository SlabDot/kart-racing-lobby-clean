--!nonstrict
-- UI/Theme: three-tier design tokens (primitive → semantic → component).
--
-- Three layers, each consumable independently:
--
--   1. PRIMITIVE: raw scales — palette.brand[500], space[4], radius.md
--   2. SEMANTIC:  intent aliases — text.primary, surface.elevated, accent.solid
--   3. COMPONENT: per-component variant×tone×size×state lookup tables
--
-- Reading:
--   Theme.color("accent")                  -- legacy shortcut (semantic)
--   Theme.semantic("text.primary")         -- semantic lookup with path
--   Theme.palette("brand", 500)            -- primitive scale step
--   Theme.size("title")                    -- typography step
--   Theme.space("md")                      -- spacing step
--   Theme.radius("md")                     -- radius step
--   Theme.shadow("sm")                     -- shadow token
--   Theme.duration("base")                 -- motion preset
--   Theme.easing("standard")               -- easing curve
--   Theme.tween("hover")                   -- pre-baked tween-info table
--   Theme.component("Button", { variant="solid", tone="brand", size="md" })
--                                          -- → resolved {rest,hover,...} table
--
-- Writing (override at boot, before any UI builds):
--   Theme.override({ palette = { brand = { [500] = Color3.fromRGB(255,180,0) } } })
--   Theme.setScheme("dark" | "light")
--   Theme.respectReducedMotion(true)
--
-- Subscribing (re-skin when theme changes):
--   Theme.Changed:Connect(function(tokens) ... end)

local UserInputService = game:GetService("UserInputService")

local RS = game:GetService("ReplicatedStorage")
local Packages = RS:WaitForChild("Packages")
local Signal = require(Packages.Signal)

local Theme = {}
Theme.Changed = Signal.new()

-- ---------------------------------------------------------------------------
-- PRIMITIVE tokens
-- ---------------------------------------------------------------------------
local function color(r, g, b) return Color3.fromRGB(r, g, b) end

local PALETTE_DARK = {
	gray = {
		[50]  = color(248, 250, 252), [100] = color(240, 244, 252),
		[200] = color(200, 210, 224), [300] = color(160, 172, 190),
		[400] = color(140, 152, 170), [500] = color(100, 112, 132),
		[600] = color(60, 70, 88),    [700] = color(40, 48, 64),
		[800] = color(28, 34, 46),    [850] = color(22, 26, 36),
		[900] = color(16, 18, 24),    [950] = color(10, 12, 18),
	},
	brand = {
		[100] = color(190, 215, 255), [200] = color(160, 195, 255),
		[300] = color(140, 185, 255), [400] = color(125, 180, 255),
		[500] = color(115, 175, 255), [600] = color(80, 140, 220),
		[700] = color(60, 110, 200),  [800] = color(40, 80, 160),
	},
	danger  = { [400]=color(255,130,130), [500]=color(235,95,95),  [600]=color(200,70,70),  [700]=color(160,50,50) },
	success = { [400]=color(150,230,170),[500]=color(120,220,150), [600]=color(80,180,110), [700]=color(60,140,90) },
	warning = { [400]=color(255,215,130),[500]=color(255,200,90),  [600]=color(220,170,70), [700]=color(180,130,50) },
	cash    = { [500] = color(85, 255, 127) },
	robux   = { [500] = color(0, 200, 90) },
}

local SPACE    = { xs=4, sm=8, md=12, lg=16, xl=24, xxl=32, x3=48, x4=64 }
local RADIUS   = { none=0, xs=2, sm=4, md=8, lg=12, xl=16, pill=999 }
local STROKE   = { thin=1, normal=2, bold=3 }
local TYPE     = { tiny=11, caption=13, body=16, title=22, titleLg=28, display=36 }
local DURATION = { instant=0, fast=0.15, base=0.20, slow=0.30, slower=0.45 }
local EASING_NAME = {
	standard   = { "Quad", "Out" },
	accelerate = { "Quad", "In" },
	decelerate = { "Quart", "Out" },
	bounce     = { "Back", "Out" },
	elastic    = { "Elastic", "Out" },
	linear     = { "Linear", "InOut" },
}
local SHADOW = {
	none = { offset = Vector2.zero, alpha = 0, blur = 0 },
	sm   = { offset = Vector2.new(0, 2),  alpha = 0.7, blur = 4 },
	md   = { offset = Vector2.new(0, 6),  alpha = 0.6, blur = 12 },
	lg   = { offset = Vector2.new(0, 12), alpha = 0.55, blur = 24 },
}
local ZINDEX = {
	hud = 100, hotbar = 200, tooltip = 300,
	drawer = 1000, modal = 2000,
	dropdown = 3000, popover = 3100, contextMenu = 3200,
	toast = 5000, banner = 6000, dialog = 7000,
	cursor = 9000,
}

-- ---------------------------------------------------------------------------
-- SEMANTIC tokens
-- ---------------------------------------------------------------------------
local function buildSemantic(palette)
	return {
		text = {
			primary   = palette.gray[100],
			secondary = palette.gray[300],
			muted     = palette.gray[400],
			inverse   = palette.gray[900],
			danger    = palette.danger[500],
			success   = palette.success[500],
			brand     = palette.brand[500],
			onAccent  = palette.gray[50],     -- text on solid brand fill
		},
		surface = {
			base     = palette.gray[900],
			elevated = palette.gray[800],
			sunken   = palette.gray[950],
			panel    = palette.gray[800],
			panelAlt = palette.gray[700],
			overlay  = color(0, 0, 0),        -- with transparency in use
		},
		border = {
			default = palette.gray[700],
			strong  = palette.gray[600],
			subtle  = palette.gray[800],
			focus   = palette.brand[500],
		},
		accent = {
			solid    = palette.brand[500],
			subtle   = palette.brand[100],
			emphasis = palette.brand[700],
			contrast = palette.gray[50],
		},
		status = {
			danger  = palette.danger[500],
			success = palette.success[500],
			warning = palette.warning[500],
			info    = palette.brand[500],
		},
	}
end

-- ---------------------------------------------------------------------------
-- COMPONENT variant × tone × state lookup
-- ---------------------------------------------------------------------------
local function buildComponents(palette, semantic)
	local function toneRamp(tone)
		return palette[tone] or palette.brand
	end

	local Button = {}
	for _, variant in ipairs({ "solid", "soft", "outline", "ghost", "link" }) do
		Button[variant] = {}
		for _, tone in ipairs({ "brand", "neutral", "danger", "success", "warning" }) do
			local ramp = tone == "neutral" and palette.gray or toneRamp(tone)
			local primary = ramp[500] or palette.brand[500]
			local hover   = ramp[600] or palette.brand[600]
			local pressed = ramp[700] or palette.brand[700]
			local sub
			if variant == "solid" then
				sub = {
					rest    = { bg = primary, text = palette.gray[50],  transparency = 0 },
					hover   = { bg = hover,    text = palette.gray[50] },
					pressed = { bg = pressed,  text = palette.gray[50], scale = 0.97 },
					focused = { strokeColor = palette.brand[400], strokeThickness = 2 },
					disabled= { bg = palette.gray[700], text = palette.gray[500], transparency = 0.2 },
					loading = { transparency = 0.1 },
					active  = { bg = pressed,  text = palette.gray[50] },
				}
			elseif variant == "soft" then
				sub = {
					rest    = { bg = ramp[800] or palette.gray[800], text = primary, transparency = 0 },
					hover   = { bg = ramp[700] or palette.gray[700], text = primary },
					pressed = { bg = ramp[600] or palette.gray[600], text = palette.gray[50], scale = 0.97 },
					focused = { strokeColor = palette.brand[400], strokeThickness = 2 },
					disabled= { bg = palette.gray[800], text = palette.gray[500], transparency = 0.3 },
					loading = { transparency = 0.1 },
					active  = { bg = ramp[600] or palette.gray[600], text = palette.gray[50] },
				}
			elseif variant == "outline" then
				sub = {
					rest    = { bg = palette.gray[900], text = primary, transparency = 0, strokeColor = primary, strokeThickness = 1 },
					hover   = { bg = palette.gray[800], text = primary },
					pressed = { bg = palette.gray[700], text = primary, scale = 0.97 },
					focused = { strokeColor = palette.brand[400], strokeThickness = 2 },
					disabled= { bg = palette.gray[900], text = palette.gray[500], strokeColor = palette.gray[700] },
					loading = { transparency = 0.1 },
					active  = { bg = ramp[800] or palette.gray[800], text = primary },
				}
			elseif variant == "ghost" then
				sub = {
					rest    = { bg = palette.gray[900], text = primary, transparency = 1 },
					hover   = { bg = palette.gray[800], text = primary, transparency = 0 },
					pressed = { bg = palette.gray[700], text = primary, transparency = 0, scale = 0.97 },
					focused = { strokeColor = palette.brand[400], strokeThickness = 2 },
					disabled= { bg = palette.gray[900], text = palette.gray[500], transparency = 1 },
					loading = { transparency = 0.3 },
					active  = { bg = palette.gray[800], text = primary, transparency = 0 },
				}
			else -- link
				sub = {
					rest    = { bg = palette.gray[900], text = primary, transparency = 1 },
					hover   = { text = hover, transparency = 1 },
					pressed = { text = pressed, transparency = 1, scale = 0.99 },
					focused = { strokeColor = palette.brand[400], strokeThickness = 1 },
					disabled= { text = palette.gray[500], transparency = 1 },
					loading = { transparency = 1 },
					active  = { text = pressed, transparency = 1 },
				}
			end
			Button[variant][tone] = sub
		end
	end

	local ButtonSize = {
		xs = { height = 24, padX = 8,  textSize = 12, radius = 4 },
		sm = { height = 28, padX = 10, textSize = 13, radius = 6 },
		md = { height = 36, padX = 14, textSize = 15, radius = 8 },
		lg = { height = 44, padX = 18, textSize = 17, radius = 10 },
		xl = { height = 56, padX = 22, textSize = 20, radius = 12 },
	}

	local Card = {
		base     = { bg = semantic.surface.panel,    stroke = semantic.border.default, strokeThickness = 1 },
		elevated = { bg = semantic.surface.elevated, stroke = nil, shadow = "md" },
		outlined = { bg = semantic.surface.base,     stroke = semantic.border.default, strokeThickness = 1 },
		flat     = { bg = semantic.surface.base,     stroke = nil },
	}

	return { Button = Button, ButtonSize = ButtonSize, Card = Card }
end

-- ---------------------------------------------------------------------------
-- State
-- ---------------------------------------------------------------------------
local _scheme   = "dark"
local _palette  = PALETTE_DARK
local _semantic = buildSemantic(_palette)
local _components = buildComponents(_palette, _semantic)
local _reducedMotion = false

local function rebuild()
	_semantic = buildSemantic(_palette)
	_components = buildComponents(_palette, _semantic)
	Theme.Changed:Fire(Theme.tokens())
end

-- ---------------------------------------------------------------------------
-- Reads
-- ---------------------------------------------------------------------------
function Theme.tokens()
	return {
		palette = _palette, semantic = _semantic, components = _components,
		space = SPACE, radius = RADIUS, stroke = STROKE, type = TYPE,
		duration = DURATION, easing = EASING_NAME, shadow = SHADOW, zindex = ZINDEX,
	}
end

local LEGACY_COLOR = {
	bg       = function() return _semantic.surface.base end,
	panel    = function() return _semantic.surface.panel end,
	panelAlt = function() return _semantic.surface.panelAlt end,
	stroke   = function() return _semantic.border.default end,
	text     = function() return _semantic.text.primary end,
	muted    = function() return _semantic.text.muted end,
	accent   = function() return _semantic.accent.solid end,
	accentDk = function() return _semantic.accent.emphasis end,
	success  = function() return _semantic.status.success end,
	warning  = function() return _semantic.status.warning end,
	danger   = function() return _semantic.status.danger end,
	cash     = function() return _palette.cash[500] end,
	robux    = function() return _palette.robux[500] end,
	onAccent = function() return _semantic.text.onAccent end,
}
function Theme.color(name) local fn = LEGACY_COLOR[name]; return fn and fn() or _semantic.text.primary end

local FONTS = {
	display = Font.new("rbxasset://fonts/families/FredokaOne.json",  Enum.FontWeight.Regular),
	body    = Font.new("rbxasset://fonts/families/GothamSSm.json",   Enum.FontWeight.Medium),
	mono    = Font.new("rbxasset://fonts/families/RobotoMono.json",  Enum.FontWeight.Regular),
	arcade  = Font.new("rbxasset://fonts/families/PressStart2P.json", Enum.FontWeight.Bold),
}
function Theme.font(name)   return FONTS[name] or FONTS.body end
function Theme.size(name)   return TYPE[name] or TYPE.body end
function Theme.space(name)  return SPACE[name] or SPACE.md end
function Theme.radius(name) return RADIUS[name] or RADIUS.md end
function Theme.stroke(name) return STROKE[name] or STROKE.thin end
function Theme.shadow(name) return SHADOW[name] or SHADOW.none end
function Theme.duration(name) return DURATION[name] or DURATION.base end
function Theme.easing(name) return EASING_NAME[name] or EASING_NAME.standard end
function Theme.zindex(name) return ZINDEX[name] or 1 end

function Theme.palette(scaleName, step)
	local ramp = _palette[scaleName]
	if not ramp then return nil end
	return ramp[step]
end

function Theme.semantic(path)
	local cur = _semantic
	for part in string.gmatch(path, "[^%.]+") do
		cur = cur[part]
		if cur == nil then return nil end
	end
	return cur
end

local INTENT = {
	modalIn  = { "slow",    "bounce" },
	modalOut = { "base",    "accelerate" },
	hover    = { "fast",    "standard" },
	press    = { "instant", "standard" },
	slide    = { "slow",    "decelerate" },
	toast    = { "base",    "decelerate" },
	toastOut = { "slower",  "accelerate" },
	thumb    = { "fast",    "bounce" },
	bar      = { "base",    "decelerate" },
}
function Theme.tween(intent)
	local pair = INTENT[intent] or { "base", "standard" }
	local d = Theme.duration(pair[1])
	if _reducedMotion then d = 0 end
	local e = Theme.easing(pair[2])
	-- Return a *new* table each call to prevent caller mutation poisoning the tween defs
	return { d, e[1], e[2] }
end
Theme.ease = Theme.tween   -- legacy alias

function Theme.component(name, opts)
	opts = opts or {}
	local comp = _components[name]
	if not comp then return nil end
	if name == "Button" then
		local v = comp[opts.variant or "solid"]
		if not v then return nil end
		return v[opts.tone or "brand"]
	end
	if name == "Card" then
		return comp[opts.variant or "base"]
	end
	return comp
end

function Theme.buttonSize(name)
	return _components.ButtonSize[name or "md"] or _components.ButtonSize.md
end

-- ---------------------------------------------------------------------------
-- Overrides / scheme / motion
-- ---------------------------------------------------------------------------
local function deepMerge(dst, src)
	for k, v in pairs(src) do
		if type(v) == "table" and type(dst[k]) == "table" then deepMerge(dst[k], v)
		else dst[k] = v end
	end
end

function Theme.override(patch)
	if patch.palette then deepMerge(_palette, patch.palette) end
	-- Color overrides also accepted in legacy shape: { color = { accent = ... } }
	if patch.color then
		-- Map legacy keys back into palette (best-effort)
		for k, v in pairs(patch.color) do
			if k == "accent"   then _palette.brand[500] = v
			elseif k == "accentDk" then _palette.brand[700] = v
			elseif k == "success" then _palette.success[500] = v
			elseif k == "warning" then _palette.warning[500] = v
			elseif k == "danger"  then _palette.danger[500] = v
			end
		end
	end
	rebuild()
end

function Theme.setScheme(scheme)
	_scheme = scheme
	-- Light scheme not shipped yet; override-friendly hook for the consumer.
	rebuild()
end
function Theme.scheme() return _scheme end

function Theme.respectReducedMotion(v) _reducedMotion = v end
function Theme.isReducedMotion()
	if _reducedMotion then return true end
	local ok, settings = pcall(function() return UserInputService.GameSettings end)
	if ok and settings and settings.ReducedMotion then return true end
	return false
end

return Theme
