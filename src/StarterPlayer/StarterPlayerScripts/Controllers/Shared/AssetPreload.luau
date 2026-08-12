--!strict
--@title: AssetPreload
--[[@description:
	Warms the image cache for every catalog whose tiles get an Image the instant a screen opens --
	map vote, garage karts + kart skins, the ability rail + ability skins. Without it those slots
	render empty and pop in while the player is already looking at them. Also the race banners
	(+1 LAP / VICTORY / DEFEAT), whose ids live in BannerConfig.

	Authored UI art is otherwise the engine's to load — it ships with the screen and is visible from
	the moment that screen opens. warmAuthored() covers the ones that are NOT: art authored hidden and
	flashed for under a second on a beat (the countdown, the result panels).

	Warmed from ClientInit, before the loader runs — the earliest point in the boot we control, and
	all of it time the player is already spending on the loading screen.

	PreloadAsync yields per asset and a dead or private id can stall its batch, so callers must run
	this OFF a lifecycle thread (ClientInit task.spawns it).

	API:
		AssetPreload.warm()               -- idempotent; safe to call from any thread that may yield
		AssetPreload.warmAuthored()       -- the RACE-MOMENT authored art (see warmAuthored); yields
		AssetPreload.warmAbility(id)      -- that ability's sounds, on demand; never yields
		AssetPreload.done()               -- has the whole catalog been warmed?
		AssetPreload.progress()           -- loaded, total
]]

local ContentProvider = game:GetService("ContentProvider")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local BannerConfig = require(Config.BannerConfig)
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

	-- THE RACE BANNERS: +1 LAP, VICTORY, DEFEAT, OVERTIME. Each is one big word image swapped into
	-- SharedUI.RaceBanner the frame it plays, so a cold id means the slam happens over an empty box —
	-- and it is worst on a phone, where the fetch is slowest and the banner is the whole screen.
	for _, banner in BannerConfig do
		add(banner.word)
		add(banner.line)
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

-- THE AUTHORED RACE MOMENTS. Most authored art is the engine's to load: it ships with the screen and
-- is on screen from the moment that screen opens, so it is resident by the time anyone reads it. These
-- are the exception — art that is authored INVISIBLE and revealed for under a second on a beat that
-- cannot wait for a fetch (3 / 2 / 1 / GO, the result panels). Cold on a phone they arrive after the
-- beat they were the point of, which is exactly the pop-in this exists to remove.
--
-- Whole containers rather than a list of paths: the art lives in Studio, so any list here would be a
-- second copy of the layout that goes stale the first time a frame is renamed.
local AUTHORED_SCREENS = { "SharedUI", "WinPanel" }
local AUTHORED_WAIT = 20
local authoredWarmed = false

function AssetPreload.warmAuthored()
	if authoredWarmed then
		return
	end
	authoredWarmed = true
	local pg = Players.LocalPlayer:WaitForChild("PlayerGui", AUTHORED_WAIT)
	if not pg then
		return
	end
	local items: { Instance } = {}
	for _, name in AUTHORED_SCREENS do
		local screen = pg:WaitForChild(name, AUTHORED_WAIT)
		if screen then
			for _, d in screen:GetDescendants() do
				-- Only uploaded art. A rbxthumb:// avatar bust is per-player and written at runtime, so
				-- there is nothing here to warm for it.
				local image = if d:IsA("ImageLabel") or d:IsA("ImageButton") then (d :: any).Image else ""
				if string.match(image, "^rbxassetid://") then
					table.insert(items, d)
				end
			end
		end
	end
	for i = 1, #items, BATCH do
		local batch = table.move(items, i, math.min(i + BATCH - 1, #items), 1, {})
		local ok, err = pcall(ContentProvider.PreloadAsync, ContentProvider, batch)
		if not ok then
			warn(string.format("[AssetPreload] authored batch at %d failed: %s", i, tostring(err)))
		end
	end
end

-- An ability's OWN assets are deliberately not in warm(): the join screen holds on that pass, and
-- most of the roster is never cast in a given session. They're warmed per ability instead, at the
-- moments a cast becomes likely -- picked in Selection, picked / equipped on entering training, or
-- carried by someone on the grid (warmRacers) -- which is seconds of slack before the first press.
--
-- SOUNDS AND VISUALS BOTH. This used to collect Sounds only, on the reading that a late sound is the
-- one you notice ("Shield's raise plays late enough to read as silent"). But a mesh or a particle
-- texture that isn't resident yet stalls the same way, and it stalls where it is most visible: the
-- first Shield of a race pops in as untextured hexagons, the first rocket as an invisible missile.
-- The cost of including them is one batched fetch of assets this session is about to need anyway.
local warmedAbilities: { [string]: true } = {}

-- Instances whose content the engine has to fetch. Passing the holder rather than the id string lets
-- ContentProvider resolve every content property it owns (a MeshPart is mesh AND texture).
local function isContentHolder(d: Instance): boolean
	return d:IsA("Sound")
		or d:IsA("MeshPart")
		or d:IsA("SpecialMesh")
		or d:IsA("ParticleEmitter")
		or d:IsA("Decal")
		or d:IsA("Texture")
		or d:IsA("Beam")
		or d:IsA("Trail")
end

-- Everything under the ability folder, so a skin override and the assets buried inside authored VFX
-- rigs come along without the caller knowing which skin is equipped.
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

	local items: { Instance } = {}
	for _, d in folder:GetDescendants() do
		if isContentHolder(d) then
			table.insert(items, d)
		end
	end
	if #items == 0 then
		return
	end

	task.spawn(function()
		-- Batched for the same reason warm() is: a dead or private id costs one batch, not the rest of
		-- the ability. Sequential here rather than pooled -- this is one ability's worth of assets on a
		-- background thread, not the whole catalog.
		for i = 1, #items, BATCH do
			local batch = table.move(items, i, math.min(i + BATCH - 1, #items), 1, {})
			local ok, err = pcall(ContentProvider.PreloadAsync, ContentProvider, batch)
			if not ok then
				warn(string.format("[AssetPreload] %s batch at %d failed: %s", abilityId, i, tostring(err)))
			end
		end
		-- Content is resident; now park the expensive CLONE too, so the first cast pays for neither.
		-- See docs/ability-asset-cost.md -- Shield's shell is 339 instances and ~6 ms to build.
		local okPrewarm, err = pcall(function()
			require(ReplicatedStorage.Scripts.Abilities.Util.Assets).prewarmAbility(abilityId)
		end)
		if not okPrewarm then
			warn(string.format("[AssetPreload] %s prewarm failed: %s", abilityId, tostring(err)))
		end
	end)
end

-- Warm every ability actually on the grid, ours and theirs. A racer's rack rides their kart as
-- Ability1..3 (the same attributes the HUD mirrors while spectating) and bots stamp theirs the same
-- way, so one scan covers the whole field -- including the abilities that will be cast AT us, which
-- no amount of watching our own picks would ever have found.
function AssetPreload.warmRacers()
	local scripts = ReplicatedStorage:FindFirstChild("Scripts")
	local module = scripts and scripts:FindFirstChild("MatchScene")
	local ok, MatchScene = pcall(require, module :: any)
	if not ok or not MatchScene then
		return
	end
	for _, kart in MatchScene.eachKart() do
		for _, attr in { "Ability1", "Ability2", "Ability3" } do
			local id = kart:GetAttribute(attr)
			if type(id) == "string" and id ~= "" then
				AssetPreload.warmAbility(id)
			end
		end
	end
end

function AssetPreload.done(): boolean
	return finished
end

function AssetPreload.progress(): (number, number)
	return loaded, total
end

return AssetPreload
