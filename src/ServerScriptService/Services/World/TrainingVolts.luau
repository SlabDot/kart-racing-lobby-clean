--!strict
--@title: TrainingVolts
--[[@description:
	Armin's Volts: the training area's drip. One bolt every VoltDropConfig.Training.Every seconds
	lands on a free spot authored in Workspace.Training["Armin's Volts"], until every spot is holding
	one -- a full area is the ~70 Volts a grinder gets per ten minutes. The placing and the paying
	are VoltDropService's.

	The rate belongs to the SERVER, not to a player: it ticks whether or not anybody is in there (a
	rate that only runs while someone is present is farmed by walking out and back in), and everyone
	in the area is sweeping up the same one bolt per six seconds.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage.Config.VoltDropConfig)
local Import = require(script:FindFirstAncestor("Services").Import)

local TrainingVolts = {}

local C = Config.Training
local FIND_TIMEOUT = 20

local spots: { BasePart } = {}
local live: { [BasePart]: number } = {}

-- Also the sweep: a spot whose bolt has been collected is free again from here on. The bolt itself is
-- a row in VoltDropService, not an instance, so `alive` is the only thing that knows.
local function liveCount(): number
	local VoltDrops = Import("VoltDropService")
	local n = 0
	for spot, id in live do
		if VoltDrops.alive(id) then
			n += 1
		else
			live[spot] = nil
		end
	end
	return n
end

local function freeSpot(): BasePart?
	local free: { BasePart } = {}
	for _, spot in spots do
		if not live[spot] then
			table.insert(free, spot)
		end
	end
	return if #free > 0 then free[math.random(#free)] else nil
end

local function loadSpots()
	local deadline = os.clock() + FIND_TIMEOUT
	repeat
		local training = workspace:FindFirstChild("Training")
		local root = training and training:FindFirstChild(C.Folder)
		for _, child in if root then root:GetChildren() else {} do
			if child:IsA("BasePart") then
				-- The markers are authored as visible cubes; the bolt is what the player is meant to see.
				child.Transparency = 1
				table.insert(spots, child)
			end
		end
		if #spots == 0 then
			task.wait(1)
		end
	until #spots > 0 or os.clock() > deadline
end

-- False = this player has had their day off these spots. The bolt is left where it is for somebody
-- who can still bank it, the same answer a spent race allowance gives (RaceVolts.pickup).
function TrainingVolts.claim(player: Player, amount: number): boolean
	local DataService = Import("DataService")
	local record = DataService:Get(player, "TrainingVolts")
	if type(record) ~= "table" then
		return true
	end
	local day = os.date("!%Y-%m-%d")
	local count = if record.Day == day then record.Count else 0
	if count + amount > C.PerDay then
		return false
	end
	DataService:Set(player, "TrainingVolts", { Day = day, Count = count + amount })
	return true
end

function TrainingVolts:Start()
	if not RunService:IsServer() then
		return
	end
	task.spawn(function()
		loadSpots()
		if #spots == 0 then
			return
		end
		while true do
			task.wait(C.Every)
			local spot = if liveCount() < math.min(C.Live, #spots) then freeSpot() else nil
			local id = spot and Import("VoltDropService").dropAt(spot.Position, C.Volts, C.Zone)
			if spot and id then
				live[spot] = id
			end
		end
	end)
end

return TrainingVolts
