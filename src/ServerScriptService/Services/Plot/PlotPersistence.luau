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
-- Track whether each cached profile came from a real DataStore read. If the
-- read failed and we fell back to a blank profile, saving would clobber the
-- player's real data — we refuse to save in that case.
local loadOk: { [number]: boolean } = {}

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
	loadOk[userId] = ok
	local standCount = 0
	for _ in pairs(profile.stands) do standCount += 1 end
	if ok then
		print(string.format("[PlotPersistence] LOAD ok uid=%d stands=%d", userId, standCount))
	else
		warn(string.format(
			"[PlotPersistence] LOAD FAILED uid=%d — using blank profile; save is now DISABLED for this session to protect existing data",
			userId
		))
	end
	return profile
end

function PlotPersistence.LoadOk(userId: number): boolean
	return loadOk[userId] == true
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
	if not loadOk[userId] then
		warn(string.format(
			"[PlotPersistence] SAVE SKIPPED uid=%d — load had failed, refusing to overwrite existing data with blank profile",
			userId
		))
		return false
	end
	local standCount = 0
	for _ in pairs(profile.stands) do standCount += 1 end
	local ok = DataUtil.safeUpdate(store, "Player_" .. userId, function() return profile end)
	if ok then
		print(string.format("[PlotPersistence] SAVE ok uid=%d stands=%d", userId, standCount))
	else
		warn(string.format("[PlotPersistence] SAVE FAILED uid=%d stands=%d", userId, standCount))
	end
	return ok
end

function PlotPersistence.Unload(userId: number)
	cache[userId] = nil
	loadOk[userId] = nil
end

return PlotPersistence
