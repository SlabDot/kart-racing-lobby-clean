local RunService = game:GetService("RunService");

local TextEffects = require(script.Parent.Parent);

return function(uiInstance: GuiObject, speed: number, size: number)
	local mainGradient = TextEffects.Gradient.new(uiInstance, TextEffects.Templates.RareText.Color, 0);
	mainGradient:SetOffsetSpeed(speed, 1);
	
	local mainStroke = TextEffects.Stroke.new(uiInstance, size);
	local strokeGradient = TextEffects.Gradient.new(mainStroke.Instance, TextEffects.Templates.RareOutline.Color, TextEffects.Templates.RareOutline.Transparency);
	local Rotation = 5;

	local Connection
	Connection = RunService.Heartbeat:Connect(function(dt)
		if (not mainStroke.Instance or mainStroke.Instance.Parent == nil) then
			Connection:Disconnect();
		end;
		Rotation = Rotation + speed * 1000 * dt;
		strokeGradient:SetRotation(Rotation, 1);
	end);

	return {
		Effects = { strokeGradient, mainStroke },
		Connections = { Connection }
	};
end