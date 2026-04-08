return function()
	local Gradient = Instance.new("UIGradient")
	Gradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(190, 170, 120)),     -- darker golden base
		ColorSequenceKeypoint.new(0.28, Color3.fromRGB(160, 140, 100)),  -- deeper mid gold
		ColorSequenceKeypoint.new(0.498, Color3.fromRGB(144, 120, 72)),    -- rich dark shadow
		ColorSequenceKeypoint.new(0.503, Color3.fromRGB(255, 255, 255)), -- sharp white shine
		ColorSequenceKeypoint.new(0.715, Color3.fromRGB(160, 140, 100)), -- fade back from shine
		ColorSequenceKeypoint.new(1, Color3.fromRGB(190, 170, 120))      -- back to base
	})
	return Gradient
end