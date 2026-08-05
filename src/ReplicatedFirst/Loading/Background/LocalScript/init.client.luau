local ContentProvider = game:GetService("ContentProvider")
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
local sting = script:WaitForChild("Sound")

local HOLD = 3
local PRELOAD_TIMEOUT = 8

local TIP_SWAP = 12
local TIP_FADE = 0.25
local Tips = require(script:WaitForChild("Tips"))

local ContentProvider = game:GetService("ContentProvider")

local Parent = script.Parent.Logo
local assetsToPreload = {
	"rbxassetid://113353170954981";
	"rbxassetid://127215582102240";
	"rbxassetid://109451393730187";
	"rbxassetid://129959403713532";
	"rbxassetid://71463351453414";
	"rbxassetid://134631900346656";
	"rbxassetid://104239068016387";
	"rbxassetid://120491488782916";
	"rbxassetid://94632415955272";
	"rbxassetid://129800242053058";
	Parent.A;
	Parent.Based;
	Parent.E;
	Parent.E2;
	Parent.Flame;
	Parent.K;
	Parent.R;
	Parent.T;
	Parent.V;
	Parent.Wheel;
	
	sting;
	"rbxassetid://95134665043844";
}


-- PreloadAsync automatically yields this script until ALL items in the table finish loading

-- The logo pops in letter by letter, so an uncached image reads as a missing letter rather than as a
-- slow one. PreloadAsync has no timeout of its own and one dead id stalls the whole batch, so it runs
-- off-thread and the sequence starts regardless once the deadline passes.
local function preloadArt()
	local assets: { Instance } = { sting }
	for _, d in UI:GetDescendants() do
		if (d:IsA("ImageLabel") or d:IsA("ImageButton")) and d.Image ~= "" then
			table.insert(assets, d)
		end
	end

	local done = false
	task.spawn(function()
		pcall(ContentProvider.PreloadAsync, ContentProvider, assets)
		done = true
	end)

	local deadline = os.clock() + PRELOAD_TIMEOUT
	while not done and os.clock() < deadline do
		task.wait(0.05)
	end
	if not done then
		warn(`[LoadingScreen] intro art not cached after {PRELOAD_TIMEOUT}s; playing anyway`)
	end
end

-- Drawn from a shuffled bag rather than math.random each swap, so a short boot can't show you the
-- same tip twice while the pool still has twenty unseen ones in it.
local function runTips()
	local label = UI:FindFirstChild("Tip")
	if not (label and label:IsA("TextLabel")) then
		return
	end
	local rest = label.TextTransparency
	local bag: { string } = {}
	local function draw(): string
		if #bag == 0 then
			bag = Tips.all()
			for i = #bag, 2, -1 do
				local j = math.random(i)
				bag[i], bag[j] = bag[j], bag[i]
			end
		end
		return table.remove(bag) :: string
	end

	label.Text = draw()
	task.spawn(function()
		-- The boot script fades the whole overlay out; a swap landing mid-fade would pull the tip back
		-- to full opacity as the screen leaves.
		local function leaving(): boolean
			return label.Parent == nil or UI.Parent:GetAttribute("FadingOut") == true
		end
		while not leaving() do
			task.wait(TIP_SWAP)
			if leaving() then
				break
			end
			TweenService:Tween(label, TweenInfo.new(TIP_FADE), { TextTransparency = 1 })
			task.wait(TIP_FADE + 0.05)
			label.Text = draw()
			TweenService:Tween(label, TweenInfo.new(TIP_FADE), { TextTransparency = rest })
		end
	end)
end

local function RunLoadingScreen()
	spr.stop(UI.Logo.Wheel.UIScale,"Scale")
	UI.Logo.Wheel.Position = UDim2.fromScale(1.3,0.468)
	UI.Logo.Flame.Position = UDim2.fromScale(1.3,0.44)
	UI.Logo.Wheel.UIScale.Scale = 1
	UI.Logo.Flame.ImageTransparency = 0
	
	UI.Logo.Based.Size = UDim2.fromScale(0,0.117)
	UI.Logo.Based.Visible = true
	
	for _, v in UI.Logo:GetChildren() do
		if v:FindFirstChild("UIGradient") then
			v.UIGradient.Enabled = false
		end
	end
	
	ContentProvider:PreloadAsync(assetsToPreload)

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
	
	local duration = 2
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
	
	TweenService:Tween(UI.Logo.Wheel,TweenInfo.new(2),{
		Position = UDim2.fromScale(0.322,0.468)
	})
	TweenService:Tween(UI.Logo.Flame,TweenInfo.new(2),{
		Position = UDim2.fromScale(0.322,0.44)
	})
	
	task.wait(.8)
	
	TweenService:Tween(UI.Logo.Based,TweenInfo.new(.375),{
		Size = UDim2.fromScale(0.251,0);
		ImageTransparency = 1;
	})
	
	for index, letter in Letters do
		local startPos  = UI.Logo.Wheel.Position
		
		letter.Position = startPos
		letter.ImageTransparency = 1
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
		TweenService:Tween(letter,TweenInfo.new(.35),{
			ImageTransparency = 0
		})

		task.wait(.1)
	end
	
	task.wait(.5)
	
	for _, v in UI.Logo:GetChildren() do
		if v:FindFirstChild("UIGradient") then
			v.UIGradient.Enabled = true
		end
	end
	
	TweenService:TweenBounce(UI.Logo.UIScale, {
		Scale = 1.25
	})
	TweenService:TweenBounce(UI.Logo, {
		Position = UDim2.fromScale(0.5,0.525)
	})
	
	task.wait(2)
	
	TweenService:Tween(UI,TweenInfo.new(5),{BackgroundTransparency = 1})
end

runTips()
RunLoadingScreen()

-- Tell the ReplicatedFirst boot script the sequence has played out. Without this it holds only on
-- game.Loaded + leaderstats, and a cached load satisfies both in about two seconds -- which cut the
-- logo off somewhere around the letters flying in. The 5s background fade above is deliberately NOT
-- waited on: it starts here, and the boot script's own fade-and-destroy takes over from it.
UI.Parent:SetAttribute("IntroDone", true)