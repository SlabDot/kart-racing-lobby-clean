local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local TweenService = game:GetService("TweenService")
local SoundService = game:GetService("SoundService")
local Debris = game:GetService("Debris")
local GroupService = game:GetService("GroupService")
local ProximityPromptService = game:GetService("ProximityPromptService")

local player = Players.LocalPlayer
local rewardEvent = Remotes.GroupRewardEvent
local GROUP_ID = 4871238 

local gui = script.Parent
local frame = gui:WaitForChild("Frame")
local joinButton = frame:FindFirstChild("JoinButton", true)
local closeButton = frame:FindFirstChild("CloseButton", true)
local giftButton = gui:FindFirstChild("GiftButton", true)

-- 🌟 Custom Notification Function
local function showNotification(message)
	local sfx = Instance.new("Sound")
	sfx.SoundId = "rbxassetid://130119081561391"
	sfx.Volume = 1.5
	sfx.Parent = SoundService
	sfx:Play()
	Debris:AddItem(sfx, 3)

	local playerGui = player:WaitForChild("PlayerGui")
	local screenGui = playerGui:FindFirstChild("RewardNotificationGui")
	if not screenGui then
		screenGui = Instance.new("ScreenGui")
		screenGui.Name = "RewardNotificationGui"
		screenGui.Parent = playerGui
	end

	local oldLabel = screenGui:FindFirstChild("NoticeText")
	if oldLabel then oldLabel:Destroy() end

	local label = Instance.new("TextLabel")
	label.Name = "NoticeText"
	label.Size = UDim2.new(0.8, 0, 0.1, 0)
	label.Position = UDim2.new(0.1, 0, -0.1, 0) 
	label.BackgroundTransparency = 1
	label.FontFace = Font.fromName("PressStart2P", Enum.FontWeight.Bold)
	label.Text = message
	label.TextColor3 = Color3.fromRGB(0, 150, 255)
	label.TextStrokeColor3 = Color3.fromRGB(255, 255, 255)
	label.TextStrokeTransparency = 0
	label.TextScaled = true
	label.Parent = screenGui

	local popIn = TweenService:Create(label, TweenInfo.new(0.3, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {Position = UDim2.new(0.1, 0, 0.05, 0)})
	popIn:Play()

	task.delay(2.5, function()
		if label then
			local fadeOut = TweenService:Create(label, TweenInfo.new(0.5), {TextTransparency = 1, TextStrokeTransparency = 1})
			fadeOut:Play()
			fadeOut.Completed:Connect(function() label:Destroy() end)
		end
	end)
end

-- 🛠️ THE UNIVERSAL CLAIM LOGIC
local function attemptClaim()
	local success, isInGroup = pcall(function()
		return player:IsInGroup(GROUP_ID)
	end)

	if success and isInGroup then
		showNotification("Checking reward status...")
		rewardEvent:FireServer()
	else
		local sfx = Instance.new("Sound")
		sfx.SoundId = "rbxassetid://130119081561391"
		sfx.Volume = 1.5
		sfx.Parent = SoundService
		sfx:Play()
		Debris:AddItem(sfx, 3)

		frame.Visible = true
	end
end

-- 📡 CONFIGURE ALL PROMPTS IN PLOTS
task.spawn(function()
	local plotsFolder = workspace:WaitForChild("Plots", 10)
	if plotsFolder then
		for _, plot in pairs(plotsFolder:GetChildren()) do
			-- Searches the entire plot for the ClaimPrompt, no matter what folder it is in!
			local prompt = plot:FindFirstChild("ClaimPrompt", true) 
			if prompt then
				prompt.MaxActivationDistance = 20
				prompt.RequiresLineOfSight = false
				prompt.UIOffset = Vector2.new(0, 0) 
			end
		end
	end
end)

-- 📡 SECURELY CONNECT TO PROMPTS DYNAMICALLY 
ProximityPromptService.PromptTriggered:Connect(function(prompt, triggeredPlayer)
	if prompt.Name == "ClaimPrompt" and triggeredPlayer == player then
		attemptClaim()
	end
end)

-- 🎁 CONNECT GIFT BUTTON
if giftButton then
	giftButton.MouseButton1Click:Connect(attemptClaim)
end

-- 🔗 JOIN & CLOSE BUTTON LOGIC
if joinButton then
	joinButton.MouseButton1Click:Connect(function()
		local success, result = pcall(function()
			return GroupService:PromptJoinAsync(GROUP_ID)
		end)

		if success then
			if result == Enum.GroupMembershipStatus.Joined or result == Enum.GroupMembershipStatus.AlreadyMember then
				showNotification("Verifying group status...")
				task.wait(1.5) 

				local isActuallyInGroup = false
				pcall(function() isActuallyInGroup = player:IsInGroup(GROUP_ID) end)

				if isActuallyInGroup then
					showNotification("Successfully verified group!")
					frame.Visible = false
					rewardEvent:FireServer()
				else
					showNotification("Could not verify. Try clicking the antenna again!")
					frame.Visible = false 
				end

			elseif result == Enum.GroupMembershipStatus.JoinRequestPending then
				showNotification("Group join request sent!")
				frame.Visible = false
			elseif result == Enum.GroupMembershipStatus.None then
				showNotification("Join the group to claim your exclusive!")
			end
		else
			warn("🚨 Failed to prompt group join: " .. tostring(result))
			showNotification("Error! Please check the game description to join.")
		end
	end)
end

if closeButton then
	closeButton.MouseButton1Click:Connect(function()
		frame.Visible = false
	end)
end

-- Listen for Server Responses (Success or Error messages)
rewardEvent.OnClientEvent:Connect(function(success, message)
	showNotification(message)
end)