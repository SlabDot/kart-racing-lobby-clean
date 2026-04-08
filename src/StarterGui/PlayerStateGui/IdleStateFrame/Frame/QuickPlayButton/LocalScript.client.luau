game.RunService.RenderStepped:Connect(function()
	if game.Players.LocalPlayer.PlayerGui.EventSpinnerGui.SpinnerFrame.Visible then return end
	script.Parent.Title.TextTransparency = 0
	script.Parent.Title.UIStroke.Transparency = 0
	script.Parent.Visible = true
	script.Parent.Title.UIStroke.Enabled = true
end)

game.Players.LocalPlayer.PlayerGui:WaitForChild("EventSpinnerGui"):WaitForChild("SpinnerFrame"):GetPropertyChangedSignal("Visible"):Connect(function()
	script.Parent.Visible = not game.Players.LocalPlayer.PlayerGui.EventSpinnerGui.SpinnerFrame.Visible		
end)