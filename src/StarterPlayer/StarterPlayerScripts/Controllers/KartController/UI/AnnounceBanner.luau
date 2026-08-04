--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AnnounceBanner
--[[@description:
	Routes the two admin→client text remotes through the shared Notice system instead of owning a
	ScreenGui: AdminAnnounce (server-wide, Notice.banner) and AdminNotice (the caller's own chat-
	command output, Notice.flash — the server console is invisible in a live server). Notice owns
	all GUI building + tweening; this controller is just the remote glue.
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

-- Command output is a few lines, not one word, so the toast holds longer the more it has to say.
local function readTime(text: string): number
	local lines = 1
	for _ in string.gmatch(text, "\n") do
		lines += 1
	end
	return math.clamp(2 + lines * 0.9, 3, 12)
end

local function whenReady(name: string, bind: (RemoteEvent) -> ())
	local remote = findRemote(name)
	if remote then
		bind(remote)
		return
	end
	local events = ReplicatedStorage:WaitForChild("Events")
	local r = events:WaitForChild(name, 30)
	if r and r:IsA("RemoteEvent") then bind(r) end
end

function AnnounceBanner.attach()
	whenReady("AdminAnnounce", function(remote)
		remote.OnClientEvent:Connect(function(fromName, text)
			if type(text) ~= "string" then return end
			local name = if type(fromName) == "string" then fromName else "Admin"
			Notice.banner("📢  ANNOUNCEMENT · " .. name, text)
		end)
	end)

	whenReady("AdminNotice", function(remote)
		remote.OnClientEvent:Connect(function(text, bad)
			if type(text) ~= "string" or #text == 0 then return end
			-- `bad` picks the TEMPLATE, not a tint: the toast's colour is the whole signal now, and while
			-- this said it in a Color3 the flag was dropped and every failed command came back green.
			Notice.toast(text, {
				kind = if bad == true then "bad" else "good",
				duration = readTime(text),
			})
		end)
	end)
end

return AnnounceBanner
