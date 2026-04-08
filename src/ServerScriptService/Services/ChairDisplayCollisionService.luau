local ChairDisplayCollisionService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Workspace = game:GetService("Workspace")

-- Constants
local CHAIR_FOLDER_NAME = "Chair"
local CHAIR_EQUIP_MODELS_FOLDER_NAME = "ChairEquipModels"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local normalizedModels = {}

local function NormalizePart(part)
	if part:IsA("Seat") then
		part.CanCollide = false
		return
	end

	part.CanCollide = false
end

local function NormalizeModel(model)
	if normalizedModels[model] then return end
	normalizedModels[model] = true

	for _, descendant in ipairs(model:GetDescendants()) do
		if descendant:IsA("BasePart") then
			NormalizePart(descendant)
		end
	end

	model.DescendantAdded:Connect(function(descendant)
		if descendant:IsA("BasePart") then
			NormalizePart(descendant)
		end
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function ChairDisplayCollisionService.Initialize()
	local chairFolder = Workspace:FindFirstChild(CHAIR_FOLDER_NAME)
	if not chairFolder then
		warn("[ChairDisplayCollisionService] Missing Workspace." .. CHAIR_FOLDER_NAME)
		return
	end

	local chairEquipModelsFolder = chairFolder:FindFirstChild(CHAIR_EQUIP_MODELS_FOLDER_NAME)
	if not chairEquipModelsFolder then
		warn("[ChairDisplayCollisionService] Missing Workspace." .. CHAIR_FOLDER_NAME .. "." .. CHAIR_EQUIP_MODELS_FOLDER_NAME)
		return
	end

	for _, child in ipairs(chairEquipModelsFolder:GetChildren()) do
		if child:IsA("Model") then
			NormalizeModel(child)
		elseif child:IsA("BasePart") then
			NormalizePart(child)
		end
	end

	chairEquipModelsFolder.ChildAdded:Connect(function(child)
		if child:IsA("Model") then
			NormalizeModel(child)
		elseif child:IsA("BasePart") then
			NormalizePart(child)
		end
	end)
end
--------------------------------------------------------------------------------------------------------------



return ChairDisplayCollisionService
