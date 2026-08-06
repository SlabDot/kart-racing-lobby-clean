--!strict
--@title: AssetPreload
--[[@description:
	Warms the image cache for every catalog whose tiles get an Image the instant a screen opens --
	map vote, garage karts + kart skins, the ability rail + ability skins. Without it those slots
	render empty and pop in while the player is already looking at them. Authored UI art is not
	swept: those images ship with the screens and are the engine's to load.

	The join screen holds for this (bounded -- see LoadingScreenController.ASSET_HOLD), so the vote
	and garage open on a warm cache.

	PreloadAsync yields per asset and a dead or private id can stall its batch, so callers must run
	this OFF a lifecycle thread (LoadingScreenController task.spawns it).

	API:
		AssetPreload.warm()               -- idempotent; safe to call from any thread that may yield
		AssetPreload.warmAbility(id)      -- that ability's sounds, on demand; never yields
		AssetPreload.done()               -- has the whole catalog been warmed?
		AssetPreload.progress()           -- loaded, total
]]

local ContentProvider = game:GetService("ContentProvider")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local MapConfig = require(Config.MapConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local AbilitySkinConfig = require(Config.AbilitySkinConfig)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)

-- A dead id costs one batch instead of the whole catalog; the workers keep the queue moving while
-- one of them sits on a slow fetch.
local BATCH = 8
local WORKERS = 4

local AssetPreload = {}

local loaded = 0
local total = 0
local finished = false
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

	-- The cues a panel fires the instant it is pressed, which is too late to start streaming: cold,
	-- the first one plays seconds after the press or not at all. Only these two folders -- they are a
	-- dozen short files, while Music and the kart loops are large and have their own moments to load in.
	local sounds = ReplicatedStorage:FindFirstChild("Sounds")
	local library = sounds and sounds:FindFirstChild("SoundLibrary")
	for _, folderName in { "UI", "Summon" } do
		local folder = library and library:FindFirstChild(folderName)
		for _, s in (if folder then folder:GetChildren() else {}) do
			if s:IsA("Sound") then
				add(s.SoundId)
			end
		end
	end

	return urls
end

function AssetPreload.warm()
	if warmed then
		return
	end
	warmed = true

	-- The join screen holds on this, so a bug in a config must cost the art, not the boot.
	local ok, urls = pcall(collect)
	if not ok then
		warn("[AssetPreload] collect failed: " .. tostring(urls))
		urls = {}
	end
	total = #urls

	local nextIndex = 1
	local active = 0
	for _ = 1, WORKERS do
		active += 1
		task.spawn(function()
			while nextIndex <= total do
				local i = nextIndex
				nextIndex = i + BATCH
				local batch = table.move(urls, i, math.min(i + BATCH - 1, total), 1, {})
				local success, err = pcall(ContentProvider.PreloadAsync, ContentProvider, batch)
				if not success then
					warn(string.format("[AssetPreload] batch at %d failed: %s", i, tostring(err)))
				end
				loaded += #batch
			end
			active -= 1
		end)
	end
	while active > 0 do
		task.wait(0.05)
	end
	finished = true
end

-- Ability SOUNDS are deliberately not in warm(): the join screen holds on that pass, and most of
-- the roster is never cast in a given session. They're warmed per ability instead, at the two
-- moments a cast becomes likely -- picked in Selection, or picked / already equipped on entering
-- training -- which is seconds of slack before the first press. Uncached, the first cast plays late
-- enough to read as silent (Shield's raise was the report).
local warmedAbilities: { [string]: true } = {}

-- Every Sound under the ability folder, so a skin override and the Sounds buried inside authored
-- VFX rigs come along without the caller knowing which skin is equipped.
function AssetPreload.warmAbility(abilityId: string)
	if warmedAbilities[abilityId] then
		return
	end
	warmedAbilities[abilityId] = true

	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local root = assets and assets:FindFirstChild("AbilityAssets")
	local folder = root and root:FindFirstChild(abilityId)
	if not folder then
		return
	end

	local sounds: { Instance } = {}
	for _, d in folder:GetDescendants() do
		if d:IsA("Sound") and d.SoundId ~= "" then
			table.insert(sounds, d)
		end
	end
	if #sounds == 0 then
		return
	end

	task.spawn(function()
		local ok, err = pcall(ContentProvider.PreloadAsync, ContentProvider, sounds)
		if not ok then
			warn(string.format("[AssetPreload] %s sounds failed: %s", abilityId, tostring(err)))
		end
	end)
end

function AssetPreload.done(): boolean
	return finished
end

function AssetPreload.progress(): (number, number)
	return loaded, total
end

return AssetPreload
