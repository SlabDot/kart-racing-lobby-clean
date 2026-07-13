--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AnnounceBanner
--[[@description:
	Listens for the AdminAnnounce remote and routes each announcement through the
	shared Notice system (Notice.banner) instead of owning a ScreenGui. Notice owns
	all GUI building + tweening; this controller is now just the remote glue.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Notice = Import("Notice")

local AnnounceBanner = {}

local function findRemote(name: string): RemoteEvent?
	local events = ReplicatedStorage:FindFirstChild("Events")
	if not events then return nil end
	local r = events:FindFirstChild(name)
	return if r and r:IsA("RemoteEvent") then r else nil
end

function AnnounceBanner.attach()
	local function bind(remote: RemoteEvent)
		remote.OnClientEvent:Connect(function(fromName, text)
			if type(text) ~= "string" then return end
			local name = if type(fromName) == "string" then fromName else "Admin"
			Notice.banner("📢  ANNOUNCEMENT · " .. name, text)
		end)
	end

	local remote = findRemote("AdminAnnounce")
	if remote then
		bind(remote)
	else
		local events = ReplicatedStorage:WaitForChild("Events")
		local r = events:WaitForChild("AdminAnnounce", 30)
		if r and r:IsA("RemoteEvent") then bind(r) end
	end
end

return AnnounceBanner
