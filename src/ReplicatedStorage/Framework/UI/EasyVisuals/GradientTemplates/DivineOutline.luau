return function()
	local Gradient = Instance.new("UIGradient")
	Gradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 245, 200)),          -- soft golden base
		ColorSequenceKeypoint.new(0.28, Color3.fromRGB(245, 230, 180)),       -- mid gold warmed up
		ColorSequenceKeypoint.new(0.498, Color3.fromRGB(180, 160, 120)),      -- warmer, lighter shadow
		ColorSequenceKeypoint.new(0.503, Color3.fromRGB(255, 255, 255)),      -- sharp white shine
		ColorSequenceKeypoint.new(0.715, Color3.fromRGB(245, 230, 180)),      -- fade back with warmth
		ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 245, 200))           -- loop back to base
	})
	return Gradient
end