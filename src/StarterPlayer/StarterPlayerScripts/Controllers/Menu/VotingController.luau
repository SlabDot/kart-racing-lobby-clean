--@title: VotingController
--@author: wharkk
--@date: 06/19/26
--[[@description: Client map-voting UI. Drives the shared GridSelector (tabless grid)
	from the OpenVote payload, live-updates per-tile vote tallies as badges, and fires
	CastVote on tile click. No own buttons/templates — GridSelector owns the visuals. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)

local GridSelector = require(script.Parent.GridSelector)
local BootGate = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("BootGate"))

local VotingController = {}

local player = Players.LocalPlayer

-- True only when GridSelector bound successfully; guards Start against a missing SelectorUI.
local enabled = false

-- candidate ids (cand.name) from the active OpenVote, for badge updates
local candidateIds: { string } = {}
local currentVote: string? = nil
local voteEndsAt: number? = nil
local isOpen = false

local function onOpenVote(payload: any)
	-- Don't pop the vote grid under the join loading screen; BootGate.onRelease re-syncs
	-- so a vote in progress opens then, with the server's remaining time.
	if BootGate.isActive() then return end

	local items = {}
	candidateIds = {}
	for _, cand in payload.candidates do
		table.insert(items, {
			id = cand.name,
			name = cand.displayName,
			image = cand.imageId or "",
		})
		table.insert(candidateIds, cand.name)
	end

	-- No tabs for voting: omit `tabs` so GridSelector hides the tab bar.
	-- MAPS layout lives in StarterGui.SelectorUI.MapSelector (design it there).
	GridSelector.open({
		title = "VOTE: NEXT MAP",
		mode = "map",
		onSelect = function(id: string)
			currentVote = id
			Network:FireServer("CastVote", id)
			GridSelector.setSelected(id)
		end,
	})
	GridSelector.setItems(items)

	currentVote = nil
	GridSelector.setSelected(nil)
	voteEndsAt = os.clock() + (payload.duration or 0)
	isOpen = true
end

local function onVoteUpdated(tallies: any)
	for _, id in candidateIds do
		local count = tallies[id] or 0
		GridSelector.setBadge(id, if count == 1 then "1" else tostring(count))
	end
end

local function onVoteResolved(_winner: string)
	GridSelector.close()
	isOpen = false
	voteEndsAt = nil
	currentVote = nil
	candidateIds = {}
	GridSelector.setTimer("")
end

function VotingController:Init()
	-- Bind the shared selector UI; a missing SelectorUI disables this controller.
	if not GridSelector.bind() then
		warn("[VotingController] GridSelector failed to bind; voting UI disabled")
		enabled = false
		return
	end
	enabled = true
end

function VotingController:Start()
	if not enabled then return end
	Network.OnClientEvent("OpenVote"):Connect(onOpenVote)
	Network.OnClientEvent("VoteUpdated"):Connect(onVoteUpdated)
	Network.OnClientEvent("VoteResolved"):Connect(onVoteResolved)

	-- Loading screen gone: ask the server to replay the current phase, so a vote opened
	-- while we were loading shows now.
	BootGate.onRelease(function()
		pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)
	end)

	task.spawn(function()
		while true do
			task.wait(0.25)
			if isOpen and voteEndsAt then
				local remaining = math.max(0, math.floor(voteEndsAt - os.clock() + 0.5))
				GridSelector.setTimer(`{remaining}s`)
			end
		end
	end)
end

return VotingController
