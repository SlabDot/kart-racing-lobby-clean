--!nonstrict
-- Theme: tokenized design system. Pure data. Consumers read tokens via
-- Theme.color(name) etc.; games override with Theme.override({...}) before
-- any UI builds. Defaults are the dark palette extracted from DrillIce.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Signal = require(Packages.Signal)

local Theme = {}

local DEFAULT = {
	color = {
		bg        = Color3.fromRGB(16, 18, 24),
		panel     = Color3.fromRGB(24, 28, 36),
		panelAlt  = Color3.fromRGB(32, 38, 48),
		stroke    = Color3.fromRGB(50, 60, 76),
		text      = Color3.fromRGB(240, 244, 252),
		muted     = Color3.fromRGB(140, 152, 170),
		accent    = Color3.fromRGB(115, 175, 255),
		accentDk  = Color3.fromRGB(60, 110, 200),
		success   = Color3.fromRGB(120, 220, 150),
		warning   = Color3.fromRGB(255, 200, 90),
		danger    = Color3.fromRGB(235, 95, 95),
		cash      = Color3.fromRGB(85, 255, 127),
		robux     = Color3.fromRGB(0, 200, 90),
	},
	font = {
		display = Font.new("rbxasset://fonts/families/FredokaOne.json", Enum.FontWeight.Regular),
		body    = Font.new("rbxasset://fonts/families/GothamSSm.json", Enum.FontWeight.Medium),
		mono    = Font.new("rbxasset://fonts/families/RobotoMono.json", Enum.FontWeight.Regular),
		arcade  = Font.new("rbxasset://fonts/families/PressStart2P.json", Enum.FontWeight.Bold),
	},
	size = {
		titleLg = 28, title = 22, body = 16, caption = 13, tiny = 11,
	},
	space = { xs = 4, sm = 8, md = 12, lg = 16, xl = 24, xxl = 32 },
	radius = { sm = 4, md = 8, lg = 12, pill = 999 },
	stroke = { thin = 1, normal = 2, bold = 3 },
	ease = {
		modalIn   = { 0.35, "Back",  "Out" },
		modalOut  = { 0.20, "Quad",  "In" },
		hover     = { 0.12, "Quad",  "Out" },
		press     = { 0.08, "Quad",  "Out" },
		slide     = { 0.30, "Quint", "Out" },
		toast     = { 0.25, "Quint", "Out" },
		toastOut  = { 0.40, "Quint", "In" },
	},
}

local function deepMerge(dst, src)
	for k, v in pairs(src) do
		if type(v) == "table" and type(dst[k]) == "table" then deepMerge(dst[k], v)
		else dst[k] = v
		end
	end
end

Theme._tokens = {}
deepMerge(Theme._tokens, DEFAULT)

Theme.Changed = Signal.new()

function Theme.override(patch)
	deepMerge(Theme._tokens, patch)
	Theme.Changed:Fire(Theme._tokens)
end

function Theme.color(name)
	return Theme._tokens.color[name] or error(string.format("[Theme] no color %q", name))
end
function Theme.font(name)
	return Theme._tokens.font[name] or error(string.format("[Theme] no font %q", name))
end
function Theme.size(name)   return Theme._tokens.size[name] end
function Theme.space(name)  return Theme._tokens.space[name] end
function Theme.radius(name) return Theme._tokens.radius[name] end
function Theme.stroke(name) return Theme._tokens.stroke[name] end
function Theme.ease(name)   return Theme._tokens.ease[name] end

function Theme.tokens() return Theme._tokens end

return Theme
