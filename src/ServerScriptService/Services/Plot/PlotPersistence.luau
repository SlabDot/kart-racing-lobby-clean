-- DataStore I/O for plot brainrot state. Schema:
--   {
--     version = 2,
--     stands = {
--       [standName] = { toolName, sourceFolder, baseIncome, upgradeLevel, cash }
--     }
--   }
-- Backward compatible with V1 (flat { [standName] = {toolName, sourceFolder, baseIncome, upgradeLevel} }).

local DataStoreService = game:GetService("DataStoreService")
local DataUtil = require(game.ServerScriptService.Lib.DataUtil)

local STORE_NAME = "PlotBrainrotData_V1"
local store = DataStoreService:GetDataStore(STORE_NAME)

local PlotPersistence = {}

export type StandRecord = {
	toolName: string,
	sourceFolder: string,
	baseIncome: number,
	upgradeLevel: number,
	cash: number,
}

export type Profile = {
	version: number,
	stands: { [string]: StandRecord },
}

local cache: { [number]: Profile } = {}

local function blankProfile(): Profile
	return { version = 2, stands = {} }
end

local function migrate(raw: any): Profile
	if type(raw) ~= "table" then return blankProfile() end
	-- V2 has explicit version+stands; V1 was a flat map keyed by stand name.
	if raw.version == 2 and type(raw.stands) == "table" then
		for _, s in pairs(raw.stands) do
			s.cash = s.cash or 0
			s.upgradeLevel = s.upgradeLevel or 1
		end
		return raw
	end
	local profile = blankProfile()
	for standName, record in pairs(raw) do
		if type(record) == "table" and record.toolName then
			profile.stands[standName] = {
				toolName = record.toolName,
				sourceFolder = record.sourceFolder or "Common",
				baseIncome = record.baseIncome or 500,
				upgradeLevel = record.upgradeLevel or 1,
				cash = record.cash or 0,
			}
		end
	end
	return profile
end

function PlotPersistence.Load(userId: number): Profile
	local raw, ok = DataUtil.safeGet(store, "Player_" .. userId)
	local profile = ok and migrate(raw) or blankProfile()
	cache[userId] = profile
	return profile
end

function PlotPersistence.Get(userId: number): Profile?
	return cache[userId]
end

function PlotPersistence.GetStand(userId: number, standName: string): StandRecord?
	local profile = cache[userId]
	return profile and profile.stands[standName] or nil
end

function PlotPersistence.SetStand(userId: number, standName: string, record: StandRecord?)
	local profile = cache[userId]
	if not profile then return end
	profile.stands[standName] = record
end

function PlotPersistence.Save(userId: number): boolean
	local profile = cache[userId]
	if not profile then return true end
	return DataUtil.safeUpdate(store, "Player_" .. userId, function() return profile end)
end

function PlotPersistence.Unload(userId: number)
	cache[userId] = nil
end

return PlotPersistence
