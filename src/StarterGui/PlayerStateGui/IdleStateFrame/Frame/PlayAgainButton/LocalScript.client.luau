

local LocalPlayer = game.Players.LocalPlayer
local btn = script.Parent

btn.Visible = false

--btn:GetPropertyChangedSignal("Visible"):Connect(function()
--	if btn.Visible then
--		btn.Tmer.Text = "10s"
--		task.wait(1)
--		runTimer()
--	end
--end)

LocalPlayer:GetAttributeChangedSignal("Stealer"):Connect(function()
	if not LocalPlayer:GetAttribute("Stealer") then return end
	LocalPlayer:SetAttribute("Stealer",nil)
	btn.Tmer.Text = "10s"
	task.wait(1)
	runTimer()
end)

function runTimer()
	warn("run timer")
	btn.Visible = true
	btn.Tmer.Text = "10s"
	local timeLeft = 10
	while task.wait(1) do
		
		if not LocalPlayer.Character or not LocalPlayer.Character:FindFirstChild("Humanoid") or LocalPlayer.Character.Humanoid.Sit then
			btn.Visible = false
			break
		end
		
		btn.Tmer.Text = timeLeft .. "s"
		timeLeft -= 1
		if timeLeft<=0 then
			btn.Visible = false
			break
		end
	end
end