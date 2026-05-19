local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ExpressivePrompts = {}

function ExpressivePrompts.Init()
	local module = require(ReplicatedStorage:WaitForChild("ExpressivePrompts"))
	module.Init()
end

function ExpressivePrompts.Start() end

return ExpressivePrompts
