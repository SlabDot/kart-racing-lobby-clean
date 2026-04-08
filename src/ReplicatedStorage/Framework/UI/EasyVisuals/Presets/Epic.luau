local RunService = game:GetService("RunService")

local TextEffects = require(script.Parent.Parent)

return function(uiInstance: GuiObject, speed: number, size: number)
	-- Gradient for the text itself
	local mainGradient = TextEffects.Gradient.new(uiInstance, TextEffects.Templates.EpicText.Color, 0)
	--mainGradient:SetRotation(-90, 1)
	--mainGradient:SetOffsetSpeed(speed, 1)

	-- Stroke setup
	local mainStroke = TextEffects.Stroke.new(uiInstance, size)
	local strokeGradient = TextEffects.Gradient.new(mainStroke.Instance, TextEffects.Templates.EpicOutline.Color, 0)

	local Rotation = 5;

	-- Animation loop
	local connection
	connection = RunService.Heartbeat:Connect(function(dt)
		if not mainStroke.Instance or not mainStroke.Instance.Parent then
			connection:Disconnect()
			return
		end
		
		Rotation = Rotation + speed * 100 * dt;
		strokeGradient:SetRotation(Rotation, 1);
	end)

	return {
		Effects = { mainGradient, strokeGradient, mainStroke },
		Connections = { connection }
	}
end