--!strict
--@title: AbilityIconSheetPreview
--[[@description:
	TEMPORARY art trial. Repaints the ability, ability-skin, kart and kart-skin icons already on screen
	by cutting them out of five proposed sheets, so the set can be judged in place instead of one
	upload at a time.

	Nothing requires this module and no icon call site knows it exists: it sweeps the screen and
	rewrites the ImageLabels itself, which is what makes it a delete-one-file rollback. Flip the
	Workspace attribute "AbilityIconSheet" to false to A/B against the uploaded icons live.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local ContentProvider = game:GetService("ContentProvider")

local Config = ReplicatedStorage:WaitForChild("Config")
local AbilityConfigs = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Abilities"))
local AbilitySkinConfig = require(Config:WaitForChild("AbilitySkinConfig"))
local KartSkinConfig = require(Config:WaitForChild("KartSkinConfig"))
local KartConfigs = require(ReplicatedStorage.Scripts:WaitForChild("Kart"):WaitForChild("Config"):WaitForChild("KartConfigs"))

local AbilityIconSheetPreview = {}

local FLAG = "AbilityIconSheet"

local SQUARE = Vector2.new(256, 256)
-- The kart-skin sheet is the odd one out: two columns of 512-wide cells, so a 256 cut lands mid-kart.
local WIDE = Vector2.new(512, 256)

local ABILITIES = { asset = "rbxassetid://108454814965841", cell = SQUARE }
local ABILITY_SKINS = { asset = "rbxassetid://122421248944554", cell = SQUARE }
local KARTS = { asset = "rbxassetid://126798735855421", cell = SQUARE }
local KART_SKINS = { asset = "rbxassetid://113206056631677", cell = WIDE }
local SPECIALS = { asset = "rbxassetid://125665243426060", cell = SQUARE }

-- Cell coordinates, {column, row} from the top-left, zero-based.
--
-- Off the ability sheet: the parked roster (CloneCar, SmokeScreen, CutTheBrakes, FreakyFriday,
-- OilSpill, Shockwave, SpikeStrip) and the emoji-only admin set.
local ABILITY_CELLS: { [string]: { number } } = {
	TNTDrop = { 0, 0 },
	Rocket = { 1, 0 },
	SlimeThrow = { 2, 0 },
	Shield = { 3, 0 },
	Jump = { 0, 1 },
	Magnetizer = { 1, 1 },
	UFO = { 2, 1 },
	TripMine = { 3, 1 },
	BlackHole = { 0, 2 },
	Invisibility = { 1, 2 },
	GiantMode = { 2, 2 },
	DiscoFever = { 3, 2 },
	BEWARE = { 0, 3 },
	BalloonBoost = { 1, 3 },
	MiniMode = { 2, 3 },
	NitroBoost = { 3, 3 },
}

local ABILITY_SKIN_CELLS: { [string]: { number } } = {
	DiscoFever_Sun = { 0, 0 },
	Shield_Aegis = { 1, 0 },
	Jump_Chopper = { 2, 0 },
	Rocket_Wingman = { 3, 0 },
	Shield_Crimson = { 0, 1 },
	BEWARE_Industrial = { 1, 1 },
	BlackHole_Singularity = { 2, 1 },
	BlackHole_Tornado = { 3, 1 },
	SlimeThrow_Tomato = { 0, 2 },
	Magnetizer_Voidpull = { 1, 2 },
	UFO_Mothership = { 2, 2 },
	BalloonBoost_Paraglider = { 3, 2 },
	TNTDrop_TimeBomb = { 0, 3 },
	NitroBoost_Blue = { 1, 3 },
}

local KART_CELLS: { [string]: { number } } = {
	Kart2 = { 0, 0 }, -- ATV
	Kart7 = { 1, 0 }, -- Truck
	Kart1 = { 0, 1 }, -- Toy Car
	Kart4 = { 1, 1 }, -- Formula Car
	Kart5 = { 0, 2 }, -- Octane
	Kart3 = { 1, 2 }, -- Golf Kart
	Kart6 = { 0, 3 }, -- Super Car
}

local KART_SKIN_CELLS: { [string]: { number } } = {
	Kart7_RoadHog = { 0, 0 },
	Kart2_Voltquad = { 1, 0 },
	Kart1_HoverKart = { 0, 1 },
	Kart5_HotShot = { 1, 1 },
	Kart3_Ambulance = { 0, 2 },
	Kart6_Hypercar = { 1, 2 },
	Kart4_ApexGT = { 0, 3 },
}

-- Tank and Skate are the allowlist karts; the rest of this sheet is skins.
local SPECIAL_KART_SKIN_CELLS: { [string]: { number } } = {
	Kart5_Slime = { 0, 0 },
	Kart5_VIP = { 1, 0 },
	Kart4_BananaDenis = { 0, 2 },
	Kart6_ShadowDrifter = { 1, 2 },
}

local SPECIAL_KART_CELLS: { [string]: { number } } = {
	Tank = { 0, 1 },
	Skate = { 1, 1 },
}

-- Keyed by the asset the icon is wearing RIGHT NOW, which is the only thing a sweep can recognise: the
-- call sites all write the config's own Image/Icon straight onto a label, so that string is the
-- fingerprint. A skin with no icon of its own inherits its parent's and is covered by that entry.
type Swap = { asset: string, offset: Vector2, cell: Vector2 }

local swaps: { [string]: Swap } = {}

local function claim(current: any, sheet: { asset: string, cell: Vector2 }, cell: { number })
	if type(current) == "string" and current ~= "" then
		swaps[current] = {
			asset = sheet.asset,
			offset = Vector2.new(cell[1] * sheet.cell.X, cell[2] * sheet.cell.Y),
			cell = sheet.cell,
		}
	end
end

local function abilityImage(id: string): any
	local cfg = AbilityConfigs.get(id)
	return cfg and cfg.Image
end

local function abilitySkinIcon(id: string): any
	local skin = AbilitySkinConfig.findSkin(id)
	return skin and skin.Icon
end

local function kartImage(id: string): any
	local descriptor = KartConfigs.descriptorOf(id)
	return descriptor and descriptor.Image
end

local function kartSkinIcon(id: string): any
	local skin = KartSkinConfig.findSkin(id)
	return skin and skin.Icon
end

for id, cell in ABILITY_CELLS do
	claim(abilityImage(id), ABILITIES, cell)
end
for id, cell in ABILITY_SKIN_CELLS do
	claim(abilitySkinIcon(id), ABILITY_SKINS, cell)
end
for id, cell in KART_CELLS do
	claim(kartImage(id), KARTS, cell)
end
for id, cell in KART_SKIN_CELLS do
	claim(kartSkinIcon(id), KART_SKINS, cell)
end
for id, cell in SPECIAL_KART_SKIN_CELLS do
	claim(kartSkinIcon(id), SPECIALS, cell)
end
for id, cell in SPECIAL_KART_CELLS do
	claim(kartImage(id), SPECIALS, cell)
end

local SWEEP = 0.75
local WORLD_EVERY = 4 -- sweeps between passes over the world SurfaceGuis (shop stands, pedestals)

local function repaint(inst: Instance)
	if not (inst:IsA("ImageLabel") or inst:IsA("ImageButton")) then
		return
	end
	local swap = swaps[(inst :: any).Image]
	if not swap then
		return
	end
	local image = inst :: any
	image.ImageRectOffset = swap.offset
	image.ImageRectSize = swap.cell
	image.Image = swap.asset
end

local function sweep(root: Instance)
	for _, d in root:GetDescendants() do
		repaint(d)
	end
end

-- AssetPreload warms the per-item icons, which are exactly the ids this replaces, so the sheets would
-- otherwise be the one cold fetch left: five images behind every icon in the game, popping in on the
-- first panel that opens. Off the Start thread -- a preload is a network wait and the boot can't hold
-- on one.
local function warmSheets()
	task.spawn(function()
		local urls = {}
		for _, sheet in { ABILITIES, ABILITY_SKINS, KARTS, KART_SKINS, SPECIALS } do
			table.insert(urls, sheet.asset)
		end
		pcall(ContentProvider.PreloadAsync, ContentProvider, urls)
	end)
end

function AbilityIconSheetPreview:Start()
	if next(swaps) == nil then
		return
	end
	if workspace:GetAttribute(FLAG) == nil then
		workspace:SetAttribute(FLAG, true)
	end
	warmSheets()
	task.spawn(function()
		local pass = 0
		while true do
			task.wait(SWEEP)
			if workspace:GetAttribute(FLAG) ~= false then
				local gui = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
				if gui then
					sweep(gui)
				end
				pass += 1
				if pass % WORLD_EVERY == 0 then
					sweep(workspace)
				end
			end
		end
	end)
end

return AbilityIconSheetPreview
