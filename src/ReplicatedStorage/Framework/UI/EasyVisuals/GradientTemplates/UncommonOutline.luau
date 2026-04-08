return function()
	local Gradient = Instance.new("UIGradient")

	Gradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(15, 55, 15)),      -- darker base green
		ColorSequenceKeypoint.new(0.45, Color3.fromRGB(40, 110, 40)),  -- darker entering shine
		ColorSequenceKeypoint.new(0.5, Color3.fromRGB(60, 160, 60)),   -- dimmer peak
		ColorSequenceKeypoint.new(0.55, Color3.fromRGB(40, 110, 40)),  -- darker exiting shine
		ColorSequenceKeypoint.new(1, Color3.fromRGB(15, 55, 15)),      -- return to dark base
	})

	Gradient.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 0)
	})

	return Gradient
end