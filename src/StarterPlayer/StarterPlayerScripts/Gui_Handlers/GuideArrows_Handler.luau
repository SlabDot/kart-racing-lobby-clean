local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer

-- Game Services
local NameTagService_Client = require(game.ReplicatedStorage.Services.PlayerServices.NameTagService_Client)
local CashService_Client = require(game.ReplicatedStorage.Services.PlayerServices.CashService_Client)
local WinsService_Client = require(game.ReplicatedStorage.Services.PlayerServices.WinsService_Client)

-- Chair Services
local KeyService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.KeyService_Client)
local ChairEquipService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairEquipService_Client)
local ChairCollectionService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairCollectionService_Client)

-- Stats
local GoldTableStatsService_Client = require(game.ReplicatedStorage.Services.PlayerServices.GoldTableStatsService_Client)

-- PlayerScripts
local PlayerScripts = LocalPlayer:WaitForChild("PlayerScripts")

-- Handlers
local NameTag_Shop_Handler = require(PlayerScripts.Shop_Handlers.NameTag_Shop_Handler)
local NameTagModels_Handler = require(PlayerScripts.Shop_Handlers.NameTagModels_Handler)
local ChairShopModel_Handler = require(PlayerScripts.Shop_Handlers.ChairShopModel_Handler)

-- Reference
local GuideArrowsTemplate = game.ReplicatedStorage.UI.GuideArrows
local GoldGameTable_B = nil
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Variables
local GuideArrows = nil
local Beam = nil

local function InitializeVariables()
	GuideArrows = GuideArrowsTemplate:Clone()
	GuideArrows.Parent = workspace
	Beam = GuideArrows:FindFirstChild("Beam")
	
	GoldGameTable_B = workspace:FindFirstChild("GoldGameTable_B", true)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function GetHRP(player)
	local character = player.Character
	if character then
		return character:FindFirstChild("HumanoidRootPart")
	end
	return nil
end


local function SetTarget(Target)
	if not Target then return end
	
	local hrp = GetHRP(LocalPlayer)
	if not hrp then return end

	GuideArrows.Position = hrp.Position

	local targetPos
	if Target:IsA("Model") then 
		local cf, size = Target:GetBoundingBox()
		targetPos = cf.Position
		
	else 
		targetPos = Target.Position 
	end

	-- Aim the arrow part toward the destination (launcher or gold chest)
	local direction = (targetPos - GuideArrows.Position).Unit
	local distance = (targetPos - GuideArrows.Position).Magnitude

	-- Stretch and orient the part
	GuideArrows.CFrame = CFrame.new(GuideArrows.Position, targetPos) * CFrame.new(0, 0, -distance/2)
	GuideArrows.Size = Vector3.new(0.1, 0.1, distance)

	Beam.attachment0.Position = Vector3.new(0, 0, -distance/2)
	Beam.attachment1.Position = Vector3.new(0, 0,  distance/2)
end

function module:ToggleBeamVisibility(visible)
	Beam.Enabled = visible
end

function GetChairShopTarget()
	
	-- Already Equipped a chair
	if ChairEquipService_Client.HasEquippedChair(LocalPlayer) then return nil end
	
	-- Not enough keys
	if KeyService_Client.Get_Keys(LocalPlayer) < ChairCollectionService_Client.GetChairPrice() then return nil end
	
	return ChairShopModel_Handler.GetChairShopModelTarget()
end

function GetNameTagTarget()
	-- Over level 4
	if NameTagService_Client.GetLevel(LocalPlayer) > 4 then return nil end
	
	-- Reached max level
	local nextNameTagConfig = NameTagService_Client.GetNextNameTagConfig(LocalPlayer)
	if not nextNameTagConfig then return nil end
	
	-- Not enough money
	if CashService_Client.GetCash(LocalPlayer) < nextNameTagConfig.Price then return nil end
	
	return NameTagModels_Handler.GetNextUpgradeTarget()
end

function GetGoldenTableTarget()
	local target = nil
	
	-- Already played at gold table
	if GoldTableStatsService_Client.Get_HasPlayedAtGoldTable(LocalPlayer) then return end

	-- Point Towards Golden Tables
	if WinsService_Client.GetWins(LocalPlayer) >= 10 and WinsService_Client.GetWins(LocalPlayer) <= 15 then
		target = GoldGameTable_B
	end
	
	return target
end

function module.Update()
	Beam.Enabled = false
	
	local target = nil
	
	-- Chair Shop Target
	target = GetChairShopTarget()
	
	-- Name Tag Target
	if not target then
		target = GetNameTagTarget()
	end
	
	-- If not name tag target, then use Golden Tables Target
	if not target then 
		target = GetGoldenTableTarget()
	end
	
	-- No Targets at all
	if not target then return end
	
	Beam.Enabled = true
	SetTarget(target)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	InitializeVariables()
end
--------------------------------------------------------------------------------------------------------------


return module
