script.Parent.scream2:Play()

for i = 1,4 do
	local c = script.Parent.scream:Clone()
	
	c.Parent = script.Parent

	task.wait(.1)
	c:Play()
	
end