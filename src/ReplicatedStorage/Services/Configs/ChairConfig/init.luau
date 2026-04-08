local module = {}

--------------------------------------------------------------------------------------------------------------
local Default_ChairConfig = require(script.Default_ChairConfig)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function DeepMerge(default, override)
	local result = {}

	-- Copy default's parameters. If override has the parameter, override's values have priority
	for k, v in pairs(default) do
		if type(v) == "table" and type(override[k]) == "table" then
			result[k] = DeepMerge(v, override[k])
		else
			result[k] = override[k] ~= nil and override[k] or v
		end
	end

	-- Handle parameters only override has
	for k, v in pairs(override) do
		if result[k] == nil then
			result[k] = v
		end
	end

	return result
end

for _, moduleScript in ipairs(script:GetDescendants()) do
	if moduleScript.Name == script.Name then continue end         -- Skip itself
	if moduleScript.Name == "Default_ChairConfig" then continue end    -- Skip default config

	if moduleScript:IsA("ModuleScript") then
		local success, config = pcall(require, moduleScript)
		if success then
			local keyName = moduleScript.Name:gsub("_ChairConfig$", "")
			module[keyName] = DeepMerge(Default_ChairConfig, config)
		else
			warn("Failed to load config for", moduleScript.Name, config)
		end
	end
end
--------------------------------------------------------------------------------------------------------------

return module
