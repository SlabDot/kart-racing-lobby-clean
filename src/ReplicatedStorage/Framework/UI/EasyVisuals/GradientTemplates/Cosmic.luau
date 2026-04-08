return function()
	local Gradient = Instance.new("UIGradient")
	Gradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(40, 0, 100)),            -- deep indigo
		ColorSequenceKeypoint.new(0.1, Color3.fromRGB(160, 110, 255)),       -- brighter purple
		ColorSequenceKeypoint.new(0.2, Color3.fromRGB(230, 190, 255)),       -- brighter lavender
		ColorSequenceKeypoint.new(0.35, Color3.fromRGB(255, 160, 255)),      -- more intense neon pink
		ColorSequenceKeypoint.new(0.45, Color3.fromRGB(120, 50, 255)),       -- boosted base color
		ColorSequenceKeypoint.new(0.48, Color3.fromRGB(20, 10, 40)),         -- slight shadow dip
		ColorSequenceKeypoint.new(0.5, Color3.fromRGB(255, 255, 255)),       -- sharp white flash (unchanged)
		ColorSequenceKeypoint.new(0.65, Color3.fromRGB(200, 255, 255)),      -- brighter icy teal glow
		ColorSequenceKeypoint.new(0.85, Color3.fromRGB(130, 160, 255)),      -- lighter royal blue
		ColorSequenceKeypoint.new(1, Color3.fromRGB(40, 0, 100)),            -- loop back to indigo
	})
	return Gradient
end