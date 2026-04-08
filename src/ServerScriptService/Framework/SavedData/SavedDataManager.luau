--------------------------------------------------------------------------------------------------------------
local SavedDataManager = {}

local MarketplaceService = game:GetService("MarketplaceService")
-- Store profiles from ProfileStore
SavedDataManager.Profiles = {}
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- CLEAR DATA

function SavedDataManager.ClearData(player)
	local profile = SavedDataManager.Profiles[player]
	if not profile then return end

	for key, value in profile.Data do
		profile.Data[key] = nil
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Utility: Split dot path into keys
local function splitKeyPath(keyPath)
	local keys = {}
	for key in string.gmatch(keyPath, "[^%.]+") do
		table.insert(keys, key)
	end
	return keys
end

-- Get value using a dot-path
function SavedDataManager.Get(player: Player, keyPath: string)
	local profile = SavedDataManager.Profiles[player]
	if not profile then return nil end

	local data = profile.Data
	for _, key in ipairs(splitKeyPath(keyPath)) do
		data = data[key]
		if data == nil then return nil end
	end

	return data
end

-- Set value using a dot-path
function SavedDataManager.Set(player: Player, keyPath: string, value)
	local profile = SavedDataManager.Profiles[player]
	if not profile then return end

	local keys = splitKeyPath(keyPath)
	local data = profile.Data

	for i = 1, #keys - 1 do
		data = data[keys[i]]
		if typeof(data) ~= "table" then return end -- fail-safe
	end

	data[keys[#keys]] = value
end

-- Increment value (numeric only)
function SavedDataManager.Increment(player: Player, keyPath: string, amount: number?, unTouch : boolean)
	local current = SavedDataManager.Get(player, keyPath)
	if type(current) ~= "number" then return end

	amount = amount or 1
	
	if not unTouch then
		if keyPath == "Cash" and MarketplaceService:UserOwnsGamePassAsync(player.UserId, game.ReplicatedStorage.IDs.VIPassID.Value) then
			amount*=2
		end
		if keyPath == "Cash" and MarketplaceService:UserOwnsGamePassAsync(player.UserId, game.ReplicatedStorage.IDs.x2Cash.Value) then
			amount*=2
		end
		if keyPath == "Wins" and MarketplaceService:UserOwnsGamePassAsync(player.UserId, game.ReplicatedStorage.IDs.x2Wins.Value) then
			amount*=2
		end
	end
	
	
	
	SavedDataManager.Set(player, keyPath, current + amount)
end
--------------------------------------------------------------------------------------------------------------

return SavedDataManager


