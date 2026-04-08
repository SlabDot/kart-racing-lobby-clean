return function()
	local Gradient = Instance.new("UIGradient")
	Gradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(170, 85, 255)),    -- base purple
		ColorSequenceKeypoint.new(0.5, Color3.fromRGB(200, 140, 255)), -- lighter purple peak
		ColorSequenceKeypoint.new(1, Color3.fromRGB(170, 85, 255)),    -- back to base
	})
	
	Gradient.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(0.09894459694623947, 0),
		NumberSequenceKeypoint.new(0.5, 1),
		NumberSequenceKeypoint.new(0.8997361660003662, 0),
		NumberSequenceKeypoint.new(1, 0),
	})

	return Gradient
end