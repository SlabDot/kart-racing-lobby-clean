--@title: KartShopConfig
--[[@description:
	Economy for the Kart showcase: buy prices for the locked karts, and a shared set of
	cosmetic colour skins available on every kart. A skin recolours the chassis Body + Rims
	(applySkin); the implicit "Default" skin (no entry) is the kart's original colours and is
	free. Used by KartShopService (server validation), KartShowcaseController (UI + preview),
	and KartService spawn (applies the equipped skin to the real kart). Prices are in Volts
	(the Coins currency).
]]

local PriceConfig = require(script.Parent.PriceConfig)

local KartShopConfig = {}

export type Skin = {
	Id: string,
	Name: string,
	Price: number,
	Color: Color3,
	Material: Enum.Material?,
	Description: string?, -- flavour line for the garage card; falls back to the kart's own
}

-- Buy price per kart. Karts not listed are free (owned from the start) -- the numbers live in
-- PriceConfig, and this is that same table rather than a copy of it.
local PRICES: { [string]: number } = PriceConfig.Volts.Karts

-- One shared palette offered on every kart (keeps the catalog DRY). "Default" is implicit.
-- Price is stamped from PriceConfig below, so it is absent here on purpose.
local SKINS: { Skin } = {
	{ Id = "Crimson", Name = "Crimson", Price = 0, Color = Color3.fromRGB(200, 45, 55),
		Description = "Race red. The colour everyone assumes is fastest." },
	{ Id = "Ocean", Name = "Ocean", Price = 0, Color = Color3.fromRGB(40, 130, 215),
		Description = "Deep blue with a glossy sheen, like it just came out of the rain." },
	{ Id = "Slime", Name = "Slime", Price = 0, Color = Color3.fromRGB(120, 210, 70),
		Description = "Toxic green. Looks like it should be dripping." },
	{ Id = "Bubblegum", Name = "Bubblegum", Price = 0, Color = Color3.fromRGB(245, 120, 200),
		Description = "Loud pink, zero subtlety. That's the point." },
	{ Id = "Midnight", Name = "Midnight", Price = 0, Color = Color3.fromRGB(35, 40, 75), Material = Enum.Material.Metal,
		Description = "Brushed metal in almost black. Reads as expensive." },
	{ Id = "Gold", Name = "Gold", Price = 0, Color = Color3.fromRGB(232, 190, 60), Material = Enum.Material.Metal,
		Description = "Polished gold. Subtlety was never the plan." },
}
PriceConfig.stampPrices("Paints", SKINS)

-- Exposed for the showcase UI to iterate.
KartShopConfig.Skins = SKINS
KartShopConfig.Prices = PRICES

function KartShopConfig.priceOf(kartId: string): number?
	return PRICES[kartId]
end

function KartShopConfig.isFreeKart(kartId: string): boolean
	return PRICES[kartId] == nil
end

function KartShopConfig.skinById(skinId: string): Skin?
	for _, skin in SKINS do
		if skin.Id == skinId then
			return skin
		end
	end
	return nil
end

-- Recolour a kart model's chassis to a skin. nil / "Default" = leave the original colours
-- (a freshly cloned template already shows them). Rims take a darker tint of the body colour.
function KartShopConfig.applySkin(model: Model, skinId: string?)
	if not skinId or skinId == "" or skinId == "Default" then
		return
	end
	local skin = KartShopConfig.skinById(skinId)
	if not skin then
		return
	end
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			if d.Name == "Body" then
				d.Color = skin.Color
				if skin.Material then
					d.Material = skin.Material
				end
			elseif d.Name:match("^Rim") then
				d.Color = skin.Color:Lerp(Color3.new(0, 0, 0), 0.4)
			end
		end
	end
end

return KartShopConfig
