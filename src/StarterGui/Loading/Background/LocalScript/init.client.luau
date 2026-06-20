local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local TweenService = require(script:WaitForChild("Tweener"))
local spr = require(script.Tweener:WaitForChild("Spring"))

local plr = Players.LocalPlayer
local UI = script.Parent

local Letters = {
	[1] = UI.Logo.E2;
	[2] = UI.Logo.K;
	[3] = UI.Logo.A;
	[4] = UI.Logo.T;
	[5] = UI.Logo.R;
	[6] = UI.Logo.E;
	[7] = UI.Logo.V;
}

local function RunLoadingScreen()
	spr.stop(UI.Logo.Wheel.UIScale,"Scale")
	UI.Logo.Wheel.UIScale.Scale = 0
	UI.Logo.Flame.ImageTransparency = 1
	
	task.wait(3)
	
	TweenService:TweenBounce(UI.Logo.Wheel.UIScale, {
		Scale = 1
	})
	
	task.wait(.1)
	
	TweenService:Tween(UI.Logo.Flame,TweenInfo.new(.25),{
		ImageTransparency = 0
	})
	
	task.wait(.5)
	
	TweenService:Tween(UI.Logo.Wheel,TweenInfo.new(.5),{
		Position = UI.OriginalLogoPositions.Wheel.Position;
		Rotation = 360
	})
	TweenService:Tween(UI.Logo.Flame,TweenInfo.new(.5),{
		Position = UI.OriginalLogoPositions.Flame.Position
	})
	
	for index, letter in Letters do
		local startPos  = UI.Logo.Wheel.Position
		
		letter.Position = startPos
		letter.Visible = true
		spr.stop(letter.UIScale,"Scale")
		
		letter.UIScale.Scale = 0
		local targetPos = UI.OriginalLogoPositions[letter.Name].Position
		local screenSize = plr.PlayerGui.Loading.AbsoluteSize
		local startX  = startPos.X.Scale  * screenSize.X
		local startY  = startPos.Y.Scale  * screenSize.Y
		local targetX = targetPos.X.Scale * screenSize.X
		local targetY = targetPos.Y.Scale * screenSize.Y
		local gravity = math.random(600, 850)
		local flightTime = .2
		local velX = (targetX - startX) / flightTime
		local velY = (targetY - startY - 0.5 * gravity * flightTime * flightTime) / flightTime
		local spinDir = math.random(0, 1) == 0 and 1 or -1
		local spins = 1
		local rotVel = spinDir * (spins * 360) / flightTime
		local t = 0
		
		local conn
		conn = RunService.RenderStepped:Connect(function(dt)
			t += dt
			local x = startX + velX * t
			local y = startY + velY * t + 0.5 * gravity * t * t
			letter.Rotation = rotVel * t
			letter.Position = UDim2.fromScale(x / screenSize.X, y / screenSize.Y)
			if t >= flightTime then
				letter.Rotation = 0
				letter.Position = targetPos
				conn:Disconnect()
			end
		end)
		
		TweenService:TweenBounce(letter.UIScale, {
			Scale = 1
		})

		task.wait(.05)
	end
	
	task.wait(2)
	
	TweenService:Tween(UI.Logo.Colored,TweenInfo.new(3),{ImageTransparency = 0})
	for _, v in UI.Logo:GetChildren() do
		if v:IsA("ImageLabel") and v.Name ~= "Colored" then
			if v.Name ~= "Flame" then
				TweenService:Tween(v,TweenInfo.new(3),{ImageTransparency = 1})
			else
				TweenService:Tween(v,TweenInfo.new(.5),{ImageTransparency = 1})
			end
		end
	end
	
	task.wait(2)
end

RunLoadingScreen()