local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local LocalPlayer = Players.LocalPlayer

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Chair Services
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)
local ChairCollectionService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairCollectionService_Client)

-- Chair Models
local ChairModels = game.ReplicatedStorage.Models.ChairModels

-- Remote Event
local GainedChair_RemoteEvent = game.ReplicatedStorage.RemoteEvents.Chair.GainedChair

-- UI References
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")
local CollectionNotificationGui = PlayerGui:WaitForChild("CollectionNotificationGui")
local Frame = CollectionNotificationGui:WaitForChild("Frame")

local Background = Frame:WaitForChild("Background")

local Image = Frame:WaitForChild("Image")
local Sunburst = Frame:WaitForChild("Sunburst")

local New = Frame:WaitForChild("New")
local Name = Frame:WaitForChild("Name")
local Rarity = Frame:WaitForChild("Rarity")
local Stats = Frame:WaitForChild("Stats")
local ViewportFrame = Frame:WaitForChild("ViewportFrame")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Variables
local NotificationQueue = {}
local IsShowingNotification = false
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Sunburst
local spinTween = TweenService:Create(
	Sunburst,
	TweenInfo.new(
		8, -- duration (higher = slower spin)
		Enum.EasingStyle.Linear,
		Enum.EasingDirection.Out,
		-1 -- infinite repeat
	),
	{ Rotation = 360 }
)

local function StartSunburstSpin()
	spinTween:Play()
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- GUI UPDATE

local function UpdateViewportFrame(chairName)
	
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

local function UpdateGuiInfo(NotificationData)
	
	-- Variables
	local ChairName = NotificationData.ChairName
	local ChairConfig = NotificationData.ChairConfig
	local ChairCollectionAmount = NotificationData.ChairCollectionAmount
	local TotalCashMultiplier = NotificationData.TotalCashMultiplier
	
	-- Update GUI
	New.Visible = ChairCollectionAmount == 1
	Name.Text = ChairConfig.DisplayName
	Rarity.Visible = false
	Stats.Text = TotalCashMultiplier .. "x Cash Multiplier"
	UpdateViewportFrame(ChairName)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- ANIMATION SYSTEM
local DISPLAY_DURATION = 2
local TWEEN_SPEED = 0.5

local SLIDE_INFO = TweenInfo.new(
	TWEEN_SPEED,
	Enum.EasingStyle.Quint,
	Enum.EasingDirection.Out
)

local ROTATE_INFO = TweenInfo.new(
	0.3,
	Enum.EasingStyle.Back,
	Enum.EasingDirection.Out
)

local targetPosition = Frame.Position

local function PlayNotification(onFinished)

	local startPos = UDim2.new(-1.5, 0, targetPosition.Y.Scale, targetPosition.Y.Offset)
	local endPos = UDim2.new(3, 0, targetPosition.Y.Scale, targetPosition.Y.Offset)

	Frame.Position = startPos
	Background.Rotation = 0
	Frame.Visible = true
	
	-- Play Sound
	UISounds.PlaySound_ChairShop_SuccessfulPurchase()

	-- Slide In
	local slideIn = TweenService:Create(Frame, SLIDE_INFO, {
		Position = targetPosition
	})

	slideIn:Play()

	slideIn.Completed:Once(function()

		-- Little twist
		local twist = TweenService:Create(Background, ROTATE_INFO, {
			Rotation = 4
		})
		twist:Play()

		task.wait(DISPLAY_DURATION)

		-- Untwist
		local untwist = TweenService:Create(Background, ROTATE_INFO, {
			Rotation = 0
		})
		untwist:Play()

		-- Slide Out
		local slideOut = TweenService:Create(Frame, SLIDE_INFO, {
			Position = endPos
		})

		slideOut:Play()

		slideOut.Completed:Once(function()
			Frame.Visible = false

			if onFinished then
				onFinished()
			end
		end)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- QUEUE SYSTEM

local function AddToQueue(chairName)
	local currentChairConfig = ChairConfig[chairName]
	if not currentChairConfig then return end
	
	local NotificationData = {}
	NotificationData.ChairName = chairName
	NotificationData.ChairConfig = currentChairConfig
	NotificationData.ChairCollectionAmount = ChairCollectionService_Client.Get_ChairCollectionAmount(LocalPlayer, chairName)
	NotificationData.TotalCashMultiplier = ChairCollectionService_Client.GetTotalCashMultiplier_Chair(LocalPlayer, chairName)
	
	table.insert(NotificationQueue, NotificationData)
end

local function ProcessQueue()
	if IsShowingNotification then return end
	if #NotificationQueue == 0 then return end
	
	local NotificationData = table.remove(NotificationQueue, 1)
	UpdateGuiInfo(NotificationData)
	
	IsShowingNotification = true
	
	PlayNotification(function()
		IsShowingNotification = false
		ProcessQueue()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	
	Frame.Visible = false
	
	StartSunburstSpin()
	
	GainedChair_RemoteEvent.OnClientEvent:Connect(function(chairName)
		
		-- Add to Queue
		AddToQueue(chairName)
		
		-- Process Notification
		ProcessQueue()
	end)
end
--------------------------------------------------------------------------------------------------------------

return module
