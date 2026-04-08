local StarterGui = game:GetService("StarterGui")
local AnnounceGui = game.Players.LocalPlayer.PlayerGui:WaitForChild("AnnounceGui")
local TS = game:GetService("TweenService")


local function notification(text,adminName,adminUserid)
	--StarterGui:SetCore("ChatMakeSystemMessage", {
	--	Text = ("[Announcement] %s"):format(text);
	--	Color = Color3.fromRGB(249, 217, 56);
	--})

	local announcement = AnnounceGui.Frame.announcement:Clone()

	if adminName then
		announcement.adminName.Text = adminName..":  "

		local thumb = game.Players:GetUserThumbnailAsync(adminUserid,Enum.ThumbnailType.HeadShot,Enum.ThumbnailSize.Size180x180)
		announcement.ImageLabel.Image = thumb
	else
		announcement.ImageLabel.Visible = false
		announcement.adminName.Visible = false
		announcement.colon.Visible = false
	end

	announcement.msg.Text = text
	announcement.Parent = AnnounceGui.Frame

	announcement.Visible = true

	announcement.Size = UDim2.fromScale(0,0)
	TS:Create(announcement,TweenInfo.new(.1),{Size = UDim2.fromScale(1,1)}):Play()
	game.Debris:AddItem(announcement,3)
end

game.ReplicatedStorage:WaitForChild("AnnouncementEvent").OnClientEvent:Connect(notification)