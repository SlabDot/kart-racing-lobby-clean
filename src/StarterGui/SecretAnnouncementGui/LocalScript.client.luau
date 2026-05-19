local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local TweenService = game:GetService("TweenService")

-- 📡 Wait for the server to create the event
local secretEvent = Remotes.SecretSpawnedEvent
local textLabel = script.Parent:WaitForChild("PopupText")

if secretEvent then
	secretEvent.OnClientEvent:Connect(function()
		textLabel.Visible = true

		-- Pop-in animation
		textLabel.Size = UDim2.new(0, 0, 0, 0)
		local popIn = TweenService:Create(textLabel, TweenInfo.new(0.5, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {Size = UDim2.new(0.8, 0, 0.2, 0)})
		popIn:Play()

		-- Wait 3 seconds so people can read it
		task.wait(3)

		-- Fade out smoothly
		local fadeOut = TweenService:Create(textLabel, TweenInfo.new(1), {TextTransparency = 1, TextStrokeTransparency = 1})
		fadeOut:Play()
		fadeOut.Completed:Wait()

		textLabel.Visible = false
		textLabel.TextTransparency = 0
		textLabel.TextStrokeTransparency = 0
	end)
end