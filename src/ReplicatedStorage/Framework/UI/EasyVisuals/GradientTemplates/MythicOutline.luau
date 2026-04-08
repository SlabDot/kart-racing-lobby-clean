return function()
	local Gradient = Instance.new("UIGradient")
	Gradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(240, 190, 240)),     -- softer pastel magenta
		ColorSequenceKeypoint.new(0.15, Color3.fromRGB(255, 200, 255)),  -- pale highlight
		ColorSequenceKeypoint.new(0.3, Color3.fromRGB(255, 150, 255)),   -- soft light pink
		ColorSequenceKeypoint.new(0.5, Color3.fromRGB(255, 100, 255)),   -- peak light magenta
		ColorSequenceKeypoint.new(0.65, Color3.fromRGB(255, 150, 255)),  -- smooth return
		ColorSequenceKeypoint.new(0.85, Color3.fromRGB(255, 200, 255)),  -- fading out
		ColorSequenceKeypoint.new(1, Color3.fromRGB(240, 190, 240)),     -- loop back
	})
	return Gradient
end