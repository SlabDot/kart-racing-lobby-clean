local EmitterModule = require(script.UI_EmitterModule)
local CS = game:GetService("CollectionService")

local function UIParticleEmitter(instance)

	for _,p in pairs(game.Players.LocalPlayer.PlayerGui:GetDescendants()) do
		if p:IsA("ParticleEmitter") then
			--print(p)
			EmitterModule:AddEmitter(p, 1)
		end
	end

	game.Players.LocalPlayer.PlayerGui.DescendantAdded:Connect(function(Child)
		if Child:IsA("ParticleEmitter") then
			EmitterModule:AddEmitter(Child, 1)
		end
	end)


	game.Players.LocalPlayer.PlayerGui.DescendantRemoving:Connect(function(Child)
		if Child:IsA("ParticleEmitter") then
			EmitterModule:RemoveEmitter(Child)
		end
	end)
	
	for _, instane in ipairs(CS:GetTagged("UIParticle")) do
		EmitterModule:AddEmitter(instane, 1)
	end
	
	CS:GetInstanceAddedSignal("UIParticle"):Connect(function(instance)
		EmitterModule:AddEmitter(instance, 1)
	end)
	
	CS:GetInstanceRemovedSignal("UIParticle"):Connect(function(instance)
		EmitterModule:RemoveEmitter(instance)
	end)
end

UIParticleEmitter()