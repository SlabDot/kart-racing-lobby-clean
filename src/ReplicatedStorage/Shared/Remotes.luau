-- Single source of truth for every RemoteEvent and RemoteFunction.
-- On the server, this module creates the Remotes folder under ReplicatedStorage
-- and populates it on require. On the client, it WaitForChild's everything
-- lazily as you access it.
--
-- Usage:
--   local Remotes = require(ReplicatedStorage.Shared.Remotes)
--   Remotes.BuyPlotUpgrade:FireServer()
--   Remotes.CheckDailyReward:InvokeServer()

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local FOLDER_NAME = "Remotes"
local LOOKUP_TIMEOUT = 10

-- Add new remotes here. RE = RemoteEvent, RF = RemoteFunction.
local DEFS = {
	-- Brainrot / drill
	DrillFullEvent       = "RE",
	DropItemEvent        = "RE",
	ResetIceEvent        = "RE",
	SecretSpawnedEvent   = "RE",
	UnboxNotifEvent      = "RE",
	PrivateEffectEvent   = "RE",

	-- Plot
	PlotAssignedClient   = "RE",
	GetPlotSpawn         = "RE",
	UpgradeStand         = "RE",

	-- Plot upgrade (floors)
	BuyPlotUpgrade       = "RE",
	PlotUpgradeSuccess   = "RE",
	GetPlotUpgradeData   = "RF",

	-- Economy
	BuyUpgrade           = "RE",  -- speed/strength
	BuyPhysicalItemEvent = "RE",  -- drill purchase
	EquipDrillEvent      = "RE",
	SellThisBrainRot     = "RE",
	SellAllBrainRots     = "RE",

	-- Player
	RebirthEvent         = "RE",
	OfflineEarningsEvent = "RE",
	GiftRequest          = "RE",
	GiftResponse         = "RE",
	Notification         = "RE",  -- server → client toast: (text, [color])

	-- Daily / group
	CheckDailyReward     = "RF",
	ClaimDailyReward     = "RE",
	GroupRewardEvent     = "RE",

	-- Steal: server → client to trigger the Robux purchase prompt for a tier
	OpenStealPrompt      = "RE",  -- payload: productId (number)

	-- Admin panel
	AdminIsAdmin         = "RF",  -- client → server: am I an admin?
	AdminAction          = "RE",  -- client → server: (action, ...args)
	AdminNotify          = "RE",  -- server → client: (text) feedback for the admin panel log
	AdminFly             = "RE",  -- server → client: (on: boolean) toggle fly on target
}

local CLASS_OF = { RE = "RemoteEvent", RF = "RemoteFunction" }

local folder
if RunService:IsServer() then
	folder = ReplicatedStorage:FindFirstChild(FOLDER_NAME)
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = FOLDER_NAME
		folder.Parent = ReplicatedStorage
	end
	for name, kind in pairs(DEFS) do
		if not folder:FindFirstChild(name) then
			local inst = Instance.new(CLASS_OF[kind])
			inst.Name = name
			inst.Parent = folder
		end
	end
else
	folder = ReplicatedStorage:WaitForChild(FOLDER_NAME)
end

local Remotes = setmetatable({}, {
	__index = function(self, name)
		if not DEFS[name] then
			error("[Remotes] unknown remote '" .. tostring(name) .. "' — add it to DEFS", 2)
		end
		local inst = folder:WaitForChild(name, LOOKUP_TIMEOUT)
		if not inst then
			error("[Remotes] remote '" .. name .. "' did not appear within " .. LOOKUP_TIMEOUT .. "s", 2)
		end
		rawset(self, name, inst)
		return inst
	end,
})

return Remotes
