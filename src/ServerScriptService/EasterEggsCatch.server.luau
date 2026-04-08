local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Remotes = ReplicatedStorage.RemoteEvents
local EggTouched = Remotes.EggTouched
local Notification = Remotes.Notification

local keyService = require(script.Parent.Services.PlayerServices.Chair.KeyService)
local SavedDataManager = require(script.Parent.Framework.SavedData.SavedDataManager)

local easterEggsFolder = workspace:WaitForChild("EasterEggs")
local touchedBy = {}

local function GetEggId(egg)
	return tostring(egg:GetAttribute("EggId") or egg.Name)
end

local function GetOrCreateEggClaims(player)
	local profile = SavedDataManager.Profiles[player]
	if not profile then
		return nil, nil
	end

	local eggClaims = profile.Data.EasterEggClaims
	if typeof(eggClaims) ~= "table" then
		eggClaims = {}
		profile.Data.EasterEggClaims = eggClaims
	end

	return profile, eggClaims
end

for _, egg in ipairs(easterEggsFolder:GetChildren()) do
	if egg:IsA("Model") then
		local rootPart = egg.PrimaryPart or egg:FindFirstChildWhichIsA("BasePart")

		if rootPart then
			touchedBy[egg] = {}

			rootPart.Touched:Connect(function(hit)
				local character = hit.Parent
				local player = game.Players:GetPlayerFromCharacter(character)

				if player then
					local userId = player.UserId
					local eggId = GetEggId(egg)
					local profile, eggClaims = GetOrCreateEggClaims(player)
					if not eggClaims then
						return
					end

					if not touchedBy[egg][userId] then
						touchedBy[egg][userId] = true
						EggTouched:FireClient(player, egg)

						if eggClaims[eggId] then
							return
						end

						eggClaims[eggId] = true
						local saveSuccess, saveError = pcall(function()
							profile:Save()
						end)
						if not saveSuccess then
							warn("[EasterEggsCatch] Failed to save egg claim:", saveError)
						end
						local keys = math.random(3,7)
						keyService.IncrementKeys(player, keys)
						Notification:FireClient(player, `You got {keys} Keys!`, "Success")
					end
				end
			end)
		end
	end
end
