return function()
	local Gradient = Instance.new("UIGradient")

	Gradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(80, 40, 120)),         -- darker base purple
		ColorSequenceKeypoint.new(0.45, Color3.fromRGB(110, 70, 150)),     -- darker entering shine
		ColorSequenceKeypoint.new(0.5, Color3.fromRGB(130, 100, 170)),     -- softer, dimmer peak
		ColorSequenceKeypoint.new(0.55, Color3.fromRGB(110, 70, 150)),     -- darker exiting shine
		ColorSequenceKeypoint.new(1, Color3.fromRGB(80, 40, 120)),         -- return to darker base
	})

	Gradient.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 0)
	})

	return Gradient
end