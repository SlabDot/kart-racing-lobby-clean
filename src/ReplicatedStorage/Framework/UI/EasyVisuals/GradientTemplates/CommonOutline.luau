return function()
	local Gradient = Instance.new("UIGradient")

	Gradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(0, 0, 0)),         -- start with black
		ColorSequenceKeypoint.new(0.45, Color3.fromRGB(90, 90, 90)),   -- entering shine
		ColorSequenceKeypoint.new(0.5, Color3.fromRGB(120, 120, 120)), -- soft peak
		ColorSequenceKeypoint.new(0.55, Color3.fromRGB(90, 90, 90)),   -- exiting shine
		ColorSequenceKeypoint.new(1, Color3.fromRGB(0, 0, 0)),         -- end with black
	})

	Gradient.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 0)
	})

	return Gradient
end