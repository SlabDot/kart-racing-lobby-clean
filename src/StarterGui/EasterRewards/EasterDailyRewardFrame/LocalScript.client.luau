task.spawn(function()
	for _,v in script.Parent:GetDescendants() do
		if v:IsA("TextButton") or v:IsA("ImageButton") then
			v.MouseEnter:Connect(function()
				if v:GetAttribute("Used") then return end

				if not v:GetAttribute("OldSize") then
					v:SetAttribute("OldSize", v.Size)
				end

				v:SetAttribute("Used", true)
				v:TweenSize(v.size + UDim2.new(0.01,0,0.01,0),Enum.EasingDirection.Out,Enum.EasingStyle.Sine,0.1,true)
			end)

			v.MouseLeave:Connect(function()
				v:SetAttribute("Used", false)
				if not v:GetAttribute("OldSize") then return end
				v:TweenSize(v:GetAttribute("OldSize"),Enum.EasingDirection.Out,Enum.EasingStyle.Sine,0.1,true)
			end)
		end
	end
end)	


script.Parent.Parent.Parent.EasterGui.EventButton.MouseButton1Click:Connect(function()
	script.Parent.Visible = not script.Parent.Visible
end)

script.Parent.Close.MouseButton1Click:Connect(function()
	script.Parent.Visible = false
end)