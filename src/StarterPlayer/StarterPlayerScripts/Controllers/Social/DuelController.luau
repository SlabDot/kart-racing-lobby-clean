--@title: DuelController
--[[@description: The receiving half of a 1v1 challenge (DuelService). Shows the shared
	Accept/Decline popup when someone challenges us, and flashes what became of one we sent. The
	SENDING half is the profile card's 1v1 button (PlayerProfileController). ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local Controllers = script:FindFirstAncestor("Controllers")
local RequestPrompt = require(Controllers:WaitForChild("Shared"):WaitForChild("RequestPrompt"))
local Notice = require(Controllers:WaitForChild("Shared"):WaitForChild("Notice"))

local DuelController = {}

local ACCENT = Color3.fromRGB(255, 170, 90)
local CHALLENGE_TTL = 40 -- under DuelService's 45s, so the prompt never outlives the invite

local function onChallenged(payload: any)
	if type(payload) ~= "table" or typeof(payload.fromUserId) ~= "number" then
		return
	end
	local fromUserId = payload.fromUserId
	RequestPrompt.show(`⚔️ {payload.fromName or "A player"} challenged you to a 1v1`, CHALLENGE_TTL, function(accept)
		Network:FireServer("DuelChallengeResponse", { fromUserId = fromUserId, accept = accept })
	end)
end

local function onResult(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local who = if type(payload.name) == "string" then payload.name else "They"
	local text = if payload.state == "sent" then `⚔️ Challenge sent to {who}`
		elseif payload.state == "declined" then `{who} declined your 1v1`
		elseif payload.state == "unavailable" then `{who} isn't free for a 1v1 right now`
		elseif payload.state == "failed" then "The 1v1 couldn't start — try again"
		else nil
	if text then
		Notice.flash(text, { color = ACCENT, duration = 2.5 })
	end
end

function DuelController:Init() end

function DuelController:Start()
	Network.OnClientEvent("DuelChallenged"):Connect(onChallenged)
	Network.OnClientEvent("DuelChallengeResult"):Connect(onResult)
end

return DuelController
