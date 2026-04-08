return function()
	local Gradient = Instance.new("UIGradient")
	Gradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(100, 0, 100)),       -- dark magenta base
		ColorSequenceKeypoint.new(0.15, Color3.fromRGB(140, 40, 140)),    -- soft magenta
		ColorSequenceKeypoint.new(0.3, Color3.fromRGB(180, 60, 180)),     -- mid-tone magenta
		ColorSequenceKeypoint.new(0.5, Color3.fromRGB(80, 0, 80)),        -- shadow dip
		ColorSequenceKeypoint.new(0.65, Color3.fromRGB(160, 50, 160)),    -- glow edge
		ColorSequenceKeypoint.new(0.85, Color3.fromRGB(100, 20, 100)),    -- fading out
		ColorSequenceKeypoint.new(1, Color3.fromRGB(100, 0, 100)),        -- loop back to base
	})
	return Gradient
end