local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

local Remotes = ReplicatedStorage:WaitForChild("RemoteEvents")
local Notification = Remotes.Notification

local NotificationsController = {}

function NotificationsController:Notify(Text, value)
	local NotificationsFolder = Players.LocalPlayer.PlayerGui:WaitForChild("NotificationUI"):WaitForChild("NormalNotifications")

	for _, Child in ipairs(NotificationsFolder:GetChildren()) do
		if Child:IsA("Frame") and Child:FindFirstChild("TextLabel") then
			local ExistingText = Child.TextLabel.Text
			local BaseText, Count = ExistingText:match("^(.-)%s%[X(%d+)%]$")
			if not BaseText then
				BaseText = ExistingText
				Count = 1
			else
				Count = tonumber(Count)
			end
			if BaseText == Text then
				Count += 1
				Child.TextLabel.Text = BaseText .. " [X" .. Count .. "]"
				return
			end
		end
	end

	local Notification = script.NotificationTemplate:Clone()
	Notification.Size = UDim2.new(0, 0, 0, 0)

	Notification.TextLabel.Text = Text



	if value == "Success" then
		Notification.TextLabel.NO.Enabled = false
		Notification.TextLabel.YES.Enabled = true
	elseif value == "Fail" then
		Notification.TextLabel.YES.Enabled = false
		Notification.TextLabel.NO.Enabled = true
	end

	Notification.Visible = true
	Notification.Parent = NotificationsFolder

	local showTween = TweenService:Create(Notification, TweenInfo.new(0.1), {Size = UDim2.new(1, 0, 0.319, 0)})
	showTween:Play()

	task.spawn(function()
		task.wait(3)
		local hideTween = TweenService:Create(Notification, TweenInfo.new(0.1), {Size = UDim2.new(0, 0, 0, 0)})
		hideTween:Play()
		hideTween.Completed:Connect(function()
			Notification:Destroy()
		end)
	end)
end

function NotificationsController:Start()
	Notification.OnClientEvent:Connect(function(message, mType)
		self:Notify(message, mType)
	end)
end


return NotificationsController