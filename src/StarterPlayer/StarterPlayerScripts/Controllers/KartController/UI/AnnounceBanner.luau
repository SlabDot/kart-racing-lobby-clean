--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AnnounceBanner
--[[@description:
	Routes the admin→client text remotes through the shared Notice system instead of owning a
	ScreenGui: AdminAnnounce (server-wide, the authored GlobalMessages row), AdminNotice (the caller's own chat-
	command output, Notice.flash — the server console is invisible in a live server) and AdminPoll
	(the panel's two-option question, on its own authored card). Notice and
	PollPrompt own all GUI building + tweening; this controller is just the remote glue.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Notice = Import("Notice")
local IconConfig = Import("Config/IconConfig")
local PollPrompt = Import("PollPrompt")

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
	-- Takes the authored placeholder card off the screen. It has to happen whether or not a poll ever
	-- runs, so it is here rather than inside the AdminPoll binding below.
	PollPrompt.attach()

	whenReady("AdminAnnounce", function(remote)
		remote.OnClientEvent:Connect(function(fromName, text, fromUserId, seconds)
			if type(text) ~= "string" then return end
			-- Nil is the row's own default, not a zero: a sender that names no time (FootballService,
			-- the Disco Party's own announcements) must not be read as "gone immediately".
			local hold = if type(seconds) == "number" and seconds > 0 then seconds else nil
			-- ALWAYS the authored GlobalMessages row (avatar + name + message). The old Notice.banner was
			-- two labels in a frame Notice placed by hand; the design ships the real thing.
			--
			-- Two shapes arrive here. The admin panel sends (displayName, text, userId) and gets the chip.
			-- FootballService fires this same remote with (title, body) and no sender at all, so there the
			-- first argument is a HEADING, not a name — folded into the line rather than dropped into a
			-- username slot it was never written for.
			if type(fromUserId) == "number" then
				local name = if type(fromName) == "string" then fromName else "Admin"
				Notice.global(text, { userId = fromUserId, name = name, duration = hold })
			elseif type(fromName) == "string" and #fromName > 0 then
				Notice.global(`{fromName} · {text}`, { duration = hold })
			else
				Notice.global(text, { duration = hold })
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
			PollPrompt.show({
				question = question,
				optionA = optionA,
				optionB = optionB,
				ttl = if type(ttl) == "number" then ttl else 30,
				vote = function(choice)
					if vote then
						vote:FireServer(choice)
					end
				end,
			})
		end)
	end)

	-- The counts, pushed as they land and once more when the poll closes. Separate from AdminPoll so
	-- a client that joined mid-poll (and so never got the question) has nothing to paint them onto.
	whenReady("AdminPollTally", function(remote)
		remote.OnClientEvent:Connect(function(a, b, closed)
			if type(a) ~= "number" or type(b) ~= "number" then
				return
			end
			if closed == true then
				PollPrompt.close(a, b)
			else
				PollPrompt.tally(a, b)
			end
		end)
	end)
end

return AnnounceBanner
