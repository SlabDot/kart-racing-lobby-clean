--!strict
--@title: AssetPreload
--[[@description:
	Warms the image cache for every catalog whose tiles get an Image the instant a screen opens --
	map vote, garage karts + kart skins, the ability rail + ability skins. Without it those slots
	render empty and pop in while the player is already looking at them.

	PreloadAsync yields per asset and a dead or private id can stall its batch, so callers must run
	this OFF a lifecycle thread (LoadingScreenController task.spawns it).

	API:
		AssetPreload.warm()   -- idempotent; safe to call from any thread that may yield
]]

local ContentProvider = game:GetService("ContentProvider")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local MapConfig = require(Config.MapConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local AbilitySkinConfig = require(Config.AbilitySkinConfig)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)

-- A bad id costs one batch instead of the whole catalog.
local BATCH = 8

local AssetPreload = {}

local warmed = false

-- Ordered by when a player can first see it: the vote screen opens before the garage, and a kart
-- tile is on screen before its skin rail.
local function collect(): { string }
	local seen: { [string]: true } = {}
	local urls: { string } = {}
	local function add(id: any)
		if type(id) ~= "string" or id == "" or seen[id] then
			return
		end
		seen[id] = true
		table.insert(urls, id)
	end

	for _, mapName in MapConfig.GetAll() do
		local cfg = MapConfig.Get(mapName)
		add(cfg and cfg.ImageId)
	end

	for _, kartId in KartConfigs.allKartIds() do
		local desc = KartConfigs.descriptorOf(kartId)
		add(desc and desc.Image)
	end
	for _, kartId in KartConfigs.allKartIds() do
		for _, skin in KartSkinConfig.skinsFor(kartId) do
			add(skin.Icon)
		end
	end

	for _, abilityId in AbilityConfigs.allIds() do
		local ability = AbilityConfigs.get(abilityId)
		add(ability and (ability :: any).Image)
		for _, skin in AbilitySkinConfig.skinsFor(abilityId) do
			add(skin.Icon)
		end
	end

	return urls
end

function AssetPreload.warm()
	if warmed then
		return
	end
	warmed = true

	local urls = collect()
	for i = 1, #urls, BATCH do
		local batch = table.move(urls, i, math.min(i + BATCH - 1, #urls), 1, {})
		local ok, err = pcall(ContentProvider.PreloadAsync, ContentProvider, batch)
		if not ok then
			warn(string.format("[AssetPreload] batch at %d failed: %s", i, tostring(err)))
		end
	end
end

return AssetPreload
