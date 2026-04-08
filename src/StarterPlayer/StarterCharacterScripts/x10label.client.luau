

workspace:WaitForChild("Configuration"):WaitForChild("x10Luck").Changed:Connect(function()
	if workspace.Configuration.x10Luck.Value then
		local bb = script.Parent:FindFirstChildWhichIsA("BillboardGui")

		if bb then
			script.x10LuckLabel:Clone().Parent = bb
		end
	else
		local bb = script.Parent:FindFirstChildWhichIsA("BillboardGui")

		if bb then
			if bb:FindFirstChild(script.x10LuckLabel.Name) then
				bb:FindFirstChild(script.x10LuckLabel.Name):Destroy()
			end
		end
	end
end)

if workspace:WaitForChild("Configuration"):WaitForChild("x10Luck").Value then
	local bb = script.Parent:FindFirstChildWhichIsA("BillboardGui")

	if bb then
		script.x10LuckLabel:Clone().Parent = bb
	else
		repeat
			task.wait()
		until script.Parent:FindFirstChildWhichIsA("BillboardGui")
		
		script.x10LuckLabel:Clone().Parent = script.Parent:FindFirstChildWhichIsA("BillboardGui")
	end
end