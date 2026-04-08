local module = {}

local CashService = require(game.ServerScriptService.Services.PlayerServices.CashService)

function module.Rain(sec)
	local JackpotEventFolder = game.ReplicatedStorage.Models.JackpotEvent
	local RainMoneyVFXPart_Template = JackpotEventFolder.RainMoneyVFXPart
	local Lighting = game.Lighting

	local EventSky = JackpotEventFolder.EventSky
	local DefaultSky = EventSky.DefaultSky
	local GoldSky = EventSky.GoldSky

	local vfx = RainMoneyVFXPart_Template:Clone()
	vfx.Parent = workspace


	local existingSky = Lighting:FindFirstChildOfClass("Sky")
	if existingSky then
		existingSky:Destroy()
	end
	local newSky = GoldSky:Clone()
	newSky.Parent = Lighting

	local startTick = tick()
	local ground    = workspace.Environment.Ground.Grass


	while task.wait(.2) do

		local clone  = game.ServerStorage.CashRainCash:Clone()
		game.Debris:AddItem(clone, 30)
		clone.Parent = workspace

		local random = Random.new()

		local size     = ground.Size
		local position = ground.Position

		local minX = position.X - size.X/2
		local maxX = position.X + size.X/2

		local minZ = position.Z - size.Z/2
		local maxZ = position.Z + size.Z/2

		local randomX = random:NextNumber(minX, maxX)
		local randomZ = random:NextNumber(minZ, maxZ)


		clone.Position = Vector3.new(randomX,
			80,
			randomZ
		)
		
		clone.Touched:Connect(function(h)
			if h.Parent:FindFirstChild("Humanoid") then
				local p = game.Players:GetPlayerFromCharacter(h.Parent)

				if p and not clone:FindFirstChild("Folder") then
					local folder = Instance.new("Folder",clone)

					CashService.IncrementCash(p, math.random(1, 20))

					clone:Destroy()
				end
			end
		end)
		

		if tick() - startTick >= sec then break end
	end







	vfx:Destroy()

	local newSky = DefaultSky:Clone()
	newSky.Parent = Lighting
end

return module
