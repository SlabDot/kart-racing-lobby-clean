script.Parent.RainingTacos:Play()

local colors = {
	Color3.new(0, 1, 0.164706),
	Color3.new(0.85098, 0, 1),
	Color3.new(0, 0.94902, 1),
	Color3.new(1, 0, 0),
	Color3.new(1, 0.882353, 0),
	Color3.new(0.45098, 0, 1),
	Color3.new(0, 0.482353, 1)
}

while true do
	for _,color in pairs(colors) do
		script.Parent.Frame.BackgroundColor3 = color
		task.wait(.8)
	end
end