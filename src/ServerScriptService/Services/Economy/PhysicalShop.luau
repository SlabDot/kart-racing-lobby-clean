-- Drill purchases, equip, and Mythic gamepass entitlement scan.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MarketplaceService = game:GetService("MarketplaceService")
local Debris = game:GetService("Debris")
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local EconomyConfig = require(ReplicatedStorage.Shared.Config.EconomyConfig)

local PhysicalShop = {}

local MYTHIC_GAMEPASS_ID = 1823084792
local PURCHASE_SFX_ID = "rbxassetid://125405090786797"

local buyEvent
local equipEvent

local function grantDrill(player, modelName)
	local owned = player:FindFirstChild("OwnedDrills")
	if not owned then return false end
	if owned:FindFirstChild(modelName) then return false end
	local v = Instance.new("BoolValue"); v.Name = modelName; v.Parent = owned
	return true
end

local function onBuy(player, itemName, expectedPrice, modelName)
	if player:FindFirstChild("OwnedDrills") and player.OwnedDrills:FindFirstChild(modelName) then return end
	local leaderstats = player:FindFirstChild("leaderstats")
	local cash = leaderstats and leaderstats:FindFirstChild("Cash")
	if not (cash and cash.Value >= expectedPrice) then return end

	cash.Value -= expectedPrice
	if not grantDrill(player, modelName) then return end
	print(string.format("[PhysicalShop] %s bought %s for $%d", player.Name, itemName, expectedPrice))

	local char = player.Character
	if char and char:FindFirstChild("Head") then
		local sfx = Instance.new("Sound")
		sfx.SoundId = PURCHASE_SFX_ID
		sfx.Parent = char.Head
		sfx:Play()
		Debris:AddItem(sfx, 3)
	end
end

local function onEquip(player, modelName)
	local owned = player:FindFirstChild("OwnedDrills")
	if not (owned and owned:FindFirstChild(modelName)) then return end
	local equipped = player:FindFirstChild("EquippedDrill")
	local upgrades = player:FindFirstChild("Upgrades")
	if not (equipped and upgrades) then return end

	equipped.Value = modelName
	local multi = upgrades:FindFirstChild("DrillMultiplier")
	if multi then multi.Value = EconomyConfig.DrillMultipliers[modelName] or 1 end
	print(string.format("[PhysicalShop] %s equipped %s", player.Name, modelName))
end

local function scanGamepassesOnJoin(player)
	local owned = player:WaitForChild("OwnedDrills", 10)
	if not owned then return end

	local ownsPass = false
	pcall(function()
		ownsPass = MarketplaceService:UserOwnsGamePassAsync(player.UserId, MYTHIC_GAMEPASS_ID)
	end)
	if ownsPass and not owned:FindFirstChild("DrillVehicle_MythicBit") then
		grantDrill(player, "DrillVehicle_MythicBit")
		print("[PhysicalShop] Granted Mythic Drill on entitlement scan: " .. player.Name)
	end
end

function PhysicalShop.Init()
	buyEvent = Remotes.BuyPhysicalItemEvent
	equipEvent = Remotes.EquipDrillEvent
end

function PhysicalShop.Start()
	if buyEvent then buyEvent.OnServerEvent:Connect(onBuy) end
	if equipEvent then equipEvent.OnServerEvent:Connect(onEquip) end

	MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player, gamePassId, wasPurchased)
		if gamePassId == MYTHIC_GAMEPASS_ID and wasPurchased then
			grantDrill(player, "DrillVehicle_MythicBit")
		end
	end)

	Players.PlayerAdded:Connect(scanGamepassesOnJoin)
	for _, p in ipairs(Players:GetPlayers()) do task.spawn(scanGamepassesOnJoin, p) end
end

return PhysicalShop
