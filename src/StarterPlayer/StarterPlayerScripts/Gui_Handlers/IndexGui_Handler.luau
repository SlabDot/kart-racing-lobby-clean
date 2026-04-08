local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")
local LocalPlayer = Players.LocalPlayer

-- Configs
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Button Animations
local ButtonAnimations = require(game.ReplicatedStorage.Framework.UI.ButtonAnimations)

-- Chair Services
local ChairEquipService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairEquipService_Client)
local ChairCollectionService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairCollectionService_Client)

-- Chair Models
local ChairModels = game.ReplicatedStorage.Models.ChairModels

-- UI References
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")
local IndexGui = PlayerGui:WaitForChild("IndexGui")
local Index = IndexGui:WaitForChild("Index")
local Scrolling = Index:WaitForChild("Scrolling")

local Title = Index:WaitForChild("Title")
local Close = Title:WaitForChild("Close")
local Completion_TextLabel = Title:WaitForChild("Completion_TextLabel")

-- Index Item Template
local IndexItemTemplate = Scrolling:WaitForChild("IndexItemTemplate")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------\
local function UpdateUnlockCompletion()
	local unlockedChairs = 0
	local totalChairs = 0

	for currentChairName, currentChairConfig in ChairConfig do
		local collectionAmount = ChairCollectionService_Client.Get_ChairCollectionAmount(LocalPlayer, currentChairName)
		if collectionAmount > 0 then
			unlockedChairs += 1
		end
		totalChairs += 1
	end

	Completion_TextLabel.Text = Utils.FormatDecimalAsPercentage(unlockedChairs / totalChairs)
end

local function SetUpViewportFrame(ViewportFrame, chairName)

	-- Clear previous model
	ViewportFrame:ClearAllChildren()

	-- Clone chair model
	local chairModelTemplate = ChairModels:FindFirstChild(chairName)
	if not chairModelTemplate then return end

	local chairModel = chairModelTemplate:Clone()
	chairModel.Parent = ViewportFrame

	-- Create camera
	local camera = Instance.new("Camera")
	camera.Parent = ViewportFrame
	ViewportFrame.CurrentCamera = camera

	-- Move model to origin first
	chairModel:PivotTo(CFrame.new(0,0,0) * CFrame.Angles(0, math.rad(180 - 30), 0))

	-- Get bounding box
	local bboxCFrame, bboxSize = chairModel:GetBoundingBox()

	-- Calculate good camera distance
	local maxDimension = math.max(bboxSize.X, bboxSize.Y, bboxSize.Z)
	local distance = maxDimension * 1

	-- Camera position (slightly above and back)
	local cameraPosition = bboxCFrame.Position + Vector3.new(0, bboxSize.Y * 0.3, distance)

	-- Focus camera on true center
	camera.CFrame = CFrame.new(cameraPosition, bboxCFrame.Position)
end

local function HandleChange_CollectionAmount(IndexItem, chairName, chairConfig)
	local statsInstance = ChairCollectionService_Client.GetStatsInstance_Chair(LocalPlayer, chairName)
	if not statsInstance then return end

	local function UpdateItem()
		local collectionAmount = statsInstance.Value or statsInstance
		local bonusCashMultiplier = ChairCollectionService_Client.GetTotalBonusCashMultiplier_Chair(LocalPlayer, chairName)
		local displayCashMultiplier = Utils.RoundToDecimalPlaces(bonusCashMultiplier, 1)


		if collectionAmount == 0 then
			IndexItem.Name_TextLabel.Text = "???"
			IndexItem.Level_TextLabel.Text = "Locked"
			IndexItem.Stats_TextLabel.Text = displayCashMultiplier .. "x Cash Multiplier"

			IndexItem.ViewportFrame.Ambient = Color3.new(0, 0, 0)
			IndexItem.ViewportFrame.LightColor = Color3.new(0, 0, 0)
		end

		if collectionAmount > 0 or ( chairName == "VIPChair" ) then
			if chairName == "VIPChair" then
				if MarketplaceService:UserOwnsGamePassAsync(LocalPlayer.UserId, game.ReplicatedStorage.IDs.VIPassID.Value) then
					IndexItem.Name_TextLabel.Text = chairConfig.DisplayName
					IndexItem.Level_TextLabel.Text = "Lvl " .. collectionAmount
					IndexItem.Stats_TextLabel.Text = displayCashMultiplier .. "x Cash Multiplier"

					IndexItem.ViewportFrame.Ambient = Color3.new(1, 1, 1)
					IndexItem.ViewportFrame.LightColor = Color3.new(1, 1, 1)
				end
			else
				IndexItem.Name_TextLabel.Text = chairConfig.DisplayName
				IndexItem.Level_TextLabel.Text = "Lvl " .. collectionAmount
				IndexItem.Stats_TextLabel.Text = displayCashMultiplier .. "x Cash Multiplier"

				IndexItem.ViewportFrame.Ambient = Color3.new(1, 1, 1)
				IndexItem.ViewportFrame.LightColor = Color3.new(1, 1, 1)
			end
		end


		UpdateUnlockCompletion()
	end

	UpdateItem()
	local connection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateItem()
	end)
end

local function HandleChange_EquippedChair(IndexItem, chairName, chairConfig)
	local statsInstance = ChairEquipService_Client.GetStatsInstance_EquippedChair(LocalPlayer)
	if not statsInstance then return end

	local function UpdateEquipGui()
		local equippedChair = statsInstance.Value

		if equippedChair == chairName then
			IndexItem.Equipped_TextLabel.Visible = true
		else
			IndexItem.Equipped_TextLabel.Visible = false
		end
	end

	UpdateEquipGui()
	local EquipConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateEquipGui()
	end)
end

local function HandleClicked(IndexItem, chairName)
	IndexItem.Activated:Connect(function(player)
		ChairEquipService_Client.RequestEquipChair(chairName)
	end)
end


local function InitializeGui()
	for currentChairName, currentChairConfig in ChairConfig do

		-- Create the Index Item
		local IndexItem = IndexItemTemplate:Clone()
		IndexItem.Parent = Scrolling
		IndexItem.Name = currentChairName
		IndexItem.Visible = true

		-- Initialize
		IndexItem.LayoutOrder = -1 * currentChairConfig.Weight
		--IndexItem.Name_TextLabel.Text = currentChairConfig.
		SetUpViewportFrame(IndexItem.ViewportFrame, currentChairName)

		-- Collection Amount Change Connection
		HandleChange_CollectionAmount(IndexItem, currentChairName, currentChairConfig)

		-- Equip Chair Change Connection
		HandleChange_EquippedChair(IndexItem, currentChairName, currentChairConfig)

		-- Clicked
		HandleClicked(IndexItem, currentChairName)
	end
end

local function SetUpCloseButton()
	-- Close Button Animation
	ButtonAnimations.OnHover_Expand(Close)
	ButtonAnimations.OnClick_Shrink(Close)

	Close.Activated:Connect(function()
		Index.Visible = false
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	InitializeGui()
	SetUpCloseButton()
end
--------------------------------------------------------------------------------------------------------------

return module
