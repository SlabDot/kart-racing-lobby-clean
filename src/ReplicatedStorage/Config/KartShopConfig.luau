--@title: KartShopConfig
--[[@description:
	Economy for the Kart showcase: buy prices for the locked karts, and a shared set of
	cosmetic wraps available on every kart. A wrap repaints by ROLE, read off the artist's own
	MainColor1..3 / SecondaryColor1..3 folders (plus an optional pattern
	texture), so a multi-panel kart changes everywhere rather than on one part (applySkin). The
	implicit "Default" wrap is the kart's original look and is free. Used by KartShopService
	(server validation), the garage (UI + preview), and KartService spawn. Prices are in
	Volts (the Coins currency).
]]

local MaterialService = game:GetService("MaterialService")

local PriceConfig = require(script.Parent.PriceConfig)

local KartShopConfig = {}

export type Role = "Main1" | "Main2" | "Main3" | "Secondary1" | "Secondary2" | "Secondary3" | "Secondary4" | "Rim"

export type WrapTexture = {
	Id: string, -- ColorMap
	Roles: { Role }?, -- defaults to Main1 alone
	Opaque: boolean?, -- true = the pattern hides the wrap colour instead of tinting through it
	-- The rest of the PBR set. A ColorMap alone reads as a sticker; the normal/roughness pair is what
	-- makes a pattern look pressed INTO the panel. All optional, all the same tiling as the ColorMap.
	NormalMap: string?,
	MetalnessMap: string?,
	RoughnessMap: string?,
}

export type Skin = {
	Id: string,
	Name: string,
	Price: number,
	Color: Color3, -- Main1: the shell, and the colour the garage swatch shows
	Main2: Color3?,
	Main3: Color3?,
	Secondary1: Color3?,
	Secondary2: Color3?,
	Secondary3: Color3?,
	Secondary4: Color3?, -- optional fourth trim slot; unset falls back to Secondary3 (see ROLE_FALLBACK)
	Material: Enum.Material?, -- the shell's material (Main1 only), e.g. Metal for Midnight/Gold
	-- A MaterialService MaterialVariant by name, painted on EVERY panel the wrap touches. The base
	-- material it needs is read off the variant, so naming one here is the whole change.
	MaterialVariant: string?,
	-- That variant's ColorMap, copied by hand — the pattern as a plain image, for anything showing the
	-- wrap off a kart panel (the garage's spray). Hand-copied because ColorMap is plugin-security and
	-- a game script reading it throws; see patternOf.
	Pattern: string?,
	-- Per-role plain materials, for a wrap built out of DIFFERENT surfaces rather than one finish --
	-- VIP is rubber bodywork under gold metal trim. Wins over `MaterialVariant` on the roles it names.
	RoleMaterial: { [Role]: Enum.Material }?,
	-- Surface-only wrap: apply the material to every roled panel but leave the kart's own colours.
	-- `Color` is then the garage swatch alone and never lands on the model.
	KeepColors: boolean?,
	Reflectance: number?, -- polish, for the gem/metal finishes; restored on Default like everything else
	Texture: WrapTexture?,
	Description: string?, -- flavour line for the garage card; falls back to the kart's own
}

-- Buy price per kart. Karts not listed are free (owned from the start) -- the numbers live in
-- PriceConfig, and this is that same table rather than a copy of it.
local PRICES: { [string]: number } = PriceConfig.Volts.Karts

-- One shared palette offered on every kart (keeps the catalog DRY). "Default" is implicit.
-- Price is stamped from PriceConfig below, so it is absent here on purpose.
local SKINS: { Skin } = {
	{ Id = "Crimson", Name = "Red", Price = 0,
		Color = Color3.fromRGB(200, 45, 55), Main2 = Color3.fromRGB(238, 238, 244), Main3 = Color3.fromRGB(150, 32, 40),
		Secondary1 = Color3.fromRGB(48, 48, 54), Secondary2 = Color3.fromRGB(70, 26, 30), Secondary3 = Color3.fromRGB(36, 36, 42),
		Description = "Race red. The colour everyone assumes is fastest." },
	-- Plain paint, like Crimson: no textures, no material tricks. Two things separate these four from
	-- each other AND from Crimson. Hue: spaced roughly 72 degrees apart (yellow, green, blue, violet),
	-- so no two sit near enough to be confused -- the old catalogue had two blues and two pinks, which
	-- is why half of it read as the same wrap twice. Pattern: each one puts the colour on a DIFFERENT
	-- set of roles, so they differ in layout, not only in hue.
	--
	-- Citrus: colour appears exactly once, everything else greyscale.
	{ Id = "Citrus", Name = "Yellow", Price = 0,
		Color = Color3.fromRGB(255, 205, 45), Main2 = Color3.fromRGB(250, 250, 252), Main3 = Color3.fromRGB(160, 160, 166),
		Secondary1 = Color3.fromRGB(92, 92, 98), Secondary2 = Color3.fromRGB(58, 58, 64), Secondary3 = Color3.fromRGB(34, 34, 38),
		Description = "Loud yellow on cold grey. Impossible to miss." },
	-- Emerald: white stripe panel, rims left body-colour so the stripe carries the contrast alone.
	{ Id = "Emerald", Name = "Turquoise Green", Price = 0,
		Color = Color3.fromRGB(40, 205, 110), Main2 = Color3.fromRGB(250, 250, 252), Main3 = Color3.fromRGB(40, 205, 110),
		Secondary1 = Color3.fromRGB(236, 238, 240), Secondary2 = Color3.fromRGB(11, 52, 29), Secondary3 = Color3.fromRGB(7, 33, 19),
		Description = "Racing green under a white stripe." },
	-- Cobalt: white trim AND white rims -- the classic white-topped racer.
	{ Id = "Cobalt", Name = "Blue", Price = 0,
		Color = Color3.fromRGB(45, 120, 255), Main2 = Color3.fromRGB(250, 250, 252), Main3 = Color3.fromRGB(240, 242, 246),
		Secondary1 = Color3.fromRGB(24, 86, 206), Secondary2 = Color3.fromRGB(12, 30, 72), Secondary3 = Color3.fromRGB(8, 19, 46),
		Description = "Electric blue, white on top. Goes first." },
	-- Amethyst: inverted. Near-black shell with the violet moved onto the trim and rims.
	{ Id = "Amethyst", Name = "Amethyst", Price = 0,
		Color = Color3.fromRGB(26, 24, 32), Main2 = Color3.fromRGB(168, 80, 255), Main3 = Color3.fromRGB(168, 80, 255),
		Secondary1 = Color3.fromRGB(128, 44, 214), Secondary2 = Color3.fromRGB(18, 16, 22), Secondary3 = Color3.fromRGB(11, 10, 14),
		Description = "Black bodywork lit by violet. Costs more, looks it." },

	-- TEXTURED WRAPS. Each names a MaterialVariant from MaterialService."Kart Materials"; the base
	-- material comes off the variant, so a row is colours + one name. Generated from the reference
	-- builds kept in ServerStorage.KartTexturesBackup -- those models are documentation, not content:
	-- nothing loads them at runtime, the wrap below IS the skin.
	{ Id = "SugarRush", Name = "Candy", Price = 0, MaterialVariant = "MaterialCandy", Pattern = "rbxassetid://139924333119010",
		Color = Color3.fromRGB(255, 130, 204), Main2 = Color3.fromRGB(255, 235, 248), Main3 = Color3.fromRGB(225, 85, 174),
		Secondary1 = Color3.fromRGB(120, 40, 95), Secondary2 = Color3.fromRGB(86, 25, 67), Secondary3 = Color3.fromRGB(58, 18, 45),
		Description = "Spun sugar, poured over the bodywork." },
	{ Id = "Glacier", Name = "Glacier", Price = 0, MaterialVariant = "MaterialIce", Pattern = "rbxassetid://119519273246675", Reflectance = 0.12,
		Color = Color3.fromRGB(127, 212, 255), Main2 = Color3.fromRGB(235, 250, 255), Main3 = Color3.fromRGB(80, 165, 215),
		Secondary1 = Color3.fromRGB(40, 79, 110), Secondary2 = Color3.fromRGB(24, 52, 76), Secondary3 = Color3.fromRGB(18, 39, 60),
		Description = "Cut from a glacier. The cold comes free." },
	{ Id = "Diamond", Name = "Diamond", Price = 0, MaterialVariant = "MaterialDiamond", Pattern = "rbxassetid://107456708799951", Reflectance = 0.30,
		Color = Color3.fromRGB(103, 220, 255), Main2 = Color3.fromRGB(240, 249, 255), Main3 = Color3.fromRGB(58, 170, 220),
		Secondary1 = Color3.fromRGB(28, 84, 120), Secondary2 = Color3.fromRGB(18, 44, 72), Secondary3 = Color3.fromRGB(12, 28, 48),
		Description = "Faceted like a cut stone, priced like one too." },
	{ Id = "Slime", Name = "Slime", Price = 0, MaterialVariant = "KartToxicSlime3", Pattern = "rbxassetid://134795994149360", Reflectance = 0.08,
		Color = Color3.fromRGB(200, 230, 40), Main2 = Color3.fromRGB(250, 255, 190), Main3 = Color3.fromRGB(32, 204, 13),
		Secondary1 = Color3.fromRGB(58, 80, 14), Secondary2 = Color3.fromRGB(40, 46, 10), Secondary3 = Color3.fromRGB(26, 30, 6),
		Description = "Still dripping. Better not to ask what it is." },
	{ Id = "Rainbow", Name = "Rainbow", Price = 0, MaterialVariant = "MaterialRainbow", Pattern = "rbxassetid://96091008127671", Reflectance = 0.15,
		Color = Color3.fromRGB(236, 226, 255), Main2 = Color3.fromRGB(255, 249, 253), Main3 = Color3.fromRGB(229, 45, 180),
		Secondary1 = Color3.fromRGB(71, 39, 62), Secondary2 = Color3.fromRGB(43, 21, 37), Secondary3 = Color3.fromRGB(25, 11, 21),
		Description = "Never the same colour twice." },
	-- VIP uses no texture at all: matte rubber bodywork with polished gold metal over the trim, rims
	-- and detailing. That contrast is the skin -- a gold TEXTURE on the shell reads as a gold kart,
	-- which is the cheaper-looking thing this deliberately isn't.
	{ Id = "VIP", Name = "VIP", Price = 0, Reflectance = 0.18,
		RoleMaterial = {
			Main1 = Enum.Material.Rubber,
			Main2 = Enum.Material.Metal, Main3 = Enum.Material.Metal,
			Secondary1 = Enum.Material.Metal, Secondary2 = Enum.Material.Metal, Secondary3 = Enum.Material.Metal,
		},
		Color = Color3.fromRGB(38, 34, 30), Main2 = Color3.fromRGB(255, 184, 84), Main3 = Color3.fromRGB(206, 158, 44),
		Secondary1 = Color3.fromRGB(26, 23, 20), Secondary2 = Color3.fromRGB(255, 184, 84), Secondary3 = Color3.fromRGB(12, 11, 9),
		Description = "Black and gold. Everyone knows what it cost." },
	-- Ramp hue-rotated purple -> green, then pulled back to 55% saturation: the straight rotation kept
	-- the purple's punch, which on a green hue reads as neon. Brightness is untouched either way, so it
	-- still has the light-to-dark shape the purple one had.
	{ Id = "Nether", Name = "Green Grid", Price = 0, MaterialVariant = "Portal", Pattern = "rbxassetid://87082916284486",
		Color = Color3.fromRGB(197, 255, 203), Main2 = Color3.fromRGB(238, 255, 240), Main3 = Color3.fromRGB(145, 220, 153),
		Secondary1 = Color3.fromRGB(71, 116, 75), Secondary2 = Color3.fromRGB(47, 78, 51), Secondary3 = Color3.fromRGB(29, 48, 30),
		Description = "A portal, worn as paint. Hums slightly." },
	{ Id = "Error404", Name = "Error 404", Price = 0, MaterialVariant = "Missing_Texture", Pattern = "rbxassetid://8693349028",
		Color = Color3.fromRGB(255, 244, 252), Main2 = Color3.fromRGB(255, 229, 248), Main3 = Color3.fromRGB(216, 43, 170),
		Secondary1 = Color3.fromRGB(76, 34, 65), Secondary2 = Color3.fromRGB(45, 18, 38), Secondary3 = Color3.fromRGB(28, 9, 23),
		Description = "Texture not found. Ship it anyway." },
	{ Id = "Hazard", Name = "Hazard", Price = 0, MaterialVariant = "danger", Pattern = "rbxassetid://6222858138",
		Color = Color3.fromRGB(49, 255, 30), Main2 = Color3.fromRGB(203, 255, 198), Main3 = Color3.fromRGB(16, 198, 0),
		Secondary1 = Color3.fromRGB(24, 127, 15), Secondary2 = Color3.fromRGB(15, 81, 9), Secondary3 = Color3.fromRGB(9, 50, 6),
		Description = "Marked as dangerous. Accurate, usually." },
	{ Id = "Malachite", Name = "Malachite", Price = 0, MaterialVariant = "marble", Pattern = "rbxassetid://8018631802",
		Color = Color3.fromRGB(165, 255, 30), Main2 = Color3.fromRGB(232, 255, 198), Main3 = Color3.fromRGB(119, 198, 0),
		Secondary1 = Color3.fromRGB(82, 127, 15), Secondary2 = Color3.fromRGB(52, 81, 9), Secondary3 = Color3.fromRGB(33, 50, 6),
		Description = "Polished green stone, veined all the way through." },
	{ Id = "Timber", Name = "Timber", Price = 0, MaterialVariant = "wood", Pattern = "rbxassetid://8444119366",
		Color = Color3.fromRGB(255, 171, 87), Main2 = Color3.fromRGB(255, 244, 226), Main3 = Color3.fromRGB(196, 118, 46),
		Secondary1 = Color3.fromRGB(120, 74, 32), Secondary2 = Color3.fromRGB(82, 52, 22), Secondary3 = Color3.fromRGB(50, 32, 14),
		Description = "Real grain. Somehow still passes tech inspection." },
	-- Surface-only: these two keep whatever colours the kart already wears.
	{ Id = "Studs", Name = "Studs", Price = 0, MaterialVariant = "Small Stud", Pattern = "rbxassetid://10509831729", KeepColors = true,
		Color = Color3.fromRGB(206, 206, 212),
		Description = "Classic studs, in your kart's own colours." },
	-- Id stays "Fabricator": it is what every owned-skin save and the PriceConfig row are keyed on.
	{ Id = "Fabricator", Name = "Weld", Price = 0, MaterialVariant = "Weld", Pattern = "rbxassetid://10509843977", KeepColors = true,
		Color = Color3.fromRGB(176, 176, 182),
		Description = "Welded panels. Looks built, not bought." },
}
-- Exposed for the showcase UI to iterate.
KartShopConfig.Skins = SKINS
KartShopConfig.Prices = PRICES

-- A spray's tier, and therefore its price -- the ladder is PriceConfig.VoltsByRarity.Paints and the
-- stamp below is what applies it. The five plain colours are the starter set; everything with a
-- pattern or a material behind it climbs. Unlisted ids read Common, so a new spray costs the Common
-- price until it is listed here.
local RARITIES: { [string]: string } = {
	Crimson = "Common",
	Citrus = "Common",
	Emerald = "Common",
	Cobalt = "Common",
	Amethyst = "Common",

	Studs = "Rare",
	Fabricator = "Rare",
	Timber = "Rare",
	Hazard = "Rare",

	Error404 = "Epic",
	Slime = "Epic",
	Malachite = "Epic",
	Glacier = "Epic",

	-- Legendary is the ceiling: a spray is a colour, and Mythic is the tier the kart and ability skins
	-- are sold at. Rainbow and VIP sat there and made the top of the paint ladder read as the top of
	-- the game's.
	SugarRush = "Legendary",
	Nether = "Legendary",
	Diamond = "Legendary",
	Rainbow = "Legendary",
	VIP = "Legendary",
}
KartShopConfig.Rarities = RARITIES

function KartShopConfig.rarityOf(skinId: string?): string
	return (skinId and RARITIES[skinId]) or "Common"
end

PriceConfig.stampByRarity("Paints", SKINS, KartShopConfig.rarityOf)

-- Which role each chassis part belongs to. A multi-panel kart splits its shell over a dozen meshes
-- in a few colour families, and the MODEL already says which is which: the artist groups the panels
-- into MainColor1..3 / SecondaryColor1..3 folders. Reading the folders means a
-- new kart wraps correctly the moment it lands, with no table here to extend and no dependence on
-- what its panels happen to be called.
--
-- Anything left loose in the model (tyres, lights, nameplate, seat) has no role and is never
-- touched -- which is the artist saying those don't recolour.
local ROLE_BY_FOLDER: { [string]: Role } = {
	MainColor1 = "Main1",
	MainColor2 = "Main2",
	MainColor3 = "Main3",
	SecondaryColor1 = "Secondary1",
	SecondaryColor2 = "Secondary2",
	SecondaryColor3 = "Secondary3",
	SecondaryColor4 = "Secondary4",
}

-- Secondary4 arrived with Kart6's recolour, long after every wrap was authored, so a wrap that names
-- no colour for it FALLS BACK to Secondary3 rather than leaving that panel unpainted — an unpainted
-- panel on ~20 existing wraps is a bug, where one more shade of the neighbouring trim is a look. A
-- wrap that wants the fourth slot distinct just sets it.
local ROLE_FALLBACK: { [string]: string } = { Secondary4 = "Secondary3" }

-- The single-mesh karts predate the folders: their whole shell is one part called Body, with four
-- rims beside it. Body sits loose on the foldered karts too, so it is named here either way.
local ROLE_BY_NAME: { [string]: Role } = {
	Body = "Main1",
}

local ROLE_BY_PATTERN: { { any } } = {
	{ "^Rim", "Rim" },
}

-- Rims are the one role with no colour of its own on a wrap: they take a dark tint of the shell,
-- the look they have always had on the single-mesh karts.
local RIM_DARKEN = 0.4
local BLACK = Color3.new(0, 0, 0)

local WRAP_TEXTURE = "WrapTexture"
local DEFAULT_TEXTURE_ROLES: { Role } = { "Main1" }

-- The part's colour/material BEFORE any wrap. The garage repaints the podium kart in place rather
-- than re-placing it (GarageFocus.replaceSkin), so without a pinned base each wrap would shade off
-- the previous wrap's output and drift.
local BASE_COLOR = "_wrapBaseColor"
local BASE_MATERIAL = "_wrapBaseMaterial"
local BASE_VARIANT = "_wrapBaseVariant"
local BASE_REFLECTANCE = "_wrapBaseReflectance"

local function baseColor(part: BasePart): Color3
	local saved = part:GetAttribute(BASE_COLOR)
	if typeof(saved) == "Color3" then
		return saved
	end
	part:SetAttribute(BASE_COLOR, part.Color)
	part:SetAttribute(BASE_MATERIAL, part.Material.Name)
	part:SetAttribute(BASE_VARIANT, part.MaterialVariant)
	part:SetAttribute(BASE_REFLECTANCE, part.Reflectance)
	return part.Color
end

local function baseReflectance(part: BasePart): number
	local saved = part:GetAttribute(BASE_REFLECTANCE)
	return if typeof(saved) == "number" then saved else part.Reflectance
end

local function baseMaterial(part: BasePart): Enum.Material
	local saved = part:GetAttribute(BASE_MATERIAL)
	return (typeof(saved) == "string" and Enum.Material:FromName(saved)) or part.Material
end

local function baseVariant(part: BasePart): string
	local saved = part:GetAttribute(BASE_VARIANT)
	return if typeof(saved) == "string" then saved else part.MaterialVariant
end

local function restore(part: BasePart)
	local saved = part:GetAttribute(BASE_COLOR)
	if typeof(saved) == "Color3" then
		part.Color = saved
		part.Material = baseMaterial(part)
		part.MaterialVariant = baseVariant(part)
		part.Reflectance = baseReflectance(part)
	end
end

-- A MaterialVariant only renders while the part sits on the variant's own BaseMaterial, and it fails
-- SILENTLY otherwise -- the panel just shows plain plastic. So the base material is read off the
-- variant rather than left to whoever writes the wrap row to remember.
local variants: { [string]: MaterialVariant } = {}
local variantWarned: { [string]: boolean } = {}
-- Recursive: material packs land as a FOLDER of variants under MaterialService (the Minecraft set,
-- the Backrooms pack, Studs+, the toxic slimes), and a nested one resolves for rendering but was
-- invisible to a direct-children lookup -- so the wrap fell back to the part's old base material
-- and the variant silently did nothing.
local function findVariant(name: string): MaterialVariant?
	local cached = variants[name]
	if cached and cached.Parent then
		return cached
	end
	for _, d in MaterialService:GetDescendants() do
		if d:IsA("MaterialVariant") and d.Name == name then
			variants[name] = d
			return d
		end
	end
	return nil
end

local function variantMaterial(name: string): Enum.Material?
	local variant = findVariant(name)
	if variant then
		return variant.BaseMaterial
	end
	-- The panels still paint, just in plain plastic, and that is indistinguishable from a wrap the
	-- artist meant to look matte. Said once per name so a mis-typed variant is findable.
	if not variantWarned[name] then
		variantWarned[name] = true
		warn(string.format("[KartShopConfig] wrap names MaterialVariant %q, which is not in MaterialService", name))
	end
	return nil
end

local function roleOf(part: BasePart, model: Model): Role?
	local tagged = part:GetAttribute("PaintRole")
	if typeof(tagged) == "string" then
		return if tagged == "None" then nil else tagged :: any
	end
	local ancestor: Instance? = part.Parent
	while ancestor and ancestor ~= model do
		local byFolder = ROLE_BY_FOLDER[ancestor.Name]
		if byFolder then
			return byFolder
		end
		ancestor = ancestor.Parent
	end
	local byName = ROLE_BY_NAME[part.Name]
	if byName then
		return byName
	end
	for _, rule in ROLE_BY_PATTERN do
		if part.Name:match(rule[1]) then
			return rule[2]
		end
	end
	return nil
end

-- The wrap colour, re-shaded to sit where `base` sat relative to the brightest part of its role.
-- Ratios, not offsets: a panel authored at half the shell's brightness stays half as bright in
-- every wrap, which is what keeps a multi-panel kart looking modelled instead of flat.
local function shade(target: Color3, base: Color3, ref: Color3): Color3
	local th, ts, tv = target:ToHSV()
	local _, bs, bv = base:ToHSV()
	local _, rs, rv = ref:ToHSV()
	local s = if rs > 0.02 then math.clamp(ts * (bs / rs), 0, 1) else ts
	local v = if rv > 0.02 then math.clamp(tv * (bv / rv), 0, 1) else tv
	return Color3.fromHSV(th, s, v)
end

-- A Decal/Texture sitting ON a roled panel is part of that panel's paint, not art of its own: the
-- spray can's sleeve is a flat colour under a gradient decal, and leaving the decal at its authored
-- grey left every wrap grey from the waist down. A decal that is genuinely artwork (a logo, a rainbow
-- print) opts out with PaintRole = "None" on the decal itself.
--
-- It darkens toward the wrap's OWN shadow rather than toward black or a neutral: how far is the ratio
-- the artist authored (the can's grey is 0.41 of its white sleeve), and where to is the darkest
-- colour the wrap paints. That keeps the shading inside the palette — the hand-tinted reference cans
-- in Workspace.UpdatedSprays are all a desaturated, deeper version of their own sleeve, which lerping
-- toward a neutral cannot produce.
local BASE_DECAL_COLOR = "_wrapBaseColor3"

local function value(c: Color3): number
	local _, _, v = c:ToHSV()
	return v
end

local function skinOverlays(part: BasePart, target: Color3?, ref: Color3?, shadow: Color3?)
	for _, d in part:GetChildren() do
		if not (d:IsA("Decal") or d:IsA("Texture")) or d:GetAttribute("PaintRole") == "None" then
			continue
		end
		local base = d:GetAttribute(BASE_DECAL_COLOR)
		if typeof(base) ~= "Color3" then
			base = d.Color3
			d:SetAttribute(BASE_DECAL_COLOR, base)
		end
		if not (target and ref) then
			d.Color3 = base :: Color3
			continue
		end
		local refV = value(ref)
		local keep = if refV > 0.02 then math.clamp(value(base :: Color3) / refV, 0, 1) else 1
		d.Color3 = target:Lerp(shadow or BLACK, 1 - keep)
	end
end

local function clearWrapTexture(part: BasePart)
	local existing = part:FindFirstChild(WRAP_TEXTURE)
	if existing then
		existing:Destroy()
	end
end

function KartShopConfig.priceOf(kartId: string): number?
	return PRICES[kartId]
end

-- SPECIAL karts: not part of the numbered roster and not for sale at any price. Owned only by the
-- listed UserIds, who are granted them on join.
--
-- This exists because "unpriced" already means "free to everyone" here (see isFreeKart), so a
-- special kart with no price would be handed to the whole server. The parallel mechanism for skins
-- is KartSkinConfig.Owners; this is the kart-side twin, deliberately the same shape.
--
-- Like the skin version, NOT AdminAuth: that returns true for everyone in Studio, and these are
-- personal.
local SPECIAL: { [string]: { number } } = {
	Tank = { 4859807019, 240209010, 5662903226, 158174020, 593445707, 7425117907 },
	Skate = { 4859807019, 240209010, 5662903226, 158174020, 593445707, 7425117907 },
	ShoppingKart = { 4859807019, 240209010, 5662903226, 158174020, 593445707, 7425117907 },
}

KartShopConfig.SpecialKarts = SPECIAL

-- A special kart is never free even though it has no price -- it isn't purchasable at all.
function KartShopConfig.isSpecialKart(kartId: string): boolean
	return SPECIAL[kartId] ~= nil
end

-- Is this player one of the ids a special kart belongs to?
function KartShopConfig.isInnateKart(kartId: string, userId: number): boolean
	local owners = SPECIAL[kartId]
	if not owners then
		return false
	end
	return table.find(owners, userId) ~= nil
end

-- Every special kart `userId` starts with. Used by the join-time grant.
function KartShopConfig.innateKartIds(userId: number): { string }
	local out: { string } = {}
	for kartId, owners in SPECIAL do
		if table.find(owners, userId) then
			table.insert(out, kartId)
		end
	end
	table.sort(out)
	return out
end

function KartShopConfig.isFreeKart(kartId: string): boolean
	return PRICES[kartId] == nil and SPECIAL[kartId] == nil
end

function KartShopConfig.skinById(skinId: string): Skin?
	for _, skin in SKINS do
		if skin.Id == skinId then
			return skin
		end
	end
	return nil
end

-- Every colour a wrap actually puts on a kart, shell first, in the order the roles are painted.
-- Near-duplicates are dropped: half the catalogue repeats a colour across two roles, and a caller
-- spreading these over something (the garage's spray, a gradient) wants the DISTINCT ones.
-- A KeepColors wrap paints no colour at all, so it answers with its swatch alone.
function KartShopConfig.paletteOf(skin: Skin?): { Color3 }
	if not skin then
		return {}
	end
	if skin.KeepColors then
		return { skin.Color }
	end
	local out: { Color3 } = {}
	for _, c in { skin.Color, skin.Main2, skin.Main3, skin.Secondary1, skin.Secondary2, skin.Secondary3, skin.Secondary4 } do
		if not c then
			continue
		end
		local seen = false
		for _, had in out do
			if math.abs(had.R - c.R) + math.abs(had.G - c.G) + math.abs(had.B - c.B) < 0.06 then
				seen = true
				break
			end
		end
		if not seen then
			table.insert(out, c)
		end
	end
	return out
end

-- The wrap's PATTERN as a plain image, for anything that wants to show the wrap outside of a kart
-- panel. A wrap that is colour alone answers nil.
--
-- `Pattern` is copied from the MaterialVariant by hand and is NOT read off it at runtime:
-- `MaterialVariant.ColorMap` is plugin-security, so a game script that touches it throws
-- "cannot read 'ColorMap' (lacking capability Plugin)" and takes its caller down. Read it once in the
-- command bar when adding a wrap and paste the id into the row.
function KartShopConfig.patternOf(skin: Skin?): string?
	if not skin then
		return nil
	end
	return if skin.Texture then skin.Texture.Id else skin.Pattern
end

-- Wrap a kart model. nil / "Default" / an unknown id puts the kart back to its authored look.
function KartShopConfig.applySkin(model: Model, skinId: string?)
	local skin = if skinId and skinId ~= "" and skinId ~= "Default"
		then KartShopConfig.skinById(skinId)
		else nil

	local byRole: { [string]: { BasePart } } = {}
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			local role = roleOf(d, model)
			if role then
				local bucket = byRole[role]
				if bucket then
					table.insert(bucket, d)
				else
					byRole[role] = { d }
				end
			end
		end
	end

	-- A KeepColors wrap is a SURFACE, not a livery: it dresses every roled panel with its material but
	-- leaves the kart's own paint alone, so each kart keeps its identity and only the finish changes.
	-- Its `Color` is then the garage swatch only and is never written to the model.
	local keepColors = skin ~= nil and skin.KeepColors == true

	local colors: { [string]: Color3? } = {}
	if skin and not keepColors then
		colors.Main1 = skin.Color
		colors.Main2 = skin.Main2
		colors.Main3 = skin.Main3
		colors.Secondary1 = skin.Secondary1
		colors.Secondary2 = skin.Secondary2
		colors.Secondary3 = skin.Secondary3
		colors.Secondary4 = skin.Secondary4 or skin.Secondary3
		colors.Rim = skin.Color:Lerp(BLACK, RIM_DARKEN)
	end

	local shadow: Color3? = nil
	for _, c in colors do
		if c and (not shadow or value(c) < value(shadow)) then
			shadow = c
		end
	end

	for role, parts in byRole do
		local target = colors[role]
		local ref, refV = nil :: Color3?, -1
		if target then
			for _, part in parts do
				local base = baseColor(part)
				local _, _, v = base:ToHSV()
				if v > refV then
					ref, refV = base, v
				end
			end
		end
		for _, part in parts do
			clearWrapTexture(part)
			if not skin or (not keepColors and not (target and ref)) then
				restore(part)
				skinOverlays(part, nil, nil)
				continue
			end
			-- Pins colour/material/variant/reflectance on first touch. Called even when the colour is
			-- being left alone, or a KeepColors wrap would have nothing to restore FROM on Default.
			local base = baseColor(part)
			if keepColors then
				-- The kart's OWN colour, not whatever is on it right now: switching Cobalt -> Studded has
				-- to land on the factory paint, or a surface wrap would inherit the last livery.
				part.Color = base
			else
				part.Color = shade(target :: Color3, base, ref :: Color3)
			end
			skinOverlays(part, if keepColors then nil else target, ref, shadow)
			-- A variant dresses EVERY panel the wrap paints (that's what makes a finish read as one
			-- material); plain `Material` stays the shell's alone, which is what Midnight and Gold want.
			-- Same fallback as the colour: a wrap that dresses Secondary3 in metal means the trim, and
			-- the fourth slot is trim it was authored before.
			local roleMaterial = skin.RoleMaterial
				and (skin.RoleMaterial[role :: any] or skin.RoleMaterial[ROLE_FALLBACK[role] :: any])
			if roleMaterial then
				-- A plain material and a variant are mutually exclusive on a part, so naming one here
				-- clears any variant this panel was wearing from the previous wrap.
				part.Material = roleMaterial
				part.MaterialVariant = ""
			elseif skin.MaterialVariant then
				part.Material = skin.Material or variantMaterial(skin.MaterialVariant) or baseMaterial(part)
				part.MaterialVariant = skin.MaterialVariant
			else
				-- Written every time, not only for Main1: coming OFF a variant wrap these panels are
				-- still wearing that variant's base material, and a wrap that never mentions materials
				-- would leave them on it.
				part.MaterialVariant = baseVariant(part)
				part.Material = if role == "Main1" then skin.Material or baseMaterial(part) else baseMaterial(part)
			end
			part.Reflectance = skin.Reflectance or baseReflectance(part)
		end
	end

	local texture = skin and skin.Texture
	if texture and texture.Id ~= "" then
		for _, role in texture.Roles or DEFAULT_TEXTURE_ROLES do
			for _, part in byRole[role] or {} do
				local surface = Instance.new("SurfaceAppearance")
				surface.Name = WRAP_TEXTURE
				surface.ColorMap = texture.Id
				surface.NormalMap = texture.NormalMap or ""
				surface.MetalnessMap = texture.MetalnessMap or ""
				surface.RoughnessMap = texture.RoughnessMap or ""
				surface.AlphaMode = if texture.Opaque then Enum.AlphaMode.Transparency else Enum.AlphaMode.Overlay
				surface.Parent = part
			end
		end
	end
end

-- Wrap a SPRAY CAN. Everything applySkin does, plus the one thing the can needs that a kart does not:
-- a KeepColors wrap paints no colour, and where a kart then keeps its own paint, the can would keep
-- the TEMPLATE's — a white sleeve with a near-black cap and nozzle, on which a studded or welded
-- finish is invisible. Priming it in the wrap's swatch first makes the can's "own colour" the wrap,
-- so the surface reads on every part.
--
-- Use this, not applySkin, for anything that shows a wrap AS a can: the shop tile, the buy spray, the
-- prize wheel.
function KartShopConfig.dressSprayCan(can: Model, skinId: string?)
	local skin = if skinId then KartShopConfig.skinById(skinId) else nil
	if skin and skin.KeepColors then
		for _, d in can:GetDescendants() do
			if d:IsA("BasePart") then
				d.Color = skin.Color
			end
		end
	end
	KartShopConfig.applySkin(can, skinId)
end

return KartShopConfig
