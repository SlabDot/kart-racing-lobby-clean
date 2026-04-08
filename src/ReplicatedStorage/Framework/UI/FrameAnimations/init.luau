local FrameAnimations = {}

for _, module in ipairs(script:GetDescendants()) do
	if not module:IsA("ModuleScript") then continue end
	if FrameAnimations[module.Name] then continue end
	FrameAnimations[module.Name] = require(module)
end

return FrameAnimations