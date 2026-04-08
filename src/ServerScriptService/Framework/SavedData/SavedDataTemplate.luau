--------------------------------------------------------------------------------------------------------------
-- Services
local CollectionService = game:GetService("CollectionService")

-- Constant
local TAG_NAME = "SavedDataTemplate"
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
local SavedDataTemplate = {	
	Gamepasses = {
		
	}
}
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Load all Partial Saved Data Templates
for _, moduleScript in ipairs(CollectionService:GetTagged(TAG_NAME)) do
	if not moduleScript:IsA("ModuleScript") then continue end
	local partialTemplate = require(moduleScript)
	if typeof(partialTemplate) ~= "table" then continue end
	
	for key, value in pairs(partialTemplate) do
		if SavedDataTemplate[key] ~= nil then
			warn("[SavedDataTemplate] Ignored Duplicate key:", key, "in", moduleScript:GetFullName())
			continue
		end
		SavedDataTemplate[key] = value
	end
end
--------------------------------------------------------------------------------------------------------------

return SavedDataTemplate