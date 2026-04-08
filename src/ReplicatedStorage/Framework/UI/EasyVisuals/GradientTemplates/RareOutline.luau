return function()
	local Gradient = Instance.new("UIGradient")

	Gradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(0, 34, 128)),           -- darker base blue
		ColorSequenceKeypoint.new(0.35, Color3.fromRGB(40, 85, 170)),       -- entering shine
		ColorSequenceKeypoint.new(0.5, Color3.fromRGB(100, 150, 220)),      -- soft bright peak
		ColorSequenceKeypoint.new(0.65, Color3.fromRGB(40, 85, 170)),       -- exiting shine
		ColorSequenceKeypoint.new(1, Color3.fromRGB(0, 34, 128)),           -- back to dark base
	})

	Gradient.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 0), -- Fully opaque
	})

	return Gradient
end