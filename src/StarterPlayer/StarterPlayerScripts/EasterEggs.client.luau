local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Remotes = ReplicatedStorage.RemoteEvents
local EggTouched = Remotes.EggTouched



EggTouched.OnClientEvent:Connect(function(egg)
	for _, part in ipairs(egg:GetChildren()) do
		part.Transparency = 0.6
	end
end)