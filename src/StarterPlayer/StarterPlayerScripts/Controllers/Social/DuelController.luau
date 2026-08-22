--@title: DuelController
--[[@description: The receiving half of a 1v1 challenge (DuelService). Shows the shared
	Accept/Decline popup when someone challenges us, and flashes what became of one we sent. The
	SENDING half is the profile card's 1v1 button (PlayerProfileController). ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)
local Controllers = script:FindFirstAncestor("Controllers")
local RequestPrompt = require(Controllers:WaitForChild("Shared"):WaitForChild("RequestPrompt"))
local Notice = require(Controllers:WaitForChild("Shared"):WaitForChild("Notice"))

local DuelController = {}

local CHALLENGE_TTL = 40 -- under DuelService's 45s, so the prompt never outlives the invite
local RESULT_TIME = 2.5

local function onChallenged(payload: any)
	if type(payload) ~= "table" or typeof(payload.fromUserId) ~= "number" then
		return
	end
	local fromUserId = payload.fromUserId
	RequestPrompt.show({
		text = `{payload.fromName or "A player"} challenged you to a 1v1 race!`,
		ttl = CHALLENGE_TTL,
		accept = "Accept",
		-- `pressed` rides along so the challenger only hears "declined" for an answer somebody gave. A
		-- prompt that ran out its TTL still reports back, to clear the pending invite, but silently.
		respond = function(accept, pressed)
			Network:FireServer("DuelChallengeResponse", { fromUserId = fromUserId, accept = accept, pressed = pressed })
		end,
	})
end

local function onResult(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local who = if type(payload.name) == "string" then payload.name else "They"
	-- Answered per outcome rather than as one line in one colour: most of these are refusals, and
	-- sharing a cue made "they declined" arrive looking exactly like "challenge sent".
	local state = payload.state
	if state == "sent" then
		Notice.ok(NoticeConfig.fill(NoticeConfig.Say.DuelSent, { who = who }), { duration = RESULT_TIME, icon = IconConfig.FLAG })
	elseif state == "declined" then
		Notice.fail(NoticeConfig.fill(NoticeConfig.Say.DuelDeclined, { who = who }), { duration = RESULT_TIME, icon = IconConfig.FLAG })
	elseif state == "unavailable" then
		Notice.fail(NoticeConfig.fill(NoticeConfig.Say.DuelBusy, { who = who }), { duration = RESULT_TIME, icon = IconConfig.FLAG })
	elseif state == "blocked" then
		Notice.fail(NoticeConfig.fill(NoticeConfig.Say.DuelBlocked, { who = who }), { duration = RESULT_TIME, icon = IconConfig.FLAG })
	elseif state == "failed" then
		Notice.fail(NoticeConfig.Text.DuelFailed, { duration = RESULT_TIME, icon = IconConfig.HOURGLASS })
	end
end

function DuelController:Init() end

function DuelController:Start()
	Network.onClient("DuelChallenged", onChallenged)
	Network.onClient("DuelChallengeResult", onResult)
end

return DuelController
