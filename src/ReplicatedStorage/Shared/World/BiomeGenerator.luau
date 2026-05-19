-- Ice Generator System (SERVER)
local IceGenerator = {}

local heightOffset = 5
local chunkSize = 25 
local iceTransparency = 0.2

local Biomes = {
	-- Changed Y from 3 to 4 for all stages to add one more layer
	{Name = "Stage1_LightBlueIce", Center = Vector3.new(16.022, 29, 472.138), Color = Color3.fromRGB(170, 220, 255), Health = 50, Grid = {X = 8, Y = 4, Z = 8}},
	{Name = "Stage2_LightRedIce", Center = Vector3.new(16.022, 29, 672.138), Color = Color3.fromRGB(255, 120, 120), Health = 1000, Grid = {X = 8, Y = 4, Z = 8}},
	{Name = "Stage3_PurpleIce", Center = Vector3.new(16.022, 29, 872.138), Color = Color3.fromRGB(160, 32, 240), Health = 5000, Grid = {X = 8, Y = 4, Z = 8}},
	{Name = "Stage4_GoldIce", Center = Vector3.new(16.022, 29, 1072.138), Color = Color3.fromRGB(255, 215, 0), Health = 25000, Grid = {X = 8, Y = 4, Z = 8}},
	{Name = "Stage5_RedIce", Center = Vector3.new(16.022, 29, 1272.138), Color = Color3.fromRGB(255, 20, 20), Health = 125000, Grid = {X = 8, Y = 4, Z = 8}},
	{Name = "Stage6_DarkBlueIce", Center = Vector3.new(16.022, 29, 1472.138), Color = Color3.fromRGB(0, 20, 150), Health = 600000, Grid = {X = 8, Y = 4, Z = 8}},
	{Name = "Stage7_WhiteIce", Center = Vector3.new(16.022, 29, 1672.138), Color = Color3.fromRGB(245, 245, 255), Health = 3000000, Grid = {X = 8, Y = 4, Z = 8}},
	{Name = "Stage8_SageGreenIce", Center = Vector3.new(16.022, 29, 1872.138), Color = Color3.fromRGB(150, 180, 140), Health = 15000000, Grid = {X = 8, Y = 4, Z = 8}},
	{Name = "Stage9_OrangeIce", Center = Vector3.new(16.022, 29, 2072.138), Color = Color3.fromRGB(255, 110, 10), Health = 75000000, Grid = {X = 8, Y = 4, Z = 8}},
	{Name = "Stage10_GreyIce", Center = Vector3.new(16.022, 29, 2272.138), Color = Color3.fromRGB(60, 60, 65), Health = 500000000, Grid = {X = 8, Y = 4, Z = 8}}
}

function IceGenerator.Generate(limit)
	limit = limit or 3 
	print("Generating Biomes up to Stage " .. limit .. "...")

	for i, biomeData in ipairs(Biomes) do
		if i > limit then break end

		print("Building " .. biomeData.Name .. "...")

		local biomeFolder = workspace:FindFirstChild(biomeData.Name) or Instance.new("Folder", workspace)
		biomeFolder.Name = biomeData.Name
		biomeFolder:ClearAllChildren()

		-- startY math ensures the bottom layer stays at the same height even when adding layers on top
		local startX = biomeData.Center.X - (biomeData.Grid.X * chunkSize / 2) + (chunkSize / 2)
		local startY = biomeData.Center.Y + (chunkSize / 2) + heightOffset
		local startZ = biomeData.Center.Z - (biomeData.Grid.Z * chunkSize / 2) + (chunkSize / 2)

		for x = 0, biomeData.Grid.X - 1 do
			for y = 0, biomeData.Grid.Y - 1 do
				for z = 0, biomeData.Grid.Z - 1 do
					local chunk = Instance.new("Part")
					chunk.Name = "IceChunk_" .. biomeData.Name
					chunk.Size = Vector3.new(chunkSize, chunkSize, chunkSize)
					chunk.Position = Vector3.new(startX + (x * chunkSize), startY + (y * chunkSize), startZ + (z * chunkSize))
					chunk.Anchored = true
					chunk.Material = Enum.Material.Glass
					chunk.Color = biomeData.Color
					chunk.Transparency = iceTransparency
					chunk.Reflectance = 0
					chunk.CastShadow = false

					chunk:SetAttribute("Health", biomeData.Health)
					chunk:SetAttribute("MaxHealth", biomeData.Health)

					chunk.Parent = biomeFolder
				end
			end
			task.wait() 
		end
	end
	print("Generation Complete!")
end

function IceGenerator.ResetField()
	print("Resetting All Ice...")

	for _, biomeData in ipairs(Biomes) do
		local biomeFolder = workspace:FindFirstChild(biomeData.Name)
		if biomeFolder then
			for _, c in ipairs(biomeFolder:GetChildren()) do
				if c:IsA("BasePart") and c:GetAttribute("Broken") then
					c.Transparency = iceTransparency
					c.CanCollide = true
					c:SetAttribute("Broken", false)
					c:SetAttribute("Health", c:GetAttribute("MaxHealth") or biomeData.Health)
				end
			end
		end
	end
end

IceGenerator.Generate(10)

return IceGenerator