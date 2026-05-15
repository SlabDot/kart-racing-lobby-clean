local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local FOLDER_NAME = "Remotes"

-- Events that go server -> client(s)
local EVENT_NAMES = {
	"SlotAssigned",
	"StateChanged",         -- snapshot of the recipient's PlayerState
	"LeaderboardChanged",   -- { [slot] = { name, level, health, eliminated } }
	"CarouselOffer",        -- { phase = "open"|"close", augments = {{id, name, description, color, icon, rarity}}, endsAt = serverTime, pickedId? }
	"MatchEnded",           -- { winnerSlot, winnerName, placements = { [1..N] = { slot, name, placement } } }
}

-- Events that go client -> server (RemoteEvent, fire-and-forget)
local REQUEST_NAMES = {
	"BuyShop",          -- args: shop slot index (1..ShopSize)
	"Refresh",
	"BuyXP",
	"SellUnit",         -- args: unitId
	"MoveUnit",         -- args: unitId, target = { kind = "bench", index } | { kind = "board", col, row }
	"ToggleShopLock",   -- no args; flips state.shopLocked
	"EquipItem",        -- args: itemBenchIndex (number), unitUid (number)
	"CarouselPick",     -- args: augmentId (string)
}

local Remotes = {}

local function ensureFolder()
	local folder = ReplicatedStorage:FindFirstChild(FOLDER_NAME)
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = FOLDER_NAME
		folder.Parent = ReplicatedStorage
	end
	return folder
end

if RunService:IsServer() then
	local folder = ensureFolder()
	for _, name in ipairs(EVENT_NAMES) do
		if not folder:FindFirstChild(name) then
			local ev = Instance.new("RemoteEvent")
			ev.Name = name
			ev.Parent = folder
		end
	end
	for _, name in ipairs(REQUEST_NAMES) do
		if not folder:FindFirstChild(name) then
			local ev = Instance.new("RemoteEvent")
			ev.Name = name
			ev.Parent = folder
		end
	end
end

function Remotes.Get(name)
	local folder = ReplicatedStorage:WaitForChild(FOLDER_NAME, 10)
	assert(folder, "Remotes folder missing")
	return folder:WaitForChild(name, 10)
end

return Remotes
