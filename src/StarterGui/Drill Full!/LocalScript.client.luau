local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local drillFullEvent = Remotes.DrillFullEvent

local screenGui = script.Parent
local debounce = false

-- Make sure it starts invisible!
screenGui.Enabled = false

drillFullEvent.OnClientEvent:Connect(function()
	-- Prevent the player from spamming the UI
	if debounce then return end
	debounce = true

	-- Show your custom "Drill Full!" GUI
	screenGui.Enabled = true

	-- Optional: Play a buzzer/error sound!
	-- local sound = Instance.new("Sound")
	-- sound.SoundId = "rbxassetid://YOUR_SOUND_ID_HERE"
	-- sound.Parent = script
	-- sound:Play()

	-- Leave it on screen for 2.5 seconds
	task.wait(2.5)

	-- Hide it again
	screenGui.Enabled = false
	debounce = false
end)