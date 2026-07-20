--@title: KartShopConfig
--[[@description:
	Economy for the Kart showcase: buy prices for the locked karts, and a shared set of
	cosmetic colour skins available on every kart. A skin recolours the chassis Body + Rims
	(applySkin); the implicit "Default" skin (no entry) is the kart's original colours and is
	free. Used by KartShopService (server validation), KartShowcaseController (UI + preview),
	and KartService spawn (applies the equipped skin to the real kart). Prices are in Volts
	(the Coins currency).
]]

local KartShopConfig = {}

export type Skin = {
	Id: string,
	Name: string,
	Price: number,
	Color: Color3,
	Material: Enum.Material?,
}

-- Buy price per kart. Karts not listed here are free (owned from the start).
-- Kart5 "Octane" is deliberately absent — it's the starter kart granted on first join.
local PRICES: { [string]: number } = {
	Kart1 = 250,
	Kart2 = 400,
	Kart3 = 900,
	Kart4 = 1600,
	Kart6 = 4000,
	Kart7 = 6500,
	-- There is no Kart8 kart — that model is Kart5's Legendary "Hypekat" skin (see KartSkinConfig).
}

-- One shared palette offered on every kart (keeps the catalog DRY). "Default" is implicit.
local SKINS: { Skin } = {
	{ Id = "Crimson", Name = "Crimson", Price = 300, Color = Color3.fromRGB(200, 45, 55) },
	{ Id = "Ocean", Name = "Ocean", Price = 300, Color = Color3.fromRGB(40, 130, 215) },
	{ Id = "Slime", Name = "Slime", Price = 500, Color = Color3.fromRGB(120, 210, 70) },
	{ Id = "Bubblegum", Name = "Bubblegum", Price = 800, Color = Color3.fromRGB(245, 120, 200) },
	{ Id = "Midnight", Name = "Midnight", Price = 1200, Color = Color3.fromRGB(35, 40, 75), Material = Enum.Material.Metal },
	{ Id = "Gold", Name = "Gold", Price = 2500, Color = Color3.fromRGB(232, 190, 60), Material = Enum.Material.Metal },
}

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
