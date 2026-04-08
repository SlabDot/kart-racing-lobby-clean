local EasterRewardClient = {}

--Servoces--
local CS = game:GetService("CollectionService")
local RPS = game:GetService("ReplicatedStorage")

--Instances--
local LocalPlayer = game.Players.LocalPlayer
local EasterGui = LocalPlayer.PlayerGui:WaitForChild("EasterRewards",30)
if not EasterGui then return end

--Connections--
local EasterRewards_Function = RPS:WaitForChild("RemoteEvents"):WaitForChild("EasterRewards")

--Vars--
local TimerValue = 10
local TimeLeft = 86400
--local TimeLeft = 10

local cooldown = 0
local isClaiming = false
local activeTimerId = 0

local products = {
	[1] = 3569691829,
	[2] = 3569695424,
	[3] = 3569695524,
	[4] = 3569695607,
	[5] = 3569700297,
	[6] = 3569700341,
}

local function ShouldStartTimer(nextDay, unlockedUntil)
	if not nextDay then
		return false
	end

	if nextDay == 1 then
		return false
	end

	if TimeLeft <= 0 then
		return false
	end

	return nextDay > unlockedUntil
end

local Frames = {}
for _, frame : Frame in ipairs(CS:GetTagged("EasterFrames")) do
	if not frame:IsDescendantOf(EasterGui) then continue end
	table.insert(Frames,frame)
	frame.Claim.Visible = false
end

function EasterRewardClient.TrackSkipButton()
	local skipButton = EasterGui.EasterDailyRewardFrame.Skip
	local MPS = game:GetService("MarketplaceService")

	skipButton.MouseButton1Click:Connect(function()
		local result = EasterRewards_Function:InvokeServer({Action = "GetData"})

		local unlockedUntil = result.UnlockedUntil or GetClaimedCount(result)
		local nextDay = unlockedUntil + 1

		if nextDay > 7 then
			print("All days unlocked")
			return
		end

		local productId = products[unlockedUntil]
		if not productId then
			return
		end

		print("Buying product ", productId, "to unlock day", nextDay)
		MPS:PromptProductPurchase(game.Players.LocalPlayer, productId)
	end)
end

function EasterRewardClient.Init()
	local result = EasterRewards_Function:InvokeServer({Action = "GetData"})
	TimeLeft = result.TimeLeft or TimeLeft

	local claimedCount = GetClaimedCount(result)
	local nextDay = GetNextUnclaimedDay(result)
	local unlockedUntil = result.UnlockedUntil or claimedCount

	for _, frame in ipairs(Frames) do
		local day = tonumber(frame.Name)
		if not day then continue end

		if table.find(result.Claimed, day) then
			frame:SetAttribute("Claimed", true)
			AddClaimButton(frame, "Claimed")
		elseif day <= unlockedUntil then
			frame:SetAttribute("CanClaim", true)
			AddClaimButton(frame, "Claim")
		elseif day == nextDay then
			if result.TimeLeft <= 0 or day == 1 then
				AddClaimButton(frame, "Claim")
				frame:SetAttribute("CanClaim", true)
			else
				AddClaimButton(frame, "Wait")
				frame:SetAttribute("TimerEnabled", true)
			end
		else
			AddClaimButton(frame, "Wait")
			frame.Claim.Title.Text = "Day "..day
		end

		ConnectClaimButton(frame, day)
	end

	if ShouldStartTimer(nextDay, unlockedUntil) then
		StartTimer(nextDay)
	end

	EasterRewardClient.TrackSkipButton()

	LocalPlayer:GetAttributeChangedSignal("EasterUnlockedDay"):Connect(function()
		local unlockedDay = LocalPlayer:GetAttribute("EasterUnlockedDay")
		if not unlockedDay then return end

		for _, frame in ipairs(Frames) do
			local day = tonumber(frame.Name)
			if day == unlockedDay and not frame:GetAttribute("Claimed") then
				frame:SetAttribute("CanClaim", true)
				frame:SetAttribute("TimerEnabled", false)
				frame:SetAttribute("ClaimConnected", false)
				AddClaimButton(frame, "Claim")
				ConnectClaimButton(frame, day)
			end
		end
	end)
end

function Timer(nextDay : number)
	local timerId = activeTimerId
	while true do
		task.wait(1)
		if timerId ~= activeTimerId then
			return
		end
		for _, frame in ipairs(Frames) do
			if not frame:GetAttribute("TimerEnabled") then continue end
			if frame:GetAttribute("Claimed") then continue end
			if tonumber(frame.Name) ~= nextDay then continue end

			TimeLeft -= 1
			frame.Claim.Title.Text = FormatTimeHourly(TimeLeft)

			if TimeLeft <= 0 then
				frame:SetAttribute("CanClaim",true)
				frame:SetAttribute("TimerEnabled", false)
				frame:SetAttribute("ClaimConnected",false)
				AddClaimButton(frame,"Claim")
				ConnectClaimButton(frame, nextDay)
				return
			end
		end
	end
end

function ConnectClaimButton(frame : Frame,day : number)
	if frame:GetAttribute("ClaimConnected") then return end
	frame:SetAttribute("ClaimConnected",true)

	frame.Claim.MouseButton1Click:Connect(function()
		if isClaiming then
			return
		end

		if time() - cooldown < 0.5 then
			return
		end

		isClaiming = true
		cooldown = time()

		local function ReleaseClaimLock()
			isClaiming = false
		end

		if frame:GetAttribute("Claimed") then
			ReleaseClaimLock()
			return
		elseif not frame:GetAttribute("CanClaim") then
			ReleaseClaimLock()
			return
		end

		local invokeSuccess, success, newData, wasLastDay = pcall(function()
			return EasterRewards_Function:InvokeServer({Action = "Claim",Day = day})
		end)

		if invokeSuccess and success then
			TimeLeft = newData.TimeLeft or TimeLeft
			ResetUI(newData)
		end

		ReleaseClaimLock()
	end)
end

function ResetUI(result : any)

	--print("reseting")

	local claimedCount = GetClaimedCount(result)
	local nextDay = GetNextUnclaimedDay(result)
	local unlockedUntil = result.UnlockedUntil or claimedCount

	TimeLeft = result.TimeLeft or 0
	activeTimerId += 1

	for _, frame in ipairs(Frames) do

		local day = tonumber(frame.Name)
		--print(frame,day)

		if not day then continue end

		frame:SetAttribute("TimerEnabled", false)
		frame:SetAttribute("CanClaim",false)
		frame:SetAttribute("Claimed",false)


		if table.find(result.Claimed, day) then
			frame:SetAttribute("Claimed", true)
			AddClaimButton(frame, "Claimed")
		elseif unlockedUntil >= day or (day == nextDay and (TimeLeft <= 0 or day == 1)) then
			frame:SetAttribute("CanClaim", true)
			AddClaimButton(frame, "Claim")
		elseif day == nextDay then
			if TimeLeft <= 0 then
				frame:SetAttribute("CanClaim", true)
				AddClaimButton(frame, "Claim")
			else
				frame:SetAttribute("TimerEnabled", true)
				AddClaimButton(frame, "Wait")
			end
		else
			AddClaimButton(frame, "Wait")
			frame.Claim.Title.Text = "Day " .. tostring(day)
		end

		frame:SetAttribute("ClaimConnected",false)
		ConnectClaimButton(frame,day)
	end

	if ShouldStartTimer(nextDay, unlockedUntil) then
		StartTimer(nextDay)
	end

end

function GetClaimedCount(result)
	local claimedCount = 0
	for _, _ in ipairs(result.Claimed) do
		claimedCount += 1
	end
	return claimedCount
end

function GetNextUnclaimedDay(result)
	for day = 1, 7 do
		if not table.find(result.Claimed, day) then
			return day
		end
	end
	return nil
end

function StartTimer(nextDay : number)
	activeTimerId += 1
	task.spawn(Timer, nextDay)
end

function FormatTimeHourly(seconds: number): string
	seconds = math.max(0, math.floor(seconds))

	local hours = math.floor(seconds / 3600)
	local minutes = math.floor((seconds % 3600) / 60)
	local secs = seconds % 60

	return string.format("%02d:%02d:%02d", hours, minutes, secs)
end

function AddClaimButton(frame,claimType)
	local btn = script.btns[claimType]:Clone()
	btn.Position = frame.Claim.Position
	btn.Size = frame.Claim.Size
	btn.Name = "Claim"

	for _, item in ipairs(frame:GetChildren()) do
		if not item:IsA("ImageButton") then continue end
		item:Destroy()
	end

	btn.Parent = frame
end

return EasterRewardClient
