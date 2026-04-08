local DailyRewardClient = {}
DailyRewardClient.__index = DailyRewardClient

-- Services
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Instances
local LocalPlayer = Players.LocalPlayer
local DailyGui = LocalPlayer.PlayerGui:WaitForChild("DailyGui", 30)
if not DailyGui then
	return {}
end

-- Remotes
local DailyRewards_Function = ReplicatedStorage:WaitForChild("RemoteEvents"):WaitForChild("DailyRewards")
local ServerMessage_BindableEvent = ReplicatedStorage:WaitForChild("BindableEvents"):WaitForChild("ServerMessage"):WaitForChild("ServerMessage")

-- Constants
local TOTAL_DAILY_REWARDS = 7
local DEFAULT_TIME_LEFT = 86400

function DailyRewardClient.new()
	local self = setmetatable({}, DailyRewardClient)

	self.DailyGui = DailyGui
	self.TimeLeft = DEFAULT_TIME_LEFT
	self.ClaimConnections = {}
	self.TimerThreadId = 0
	self.Frames = {}

	for _, frame: Frame in ipairs(CollectionService:GetTagged("DailyFrames")) do
		if not frame:IsDescendantOf(self.DailyGui) then continue end
		table.insert(self.Frames, frame)
		frame.Claim.Visible = false
	end

	return self
end

function DailyRewardClient:HasSkipAll()
	return LocalPlayer:GetAttribute("SkipAll") == true
end

function DailyRewardClient:GetNextUnclaimedDay(result)
	for day = 1, TOTAL_DAILY_REWARDS do
		if not table.find(result.Claimed, day) then
			return day
		end
	end
end

function DailyRewardClient:HasCompletedAllRewards(result)
	return result and type(result.Claimed) == "table" and #result.Claimed >= TOTAL_DAILY_REWARDS
end

function DailyRewardClient:CanClaimDay(day, nextDay, result)
	if self:HasSkipAll() then
		return not table.find(result.Claimed, day)
	end

	return nextDay and day == nextDay and result.TimeLeft <= 0
end

function DailyRewardClient:FormatTimeHourly(seconds: number): string
	seconds = math.max(0, math.floor(seconds))

	local hours = math.floor(seconds / 3600)
	local minutes = math.floor((seconds % 3600) / 60)
	local secs = seconds % 60

	return string.format("%02d:%02d:%02d", hours, minutes, secs)
end

function DailyRewardClient:SetWaitingButtonText(frame, day)
	if day == TOTAL_DAILY_REWARDS then
		frame.Claim.Title.Text = self:FormatTimeHourly(self.TimeLeft)
		return
	end

	frame.Claim.Title.Text = "Day " .. day
end

function DailyRewardClient:ConnectClaimButton(frame: Frame, day: number)
	if self.ClaimConnections[frame] then
		self.ClaimConnections[frame]:Disconnect()
		self.ClaimConnections[frame] = nil
	end

	self.ClaimConnections[frame] = frame.Claim.MouseButton1Click:Connect(function()
		if frame:GetAttribute("Claimed") then
			return
		elseif not frame:GetAttribute("CanClaim") and not self:HasSkipAll() then
			return
		end

		local currentData = DailyRewards_Function:InvokeServer({Action = "GetData"})
		if not currentData or not self:GetNextUnclaimedDay(currentData) then
			return
		end

		local success, newData, wasLastDay = DailyRewards_Function:InvokeServer({Action = "Claim"; Day = day})
		if success then
			self.TimeLeft = newData.TimeLeft
			self:ResetUI(newData)

			local nextDay = self:GetNextUnclaimedDay(newData)
			if nextDay or self:HasCompletedAllRewards(newData) then
				self:StartTimer(nextDay)
			end
		end

		if wasLastDay then
			self:ResetUI(newData)
			ServerMessage_BindableEvent:Fire("Daily Rewards Reset Timer Started")
			UISounds.PlaySound_ChairShop_Reset()
		end
	end)
end

function DailyRewardClient:AddClaimButton(frame, claimType)
	local btn = script.btns[claimType]:Clone()
	btn.Position = frame.Claim.Position
	btn.Size = frame.Claim.Size
	btn.Name = "Claim"

	for _, item in ipairs(frame:GetChildren()) do
		if not item:IsA("TextButton") then continue end
		item:Destroy()
	end

	btn.Parent = frame
	self:ConnectClaimButton(frame, tonumber(frame.Name))
end

function DailyRewardClient:RenderFrame(frame, day, result, nextDay)
	frame:SetAttribute("TimerEnabled", false)
	frame:SetAttribute("CanClaim", false)
	frame:SetAttribute("Claimed", false)

	if table.find(result.Claimed, day) then
		if day == TOTAL_DAILY_REWARDS and self:HasCompletedAllRewards(result) then
			frame:SetAttribute("Claimed", false)
			self:AddClaimButton(frame, "Wait")
			self:SetWaitingButtonText(frame, day)
		else
			frame:SetAttribute("Claimed", true)
			self:AddClaimButton(frame, "Claimed")
		end
	elseif self:CanClaimDay(day, nextDay, result) then
		frame:SetAttribute("CanClaim", true)
		self:AddClaimButton(frame, "Claim")

		if self.TimeLeft <= 0 then
			delay(5, function()
				self.DailyGui.Enabled = true
			end)
		end
	elseif nextDay and day == nextDay then
		frame:SetAttribute("TimerEnabled", true)
		self:AddClaimButton(frame, "Wait")
		self:SetWaitingButtonText(frame, day)
	else
		self:AddClaimButton(frame, "Wait")
		self:SetWaitingButtonText(frame, day)
	end
end

function DailyRewardClient:ResetUI(result)
	local nextDay = self:GetNextUnclaimedDay(result)

	for _, frame in ipairs(self.Frames) do
		local day = tonumber(frame.Name)
		if not day then continue end

		self:RenderFrame(frame, day, result, nextDay)
	end
end

function DailyRewardClient:RefreshFromServer()
	local result = DailyRewards_Function:InvokeServer({Action = "GetData"})
	if not result then return end

	self.TimeLeft = result.TimeLeft or self.TimeLeft
	self:ResetUI(result)

	local nextDay = self:GetNextUnclaimedDay(result)
	if nextDay or self:HasCompletedAllRewards(result) then
		self:StartTimer(nextDay)
	end
end

function DailyRewardClient:Timer(nextDay, timerId)
	while self.TimerThreadId == timerId do
		task.wait(1)

		self.TimeLeft -= 1
		self.TimeLeft = math.max(self.TimeLeft, 0)

		for _, frame in ipairs(self.Frames) do
			local day = tonumber(frame.Name)
			if not day then continue end
			if frame:GetAttribute("Claimed") then continue end

			if day == TOTAL_DAILY_REWARDS and not frame:GetAttribute("CanClaim") then
				frame.Claim.Title.Text = self:FormatTimeHourly(self.TimeLeft)
			end

			if not frame:GetAttribute("TimerEnabled") then continue end
			if nextDay and day ~= nextDay then continue end

			if self.TimeLeft <= 0 then
				frame:SetAttribute("CanClaim", true)
				frame:SetAttribute("TimerEnabled", false)
				self:AddClaimButton(frame, "Claim")
			else
				frame.Claim.Title.Text = self:FormatTimeHourly(self.TimeLeft)
			end
		end

		if self.TimeLeft <= 0 then
			self:RefreshFromServer()
			break
		end
	end
end

function DailyRewardClient:StartTimer(nextDay)
	self.TimerThreadId += 1
	local timerId = self.TimerThreadId
	task.spawn(function()
		self:Timer(nextDay, timerId)
	end)
end

function DailyRewardClient:BindUI()
	self.DailyGui.DailyRewards.Top.Main.Close.MouseButton1Click:Connect(function()
		self.DailyGui.Enabled = false
	end)

	LocalPlayer:GetAttributeChangedSignal("SkipAll"):Connect(function()
		self:RefreshFromServer()
	end)
end

function DailyRewardClient:Initialize()
	self:BindUI()
	self:RefreshFromServer()
end

function DailyRewardClient.Init()
	local client = DailyRewardClient.new()
	client:Initialize()
	return client
end

return DailyRewardClient
