local DailyReward = {}

--Servoces--
local CS = game:GetService("CollectionService")
local RPS = game:GetService("ReplicatedStorage")

--Instances--
local LocalPlayer = game.Players.LocalPlayer
--local FramesGui = LocalPlayer.PlayerGui:WaitForChild("FramesGui")
--local MainGui = LocalPlayer.PlayerGui:WaitForChild("MainGui")
local DailyGui = LocalPlayer.PlayerGui:WaitForChild("DailyGui",30)
if not DailyGui then return end

--Folders--
--local Events = RPS:WaitForChild("Remotes")

--Connections--
--functions--
local DailyRewards_Function = RPS:WaitForChild("RemoteEvents"):WaitForChild("DailyRewards")

--Vars--
local TimerValue = 10
local TimeLeft = 86400
--local TimeLeft = 10

local cooldown = 0
local isClaiming = false

local Frames = {}
for _, frame : Frame in ipairs(CS:GetTagged("DailyFrames")) do
	if not frame:IsDescendantOf(DailyGui) then continue end
	table.insert(Frames,frame)
	frame.Claim.Visible = false
end

DailyGui.DailyRewards.Top.Close.MouseButton1Click:Connect(function()
	--warn("disabled")
	DailyGui.Enabled = false
end)

function DailyReward.Init()
	
	local result = DailyRewards_Function:InvokeServer({Action = "GetData"})
	--print(result)
	--print("CLIENT GOT:", result.Claimed, "TimeLeft:", result.TimeLeft, "claimedCount:", #result.Claimed)
	TimeLeft = result.TimeLeft or TimeLeft
	
	--warn(TimeLeft)
	--print(TimeLeft)
	
	local claimedCount = #result.Claimed
	local nextDay = claimedCount + 1
	
	--print(result,next//Day)
	
	for _, frame in ipairs(Frames) do
		
		local day = tonumber(frame.Name)

		if not day then continue end
		
		--print(frame)

		if table.find(result.Claimed, day) then
			--frame.Timer.Text = "Claimed"
			--frame.Timer.TextColor3 = Color3.fromRGB(170, 170, 170)
			frame:SetAttribute("Claimed",true)
			AddClaimButton(frame,"Claimed")
			
		elseif day == nextDay then
			
			if result.TimeLeft <= 0 or day == 1 then
				--frame.Timer.Text = "Claim"
				--frame.Timer.TextColor3 = Color3.fromRGB(0, 255, 0)
				
				AddClaimButton(frame,"Claim")				
				frame:SetAttribute("CanClaim",true)
				
				--MainGui.Right.Daily.Alert.Visible = true
				
				if TimeLeft<=0 then
					delay(3,function()
						--UI.Open(FramesGui.DailyRewards)
						DailyGui.Enabled = true
					end)
				end

			else
				AddClaimButton(frame,"Wait")
				frame:SetAttribute("TimerEnabled", true)
			end
		else
			--frame.Timer.Text = "Day " .. day
			
			--local claimed = script.btns.Wait:Clone()
			--claimed.Parent = frame
			--claimed.Position = frame.Claim.Position
			--claimed.Size = frame.Claim.Size
			
			AddClaimButton(frame,"Wait")
			frame.Claim.Title.Text = "Day "..day
			--frame.Timer.Visible = false
		end
		
		--if not canClaim then continue end
		ConnectClaimButton(frame,day)
	end
	
	task.spawn(Timer,nextDay)
	
	LocalPlayer:GetAttributeChangedSignal("SkipAll"):Connect(function()
		if LocalPlayer:GetAttribute("SkipAll") then
			for _, frame in ipairs(Frames) do
				if frame:GetAttribute("Claimed") then continue end
			end
		end
		
	end)
end

function Timer(nextDay : number)
	while true do
		task.wait(1)
		for _, frame in ipairs(Frames) do
			--warn(not frame:GetAttribute("TimerEnabled"),frame:GetAttribute("Claimed"),tonumber(frame.Name) ~= nextDay)
			if not LocalPlayer:GetAttribute("SkipAll") and not frame:GetAttribute("TimerEnabled") then continue end
			if frame:GetAttribute("Claimed") then continue end
			if not LocalPlayer:GetAttribute("SkipAll") and tonumber(frame.Name) ~= nextDay then continue end
			
			TimeLeft -= 1
			frame.Claim.Title.Text = FormatTimeHourly(TimeLeft)
			
			if TimeLeft <= 0 then
				frame:SetAttribute("CanClaim",true)
				frame:SetAttribute("ClaimConnected",false)
				AddClaimButton(frame,"Claim")				
				--MainGui.Right.Daily.Alert.Visible = true
			end
			
			if LocalPlayer:GetAttribute("SkipAll") then
				--warn(frame)
				frame:SetAttribute("CanClaim",true)
				AddClaimButton(frame,"Claim")
				frame:SetAttribute("ClaimConnected",false)
				ConnectClaimButton(frame,tonumber(frame.Name))
			end
		end
		
		--if TimeLeft<=0 then  end
		if LocalPlayer:GetAttribute("SkipAll") then
			break 
		end
	end
end

function ConnectClaimButton(frame : Frame,day : number)
	
	if frame:GetAttribute("ClaimConnected") then return end
	frame:SetAttribute("ClaimConnected",true)
	
	--warn(frame,frame.Claim)
	
	frame.Claim.MouseButton1Click:Connect(function()
		if isClaiming then
			return
		end
		
		if time() - cooldown < 0.5 then
			return
		end
		
		isClaiming = true
		cooldown = time()
		
		--print(frame)
		if frame:GetAttribute("Claimed") then
			--warn("claimed return")
			--LocalNotifier_Bindable:Fire("Already Claimed!","YELLOW")
			return
				
		elseif not frame:GetAttribute("CanClaim") then
			--warn("cant claim")
			--LocalNotifier_Bindable:Fire("Not Ready Yet : "..Utils.Instance.FormatTimeHourly(TimeLeft),"RED")
			return
		end
		
		local success,newData,wasLastDay = DailyRewards_Function:InvokeServer({Action = "Claim",Day = day})
		--print(success,newData,wasLastDay)
		if success then
			TimeLeft = newData.TimeLeft

			frame:SetAttribute("Claimed",true)
			frame:SetAttribute("CanClaim",false)
			frame:SetAttribute("TimerEnabled",false)
			
			AddClaimButton(frame,"Claimed")
			--frame.Timer.Text = "Claimed"
			
			--print(success,newData,wasLastDay)
			
			local nextFrame
			local nextDay = #newData.Claimed + 1
			for _, frame in ipairs(Frames) do
				if tonumber(frame.Name) == nextDay then
					nextFrame = frame
					break
				end
			end
			--print(nextFrame)
			if nextFrame then
				nextFrame:SetAttribute("TimerEnabled",true)
				task.spawn(Timer,#newData.Claimed+1)
				--nextFrame.Timer.Visible = true
			end
		end
		
		if wasLastDay then
			ResetUI(newData)
		end
		
		isClaiming = false
	end)
end

function ResetUI(result : any)
	
	--print("reseting")
	
	local claimedCount = #result.Claimed
	local nextDay = claimedCount + 1

	TimeLeft = result.TimeLeft or 0

	for _, frame in ipairs(Frames) do

		local day = tonumber(frame.Name)
		--print(frame,day)

		if not day then continue end

		frame:SetAttribute("TimerEnabled", false)
		frame:SetAttribute("CanClaim",false)
		frame:SetAttribute("Claimed",false)
		

		if table.find(result.Claimed, day) then
			AddClaimButton(frame, "Claimed")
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
	
	if TimeLeft > 0 then
		task.spawn(Timer, nextDay)
	end
	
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
		if not item:IsA("TextButton") then continue end
		item:Destroy()
	end

	btn.Parent = frame
end

return DailyReward
