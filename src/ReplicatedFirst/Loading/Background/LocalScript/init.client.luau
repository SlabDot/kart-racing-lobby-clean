local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")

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

-- Deliberately NOT SoundKit and NOT on the SFX bus: this plays before ReplicatedStorage has
-- replicated and before the player's settings exist, so a routed sound would be gambling on both.
-- The boot sting is the one thing in the game that always plays. Parented to SoundService, or the
-- boot script's Destroy cuts it off mid-note. Built at script load, played on the logo's first
-- move: the 3s before that is a dead hold, and a sting spent under a black screen is a sting nobody
-- hears land.
local sting = Instance.new("Sound")
sting.Name = "LogoSting"
sting.SoundId = "rbxassetid://95134665043844"
sting.Volume = 0.8
sting.Parent = SoundService

local function RunLoadingScreen()
	spr.stop(UI.Logo.Wheel.UIScale,"Scale")
	UI.Logo.Wheel.Position = UDim2.fromScale(1.3,0.468)
	UI.Logo.Flame.Position = UDim2.fromScale(1.3,0.44)
	UI.Logo.Wheel.UIScale.Scale = 1
	UI.Logo.Flame.ImageTransparency = 0
	
	UI.Logo.Based.Size = UDim2.fromScale(0,0.117)
	UI.Logo.Based.Visible = true
	
	task.wait(3)

	sting:Play()
	TweenService:TweenBounce(UI.Logo.Based,{
		Size = UDim2.fromScale(0.251,0.117)
	})
	
	task.wait(1.5)
	
	--task.wait(.15)
	
	--[[TweenService:TweenBounce(UI.Logo.Wheel.UIScale, {
		Scale = 1
	})
	
	task.wait(.1)
	
	TweenService:Tween(UI.Logo.Flame,TweenInfo.new(.25),{
		ImageTransparency = 0
	})
	
	task.wait(.5)]]
	
	local duration = 1.5
	local spins = 5
	local t = 0
	local wheelSpin

	wheelSpin = RunService.RenderStepped:Connect(function(dt)
		t += dt
		local progress = math.min(t / duration, 1)
		local eased = 1 - (1 - progress) ^ 3  -- ease out cubic, tweak the exponent for more/less slowdown

		UI.Logo.Wheel.Rotation = -(spins * 360) * eased

		if progress >= 1 then
			UI.Logo.Wheel.Rotation = 0
			wheelSpin:Disconnect()
		end
	end)
	
	TweenService:Tween(UI.Logo.Wheel,TweenInfo.new(1.5),{
		Position = UDim2.fromScale(0.322,0.468)
	})
	TweenService:Tween(UI.Logo.Flame,TweenInfo.new(1.5),{
		Position = UDim2.fromScale(0.322,0.44)
	})
	
	task.wait(.625)
	
	TweenService:Tween(UI.Logo.Based,TweenInfo.new(.375),{
		Size = UDim2.fromScale(0.251,0);
		ImageTransparency = 1;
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
		local flightTime = .3
		local velX = (targetX - startX) / flightTime
		local velY = (targetY - startY - 0.5 * gravity * flightTime * flightTime) / flightTime
		local spinDir = math.random(0, 1) == 0 and 1 or -1
		local spins = 2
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

		task.wait(.1)
	end
	
	task.wait(.5)
	
	TweenService:TweenBounce(UI.Logo.UIScale, {
		Scale = 1.25
	})
	TweenService:Tween(UI.Logo.Colored,TweenInfo.new(.25),{ImageTransparency = 0})
	
	for _, v in UI.Logo:GetChildren() do
		if v:IsA("ImageLabel") and v.Name ~= "Colored" then
			TweenService:Tween(v,TweenInfo.new(.25),{ImageTransparency = 1})
		end
	end
	
	task.wait(2)
	
	TweenService:Tween(UI,TweenInfo.new(5),{BackgroundTransparency = 1})
end

RunLoadingScreen()

-- Tell the ReplicatedFirst boot script the sequence has played out. Without this it holds only on
-- game.Loaded + leaderstats, and a cached load satisfies both in about two seconds -- which cut the
-- logo off somewhere around the letters flying in. The 5s background fade above is deliberately NOT
-- waited on: it starts here, and the boot script's own fade-and-destroy takes over from it.
UI.Parent:SetAttribute("IntroDone", true)