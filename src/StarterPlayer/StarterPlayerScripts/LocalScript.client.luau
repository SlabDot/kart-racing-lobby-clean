local GuiService = game:GetService("GuiService")

GuiService.MenuOpened:Connect(function()
	script["ADD Cash"]:Play()
end)