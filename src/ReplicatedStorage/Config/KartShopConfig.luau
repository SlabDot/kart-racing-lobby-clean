--@title: KartShopConfig
--[[@description:
	Economy for the Kart showcase: buy prices for the locked karts, and a shared set of
	cosmetic wraps available on every kart. A wrap repaints by ROLE, read off the artist's own
	MainColor1/MainColor2/SecondaryColor1/SecondaryColor2 folders (plus an optional pattern
	texture), so a multi-panel kart changes everywhere rather than on one part (applySkin). The
	implicit "Default" wrap is the kart's original look and is free. Used by KartShopService
	(server validation), the garage (UI + preview), and KartService spawn. Prices are in
	Volts (the Coins currency).
]]

local PriceConfig = require(script.Parent.PriceConfig)

local KartShopConfig = {}

export type Role = "Main1" | "Main2" | "Secondary1" | "Secondary2" | "Rim"

export type WrapTexture = {
	Id: string,
	Roles: { Role }?, -- defaults to Main1 alone
	Opaque: boolean?, -- true = the pattern hides the wrap colour instead of tinting through it
}

export type Skin = {
	Id: string,
	Name: string,
	Price: number,
	Color: Color3, -- Main1: the shell, and the colour the garage swatch shows
	Main2: Color3?,
	Secondary1: Color3?,
	Secondary2: Color3?,
	Material: Enum.Material?,
	Texture: WrapTexture?,
	Description: string?, -- flavour line for the garage card; falls back to the kart's own
}

-- Buy price per kart. Karts not listed are free (owned from the start) -- the numbers live in
-- PriceConfig, and this is that same table rather than a copy of it.
local PRICES: { [string]: number } = PriceConfig.Volts.Karts

-- One shared palette offered on every kart (keeps the catalog DRY). "Default" is implicit.
-- Price is stamped from PriceConfig below, so it is absent here on purpose.
local SKINS: { Skin } = {
	{ Id = "Crimson", Name = "Crimson", Price = 0,
		Color = Color3.fromRGB(200, 45, 55), Main2 = Color3.fromRGB(238, 238, 244), Secondary1 = Color3.fromRGB(48, 48, 54),
		Description = "Race red. The colour everyone assumes is fastest." },
	{ Id = "Ocean", Name = "Ocean", Price = 0,
		Color = Color3.fromRGB(40, 130, 215), Main2 = Color3.fromRGB(224, 240, 255), Secondary1 = Color3.fromRGB(20, 58, 98),
		Description = "Deep blue with a glossy sheen, like it just came out of the rain." },
	{ Id = "Slime", Name = "Slime", Price = 0,
		Color = Color3.fromRGB(120, 210, 70), Main2 = Color3.fromRGB(228, 252, 130), Secondary1 = Color3.fromRGB(38, 74, 32),
		Description = "Toxic green. Looks like it should be dripping." },
	{ Id = "Bubblegum", Name = "Bubblegum", Price = 0,
		Color = Color3.fromRGB(245, 120, 200), Main2 = Color3.fromRGB(255, 236, 246), Secondary1 = Color3.fromRGB(122, 40, 96),
		Description = "Loud pink, zero subtlety. That's the point." },
	{ Id = "Midnight", Name = "Midnight", Price = 0, Material = Enum.Material.Metal,
		Color = Color3.fromRGB(35, 40, 75), Main2 = Color3.fromRGB(152, 162, 192), Secondary1 = Color3.fromRGB(88, 110, 182),
		Description = "Brushed metal in almost black. Reads as expensive." },
	{ Id = "Gold", Name = "Gold", Price = 0, Material = Enum.Material.Metal,
		Color = Color3.fromRGB(232, 190, 60), Main2 = Color3.fromRGB(255, 242, 188), Secondary1 = Color3.fromRGB(92, 70, 22),
		Description = "Polished gold. Subtlety was never the plan." },
}
PriceConfig.stampPrices("Paints", SKINS)

-- Exposed for the showcase UI to iterate.
KartShopConfig.Skins = SKINS
KartShopConfig.Prices = PRICES

-- Which role each chassis part belongs to. A multi-panel kart splits its shell over a dozen meshes
-- in a few colour families, and the MODEL already says which is which: the artist groups the panels
-- into MainColor1/MainColor2/SecondaryColor1/SecondaryColor2 folders. Reading the folders means a
-- new kart wraps correctly the moment it lands, with no table here to extend and no dependence on
-- what its panels happen to be called.
--
-- Anything left loose in the model (tyres, lights, nameplate, seat) has no role and is never
-- touched -- which is the artist saying those don't recolour.
local ROLE_BY_FOLDER: { [string]: Role } = {
	MainColor1 = "Main1",
	MainColor2 = "Main2",
	SecondaryColor1 = "Secondary1",
	SecondaryColor2 = "Secondary2",
}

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

local function baseColor(part: BasePart): Color3
	local saved = part:GetAttribute(BASE_COLOR)
	if typeof(saved) == "Color3" then
		return saved
	end
	part:SetAttribute(BASE_COLOR, part.Color)
	part:SetAttribute(BASE_MATERIAL, part.Material.Name)
	return part.Color
end

local function baseMaterial(part: BasePart): Enum.Material
	local saved = part:GetAttribute(BASE_MATERIAL)
	return (typeof(saved) == "string" and Enum.Material:FromName(saved)) or part.Material
end

local function restore(part: BasePart)
	local saved = part:GetAttribute(BASE_COLOR)
	if typeof(saved) == "Color3" then
		part.Color = saved
		part.Material = baseMaterial(part)
	end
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

	local colors: { [string]: Color3? } = {}
	if skin then
		colors.Main1 = skin.Color
		colors.Main2 = skin.Main2
		colors.Secondary1 = skin.Secondary1
		colors.Secondary2 = skin.Secondary2
		colors.Rim = skin.Color:Lerp(BLACK, RIM_DARKEN)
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
			if not (target and ref) then
				restore(part)
				continue
			end
			part.Color = shade(target, baseColor(part), ref)
			if role == "Main1" then
				part.Material = skin.Material or baseMaterial(part)
			end
		end
	end

	local texture = skin and skin.Texture
	if texture and texture.Id ~= "" then
		for _, role in texture.Roles or DEFAULT_TEXTURE_ROLES do
			for _, part in byRole[role] or {} do
				local surface = Instance.new("SurfaceAppearance")
				surface.Name = WRAP_TEXTURE
				surface.ColorMap = texture.Id
				surface.AlphaMode = if texture.Opaque then Enum.AlphaMode.Transparency else Enum.AlphaMode.Overlay
				surface.Parent = part
			end
		end
	end
end

return KartShopConfig
