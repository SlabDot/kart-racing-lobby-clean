-- Hooks the "Upgrade" sign on your assigned plot to fire BuyPlotUpgrade, plus
-- hover/click animations and click SFX.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local PlotUpgrade = {}

local BASE_X, BASE_Y = 225, 120
local IDLE_SIZE = UDim2.fromOffset(BASE_X, BASE_Y)
local HOVER_SIZE = UDim2.fromOffset(BASE_X * 1.08, BASE_Y * 1.08)
local CLICK_SIZE = UDim2.fromOffset(BASE_X * 0.93, BASE_Y * 0.93)
local TWEEN_INFO = TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local upgradeFrame
local signUnion

local function playSound(name)
	if not signUnion then return end
	local sound = signUnion:FindFirstChild(name)
	if sound and sound:IsA("Sound") then sound:Play() end
end

local function tweenTo(size)
	if not upgradeFrame then return end
	TweenService:Create(upgradeFrame, TWEEN_INFO, { Size = size }):Play()
end

function PlotUpgrade.Init() end

function PlotUpgrade.Start()
	local plotsFolder = workspace:WaitForChild("Plots")
	local buyEvent = Remotes.BuyPlotUpgrade
	local successEvent = Remotes.PlotUpgradeSuccess
	local assignedEvent = Remotes.PlotAssignedClient

	successEvent.OnClientEvent:Connect(function(plotName, idx)
		playSound("Sound")
	end)

	for i = 1, 6 do
		local plot = plotsFolder:FindFirstChild("Plot" .. i)
		if plot then
			local sign = plot:FindFirstChild("Sign")
			local union = sign and sign:FindFirstChild("Union")
			local sg = union and union:FindFirstChild("SurfaceGui")
			if sg then sg.Enabled = false end
		end
	end

	assignedEvent.OnClientEvent:Connect(function(plotName)
		local myPlot = plotsFolder:WaitForChild(plotName)
		local sign = myPlot:FindFirstChild("Sign")
		local union = sign and sign:FindFirstChild("Union")
		if not union then return end
		signUnion = union
		local sg = union:FindFirstChild("SurfaceGui")
		if not sg then return end
		sg.Enabled = true
		upgradeFrame = sg:FindFirstChild("Upgrade")
		if not upgradeFrame then return end

		upgradeFrame.MouseEnter:Connect(function() tweenTo(HOVER_SIZE); playSound("Hover") end)
		upgradeFrame.MouseLeave:Connect(function() tweenTo(IDLE_SIZE) end)
		upgradeFrame.MouseButton1Click:Connect(function()
			tweenTo(CLICK_SIZE)
			playSound("Click")
			buyEvent:FireServer()
			task.delay(0.2, function() tweenTo(IDLE_SIZE) end)
		end)
	end)
end

return PlotUpgrade
