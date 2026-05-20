-- Hide every plot's group reward + sign for the local player; reveal ONLY
-- the plot they own. Re-evaluates when new descendants appear (e.g. floor upgrades).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local PlotVisibility = {}

local plotsFolder
local myPlotName

local function setPartVisibility(part, hidden)
	if hidden then
		if not part:GetAttribute("OriginalTransparency") then
			part:SetAttribute("OriginalTransparency", part.Transparency)
		end
		part.Transparency = 1
		part.CanCollide = false
	else
		local orig = part:GetAttribute("OriginalTransparency")
		part.Transparency = (orig ~= nil) and orig or 0
		part.CanCollide = true
	end
end

local function hidePlotObjects(plot)
	local groupReward = plot:FindFirstChild("GroupReward") or plot:FindFirstChild("GroupExhibitionModel")
	if groupReward then
		for _, desc in pairs(groupReward:GetDescendants()) do
			if desc:IsA("BasePart") or desc:IsA("UnionOperation") or desc:IsA("MeshPart") then
				setPartVisibility(desc, true)
			elseif desc:IsA("BillboardGui") or desc:IsA("SurfaceGui") or desc:IsA("ProximityPrompt") or desc:IsA("ParticleEmitter") then
				desc.Enabled = false
			elseif desc:IsA("Decal") or desc:IsA("Texture") then
				desc.Transparency = 1
			end
		end
	end

	local sign = plot:FindFirstChild("Sign")
	if not sign then return end
	for _, partName in ipairs({ "Union", "Pole" }) do
		local p = sign:FindFirstChild(partName)
		if not p then continue end
		if p:IsA("BasePart") or p:IsA("UnionOperation") or p:IsA("MeshPart") then
			p.Transparency = 1
			p.CanCollide = false
		end
		for _, child in pairs(p:GetChildren()) do
			if child:IsA("BillboardGui") or child:IsA("SurfaceGui") then child.Enabled = false end
		end
	end
	local part = sign:FindFirstChild("Part")
	if part and part:IsA("BasePart") then part.Transparency = 1; part.CanCollide = false end
end

local function showMyPlotObjects(plotName)
	myPlotName = plotName
	if not plotsFolder then return end

	for _, plot in pairs(plotsFolder:GetChildren()) do
		if not plot:IsA("Model") or plot.Name ~= plotName then continue end

		local groupReward = plot:FindFirstChild("GroupReward") or plot:FindFirstChild("GroupExhibitionModel")
		if groupReward and not groupReward:GetAttribute("Claimed") then
			for _, desc in pairs(groupReward:GetDescendants()) do
				if desc:IsA("BasePart") or desc:IsA("UnionOperation") or desc:IsA("MeshPart") then
					if desc.Name == "PromptAntenna" then
						desc.Transparency = 1
						desc.CanCollide = false
					else
						setPartVisibility(desc, false)
					end
				elseif desc:IsA("BillboardGui") or desc:IsA("SurfaceGui") or desc:IsA("ParticleEmitter") then
					desc.Enabled = true
				elseif desc:IsA("ProximityPrompt") then
					if desc.Name == "Place" then
						local stand = desc.Parent
						if stand and stand.Name == "Place" then stand = stand.Parent end
						local hasBrainrot = false
						if stand then
							for _, child in ipairs(stand:GetChildren()) do
								if child:GetAttribute("SourceFolder") then hasBrainrot = true; break end
							end
						end
						desc.Enabled = not hasBrainrot
					else
						desc.Enabled = true
					end
				elseif desc:IsA("Decal") or desc:IsA("Texture") then
					desc.Transparency = 0
				end
			end
		end

		local sign = plot:FindFirstChild("Sign")
		if not sign then break end
		for _, partName in ipairs({ "Union", "Pole" }) do
			local p = sign:FindFirstChild(partName)
			if not p then continue end
			if p:IsA("BasePart") or p:IsA("UnionOperation") or p:IsA("MeshPart") then
				p.Transparency = 0
				p.CanCollide = true
			end
			for _, child in pairs(p:GetChildren()) do
				if child:IsA("BillboardGui") or child:IsA("SurfaceGui") then child.Enabled = true end
			end
		end
		local part = sign:FindFirstChild("Part")
		if part and part:IsA("BasePart") then
			part.Transparency = 1
			part.CanCollide = false
			local bb = part:FindFirstChildOfClass("BillboardGui")
			if bb then bb.Enabled = true end
		end
		break
	end
end

local function watchNewDescendants(folder)
	folder.DescendantAdded:Connect(function(desc)
		task.wait(0.05)
		local plot = desc.Parent
		while plot and plot.Parent ~= folder do plot = plot.Parent end
		if not plot or not plot:IsA("Model") then return end
		if plot.Name == myPlotName then return end

		local rewardFolder = plot:FindFirstChild("GroupReward") or plot:FindFirstChild("GroupExhibitionModel")
		if rewardFolder and desc:IsDescendantOf(rewardFolder) then
			if desc:IsA("BasePart") or desc:IsA("UnionOperation") or desc:IsA("MeshPart") then
				setPartVisibility(desc, true)
			elseif desc:IsA("BillboardGui") or desc:IsA("SurfaceGui") or desc:IsA("ProximityPrompt") or desc:IsA("ParticleEmitter") then
				desc.Enabled = false
			elseif desc:IsA("Decal") or desc:IsA("Texture") then
				desc.Transparency = 1
			end
		end

		local sign = plot:FindFirstChild("Sign")
		if sign and desc:IsDescendantOf(sign) then
			if desc.Name == "Union" or desc.Name == "Pole" then
				if desc:IsA("BasePart") or desc:IsA("UnionOperation") or desc:IsA("MeshPart") then
					desc.Transparency = 1
					desc.CanCollide = false
				end
			elseif desc:IsA("BillboardGui") or desc:IsA("SurfaceGui") then
				if desc.Parent and (desc.Parent.Name == "Union" or desc.Parent.Name == "Pole") then
					desc.Enabled = false
				end
			end
		end
	end)
end

function PlotVisibility.Init() end

function PlotVisibility.Start()
	plotsFolder = workspace:WaitForChild("Plots")
	local getPlotSpawn = Remotes.GetPlotSpawn

	-- Connect the listener BEFORE doing any waiting. The server may proactively
	-- push our spawn position the moment the plot is assigned, and Roblox does
	-- not queue RemoteEvent fires for missing listeners — miss the push, and
	-- the player's own plot stays hidden until they re-ask, which they don't.
	getPlotSpawn.OnClientEvent:Connect(function(spawnPosition)
		if not (spawnPosition and plotsFolder) then return end
		for _, plot in pairs(plotsFolder:GetChildren()) do
			if not plot:IsA("Model") then continue end
			local plotNum = plot.Name:match("%d+")
			if not plotNum then continue end
			local spawnPart = plot:FindFirstChild("Spawn" .. plotNum)
			if spawnPart and spawnPart:IsA("BasePart") then
				if (spawnPart.Position - spawnPosition).Magnitude < 10 then
					showMyPlotObjects(plot.Name)
					return
				end
			end
		end
	end)

	-- Small settle to let plot children replicate before we hide them all.
	task.wait(1)
	for _, plot in pairs(plotsFolder:GetChildren()) do
		if plot:IsA("Model") then hidePlotObjects(plot) end
	end

	-- Ask the server in case the proactive push raced us / never happened.
	-- Idempotent on the client side — `showMyPlotObjects` is safe to call twice.
	getPlotSpawn:FireServer()

	watchNewDescendants(plotsFolder)
end

return PlotVisibility
