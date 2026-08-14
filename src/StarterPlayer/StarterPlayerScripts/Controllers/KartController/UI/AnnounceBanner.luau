--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AnnounceBanner
--[[@description:
	Routes the admin→client text remotes through the shared Notice system instead of owning a
	ScreenGui: AdminAnnounce (server-wide, the authored GlobalMessages row), AdminNotice (the caller's own chat-
	command output, Notice.flash — the server console is invisible in a live server) and AdminPoll
	(the panel's two-option question, asked through the shared Accept/Decline prompt). Notice and
	RequestPrompt own all GUI building + tweening; this controller is just the remote glue.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Notice = Import("Notice")
local IconConfig = Import("Config/IconConfig")
local RequestPrompt = Import("RequestPrompt")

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
		remote.OnClientEvent:Connect(function(fromName, text, fromUserId)
			if type(text) ~= "string" then return end
			-- ALWAYS the authored GlobalMessages row (avatar + name + message). The old Notice.banner was
			-- two labels in a frame Notice placed by hand; the design ships the real thing.
			--
			-- Two shapes arrive here. The admin panel sends (displayName, text, userId) and gets the chip.
			-- FootballService fires this same remote with (title, body) and no sender at all, so there the
			-- first argument is a HEADING, not a name — folded into the line rather than dropped into a
			-- username slot it was never written for.
			if type(fromUserId) == "number" then
				local name = if type(fromName) == "string" then fromName else "Admin"
				Notice.global(text, { userId = fromUserId, name = name })
			elseif type(fromName) == "string" and #fromName > 0 then
				Notice.global(`{fromName} · {text}`)
			else
				Notice.global(text)
			end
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
				icon = if bad == true then IconConfig.GEAR else IconConfig.CHECK,
			})
		end)
	end)

	whenReady("AdminPoll", function(remote)
		remote.OnClientEvent:Connect(function(question, optionA, optionB, ttl)
			if type(question) ~= "string" or type(optionA) ~= "string" or type(optionB) ~= "string" then
				return
			end
			local vote = findRemote("AdminPollVote")
			RequestPrompt.show({
				text = "🗳  " .. question,
				ttl = if type(ttl) == "number" then ttl else 30,
				accept = optionA,
				decline = optionB,
				-- A timed-out prompt also answers false, which here would be a silent vote for option
				-- two; only a real press counts.
				respond = function(pickedA, pressed)
					if vote and pressed then
						vote:FireServer(if pickedA then 1 else 2)
					end
				end,
			})
		end)
	end)
end

return AnnounceBanner
