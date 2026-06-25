--@title: LoadingScreen (boot)
--[[@description:
	The whole boot loading screen in one script. Removes the Roblox default, moves this
	authored "Loading" GUI out of ReplicatedFirst into PlayerGui so it renders, plays the
	logo intro, and holds until game.Loaded (world replicated) + player.leaderstats (a
	data-ready proxy: DataService builds leaderstats once the profile loads), then fades out.
	A failsafe guarantees the overlay never traps the player. (Tweener/Spring are the tween
	library it leans on for the bounce.) ]]

local ReplicatedFirst = game:GetService("ReplicatedFirst")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local RbxTween = game:GetService("TweenService")

ReplicatedFirst:RemoveDefaultLoadingScreen()

local TweenService = require(script:WaitForChild("Tweener"))
local spr = require(script.Tweener:WaitForChild("Spring"))

local plr = Players.LocalPlayer
local playerGui = plr:WaitForChild("PlayerGui")

local UI = script.Parent -- Background frame
local loadingGui = UI.Parent -- the Loading ScreenGui
loadingGui.IgnoreGuiInset = true
loadingGui.DisplayOrder = 1000
loadingGui.ResetOnSpawn = false
loadingGui.Parent = playerGui

local FAILSAFE_SECONDS = 30
local introDone = false

-- Live load-time readout on the boot screen ("how long did it take"), counting from script start.
local startClock = os.clock()
local timerLabel = Instance.new("TextLabel")
timerLabel.Name = "LoadTimer"
timerLabel.AnchorPoint = Vector2.new(0.5, 1)
timerLabel.Position = UDim2.fromScale(0.5, 0.97)
timerLabel.Size = UDim2.fromScale(0.6, 0.06)
timerLabel.BackgroundTransparency = 1
timerLabel.Font = Enum.Font.GothamBold
timerLabel.TextScaled = true
timerLabel.TextColor3 = Color3.fromRGB(230, 230, 245)
timerLabel.TextStrokeTransparency = 0.5
timerLabel.Text = "0.0s"
timerLabel.ZIndex = 100
timerLabel.Parent = UI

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
	UI.Logo.Wheel.Position = UDim2.fromScale(1.3,0.468)
	UI.Logo.Flame.Position = UDim2.fromScale(1.3,0.44)
	UI.Logo.Wheel.UIScale.Scale = 1
	UI.Logo.Flame.ImageTransparency = 0

	UI.Logo.Based.Size = UDim2.fromScale(0,0.117)
	UI.Logo.Based.Visible = true

	task.wait(3)

	TweenService:TweenBounce(UI.Logo.Based,{
		Size = UDim2.fromScale(0.251,0.117)
	})

	task.wait(1.5)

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

	-- Hold the assembled logo here; the gate below fades + removes the GUI once the game has
	-- actually loaded, instead of auto-fading on a fixed timer.
	introDone = true
end

local function ready(): boolean
	return game:IsLoaded() and plr:FindFirstChild("leaderstats") ~= nil
end

local function fadeOutAndDestroy()
	local TIME = 0.5
	for _, d in loadingGui:GetDescendants() do
		if d:IsA("ImageLabel") or d:IsA("ImageButton") then
			RbxTween:Create(d, TweenInfo.new(TIME), { ImageTransparency = 1 }):Play()
		elseif d:IsA("TextLabel") or d:IsA("TextButton") then
			RbxTween:Create(d, TweenInfo.new(TIME), { TextTransparency = 1, BackgroundTransparency = 1 }):Play()
		elseif d:IsA("Frame") or d:IsA("CanvasGroup") then
			RbxTween:Create(d, TweenInfo.new(TIME), { BackgroundTransparency = 1 }):Play()
		end
	end
	task.wait(TIME + 0.05)
	loadingGui:Destroy()
end

task.spawn(RunLoadingScreen)

-- Hold until the intro has fully played AND the game is actually ready (failsafe-bounded), so
-- a fast load never destroys the GUI mid-animation. The label ticks the elapsed load time.
local deadline = os.clock() + FAILSAFE_SECONDS
while (not introDone or not ready()) and os.clock() < deadline do
	timerLabel.Text = string.format("Loading… %.1fs", os.clock() - startClock)
	task.wait(0.1)
end

timerLabel.Text = string.format("Loaded in %.1fs", os.clock() - startClock)
task.wait(0.6)

-- Short "get ready" countdown before handing over to the game.
for n = 3, 1, -1 do
	timerLabel.Text = tostring(n)
	task.wait(0.6)
end

fadeOutAndDestroy()
