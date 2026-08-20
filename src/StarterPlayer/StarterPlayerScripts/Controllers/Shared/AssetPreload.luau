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

	Warmed from ClientInit once the logo intro has played. The boot screen does NOT hold on it — it
	lifts on ClientBootReady — so this is a head start on the catalog, not a guarantee it is resident.

	PreloadAsync yields per asset and a dead or private id can stall the whole pass, so callers must run
	this OFF a lifecycle thread (ClientInit task.spawns it). Every fetch goes through one door
	(preloadBatch): one call per pass rather than a fan-out of small ones, held back while the engine's
	own queue is deep. The engine gives up on a content id permanently the first time it fails,
	so a failure is re-requested under a cache-busting URL and the images showing it are re-pointed at
	the copy that arrived. Meshes cannot be healed that way -- see the note above FAILURE_STATUS.

	API:
		AssetPreload.warm()               -- idempotent; safe to call from any thread that may yield
		AssetPreload.warmAuthored()       -- the RACE-MOMENT authored art (see warmAuthored); yields
		AssetPreload.warmAbility(id)      -- that ability's sounds, on demand; never yields
		AssetPreload.warmKart(id, model?) -- that kart template's meshes/liveries; never yields
		AssetPreload.watchKarts()         -- warm every kart as it spawns into this client
		AssetPreload.audit()              -- replicated / hidden / unfetched, for the screen + our kart
		AssetPreload.done()               -- has the whole catalog been warmed?
		AssetPreload.progress()           -- loaded, total
]]

local ContentProvider = game:GetService("ContentProvider")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local BannerConfig = require(Config.BannerConfig)
local MapConfig = require(Config.MapConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local AbilitySkinConfig = require(Config.AbilitySkinConfig)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)

-- ONE CALL PER PASS, NOT A FAN-OUT. This used to split every pass into batches of 8 across 4 worker
-- threads, which is four concurrent request streams competing with the world streaming in behind the
-- boot screen -- and Roblox's own performance guidance says to hand PreloadAsync a single table and
-- read progress off the callback instead of calling it in a loop. The callback reports per asset
-- either way, so batching bought nothing that the status callback does not already give us.
local QUEUE_CEILING = 32
local QUEUE_WAIT = 10

-- Back off while the engine already has a deep queue: on a join the map, the character and the
-- authored screens are all arriving at once, and adding a catalogue on top is how a fetch times out.
-- Bounded, and deliberately NOT used as a "loading finished" signal -- the queue rises and falls as
-- the world streams, so waiting for zero would never return.
local function awaitQueue()
	local deadline = os.clock() + QUEUE_WAIT
	while ContentProvider.RequestQueueSize > QUEUE_CEILING and os.clock() < deadline do
		task.wait(0.1)
	end
end

local AssetPreload = {}

local loaded = 0
local total = 0
local finished = false
local warmed = false

-- A FAILED FETCH IS PERMANENT, AND ASKING FOR THE SAME ID AGAIN CANNOT UNDO IT. PreloadAsync returns
-- normally whether an asset arrived or not, so a failure here was invisible; worse, the engine has not
-- retried failed content since 2017 and the refusal is cached against the URL, so a second request for
-- the same id resolves straight back to Failure. `rbxassetid://<id>` expands to
-- assetdelivery.roblox.com/v1/asset?id=<id>, so appending a query parameter is a different URL that
-- misses that cache and genuinely re-requests. Undocumented, and the only thing that works.
--
-- Only what can be re-pointed is healed. Image / Decal.Texture / MeshPart.TextureID are writable at
-- runtime; MeshPart.MeshId is NOT (script write access is restricted — collision geometry can't be
-- rebuilt), so a kart mesh that misses its fetch is missing for the session and no amount of
-- re-requesting reaches it. That is what warmKart is for: for meshes the only defence is fetching
-- them before the moment they are needed.

-- STUDIO LIES ABOUT FETCHES. Measured against this place: a valid, in-use image id reports Failure
-- through the PreloadAsync callback and Loading from GetAssetFetchStatus — and so does a deliberately
-- bogus one. Recording that would heal assets nobody broke, spend every attempt doing it, and end a
-- playtest with a report about nothing. A live client is the only place the status means anything.
local TRUST_FETCH_STATUS = not RunService:IsStudio()

local FAILURE_STATUS: { [Enum.AssetFetchStatus]: true } = {
	[Enum.AssetFetchStatus.Failure] = true,
	[Enum.AssetFetchStatus.TimedOut] = true,
}
-- Loading and None are in-flight, not verdicts, and a client that never gets past them is a client
-- with no connection left to fix.
local MAX_ATTEMPTS = 3
-- Spread out rather than tight: the usual cause is a pipe saturated by the world streaming in, and
-- re-asking immediately just loses the same race again.
local HEAL_DELAYS = { 5, 15, 40 }

local failed: { [string]: true } = {}
local attempts: { [string]: number } = {}
-- PreloadAsync reports Failure for a Sound whose load pipeline never started, which is every sound we
-- warm without playing it first. Healing those would burn attempts on assets that are fine.
local soundIds: { [string]: true } = {}
local healQueued = false
local gaveUp = false

local function noteSound(id: any)
	if type(id) == "string" and id ~= "" then
		soundIds[id] = true
	end
end

local function baseId(url: string): string
	local cut = string.find(url, "&", 1, true)
	return if cut then string.sub(url, 1, cut - 1) else url
end

-- One cache-busted re-request, then re-point everything showing the dead id at the URL that worked.
-- Assigning the ORIGINAL id back would be a no-op — that is the URL the client has already refused.
local function heal(id: string): boolean
	-- The callback's verdict is re-checked before it is acted on: it can report Failure on an asset
	-- that is merely still in flight, and rewriting every label onto a busted URL over that would be a
	-- worse bug than the one being fixed. By the first heal pass a genuine load has long since settled.
	if ContentProvider:GetAssetFetchStatus(id) == Enum.AssetFetchStatus.Success then
		failed[id] = nil
		return true
	end
	local n = (attempts[id] or 0) + 1
	attempts[id] = n
	if n > MAX_ATTEMPTS then
		return false
	end
	local url = id .. "&retry=" .. n
	local arrived = false
	pcall(ContentProvider.PreloadAsync, ContentProvider, { url }, function(_, status)
		arrived = status == Enum.AssetFetchStatus.Success
	end)
	if not arrived then
		return false
	end
	local pg = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	for _, d in (if pg then pg:GetDescendants() else {}) do
		if d:IsA("ImageLabel") or d:IsA("ImageButton") then
			local img = d :: any
			if baseId(img.Image) == id then
				img.Image = url
			end
		end
	end
	failed[id] = nil
	return true
end

local function healFailed()
	if healQueued then
		return
	end
	healQueued = true
	task.spawn(function()
		for _, delay in HEAL_DELAYS do
			task.wait(delay)
			local pending: { string } = {}
			for id in failed do
				if (attempts[id] or 0) < MAX_ATTEMPTS then
					table.insert(pending, id)
				end
			end
			if #pending == 0 then
				break
			end
			for _, id in pending do
				heal(id)
			end
		end
		healQueued = false
		local left: { string } = {}
		for id in failed do
			table.insert(left, id)
		end
		-- ONE LINE, ONCE. Latched, because every later pass (a kart spawning, an ability warming)
		-- re-enters the healer and finds the same exhausted ids. It cannot fire in Studio at all —
		-- nothing is recorded there (see TRUST_FETCH_STATUS). The full picture is AssetPreload.audit(),
		-- which prints when somebody asks for it, not at whoever has the output window open.
		if #left > 0 and not gaveUp then
			gaveUp = true
			warn(string.format("[AssetPreload] %d asset(s) never fetched; AssetPreload.audit() lists them",
				#left))
		end
	end)
end

-- The single door every preload goes through, so a failure is recorded wherever it happens.
local function preloadBatch(items: { any }, label: string, onResolved: (() -> ())?)
	if #items == 0 then
		return
	end
	awaitQueue()
	local ok, err = pcall(ContentProvider.PreloadAsync, ContentProvider, items, function(id: string, status)
		if onResolved then
			onResolved()
		end
		if status == Enum.AssetFetchStatus.Success then
			failed[id] = nil
		elseif TRUST_FETCH_STATUS and FAILURE_STATUS[status] and not soundIds[id] then
			failed[id] = true
		end
	end)
	if not ok then
		warn(string.format("[AssetPreload] %s failed: %s", label, tostring(err)))
	end
	if next(failed) then
		healFailed()
	end
end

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
				noteSound(s.SoundId)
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

	-- A bug in a config must cost the art, not the boot.
	local ok, urls = pcall(collect)
	if not ok then
		warn("[AssetPreload] collect failed: " .. tostring(urls))
		urls = {}
	end
	total = #urls
	preloadBatch(urls, "catalog", function()
		loaded += 1
	end)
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
	preloadBatch(items, "authored screens")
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
			if d:IsA("Sound") then
				noteSound((d :: Sound).SoundId)
			end
		end
	end
	if #items == 0 then
		return
	end

	task.spawn(function()
		-- Batched for the same reason warm() is: a dead or private id costs one batch, not the rest of
		-- the ability. Sequential here rather than pooled -- this is one ability's worth of assets on a
		-- background thread, not the whole catalog.
		preloadBatch(items, "ability " .. abilityId)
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

-- THE KART ITSELF, which nothing warmed before this. collect() gathers a kart's 2D tile and none of
-- the model it is a tile FOR: the meshes and liveries only start downloading when the spawned kart
-- first has to be drawn, which is the starting grid. A client that loses that race spends the first
-- corner driving a kart it cannot see -- the sim, the camera and the HUD are all fine, because none
-- of them are waiting on content.
--
-- Templates live in ReplicatedStorage (not streamed), so the instances are here from boot and only
-- their content has to be fetched. One kart is ~80 assets; the whole shelf is ~1500, which is why
-- this is per-kart and not a shelf-wide pass at join.
local warmedKarts: { [string]: true } = {}

local function contentOf(root: Instance): { Instance }
	local items: { Instance } = {}
	for _, d in root:GetDescendants() do
		if isContentHolder(d) then
			table.insert(items, d)
			if d:IsA("Sound") then
				noteSound((d :: Sound).SoundId)
			end
		end
	end
	return items
end

local function warmInstances(items: { Instance }, label: string)
	if #items == 0 then
		return
	end
	task.spawn(function()
		preloadBatch(items, label)
	end)
end

-- `modelName` is the MODEL skin, the same override Lifecycle builds from: a kart wearing one races in
-- a different template entirely, so warming its base id would warm the wrong meshes.
function AssetPreload.warmKart(kartId: string, modelName: string?): boolean
	local key = kartId .. "/" .. (modelName or "")
	if warmedKarts[key] then
		return true
	end
	local templates = ReplicatedStorage:FindFirstChild("KartTemplates")
	local template = templates
		and (KartSkinConfig.findTemplate(templates, modelName or kartId) or KartSkinConfig.findTemplate(templates, kartId))
	if not template then
		return false
	end
	warmedKarts[key] = true
	warmInstances(contentOf(template), "kart " .. key)
	return true
end

-- The catch-all behind warmKart's prediction: whatever actually spawned, warmed off the live model.
-- Late for our own kart on a cold client, but it is the only pass that covers rivals and bots without
-- the client having to know what anyone equipped. The live model is only walked when the template
-- lookup came up empty -- otherwise it is the same ids the template pass already fetched.
function AssetPreload.watchKarts()
	local scripts = ReplicatedStorage:FindFirstChild("Scripts")
	local module = scripts and scripts:FindFirstChild("MatchScene")
	local ok, MatchScene = pcall(require, module :: any)
	if not ok or not MatchScene then
		return
	end
	MatchScene.observeKarts(function(kart: Model)
		local kartId = kart:GetAttribute("KartId")
		local modelSkin = kart:GetAttribute("ModelSkin")
		local covered = typeof(kartId) == "string"
			and AssetPreload.warmKart(kartId, if typeof(modelSkin) == "string" and #modelSkin > 0 then modelSkin else nil)
		if not covered then
			warmInstances(contentOf(kart), "spawned kart " .. kart.Name)
		end
	end, function() end)
end

-- WHICH OF THE THREE IS IT. "The kart isn't there", "the icon is blank" and "the map is untextured"
-- all look the same to a player and have nothing in common underneath: the instance never replicated,
-- it replicated and something is hiding it, or it is right there with content that never arrived.
-- This answers that, for the whole screen and for the local kart, in one call.
function AssetPreload.audit(): string
	local lp = Players.LocalPlayer
	local lines: { string } = { "=== AssetPreload audit ===" }
	table.insert(lines, string.format("  preloaded %d/%d, queue=%d", loaded, total, ContentProvider.RequestQueueSize))
	-- A controller the loader abandoned at its 20s timeout never writes its icons, and a blank slot
	-- from that looks exactly like one from a failed fetch. These two say which happened.
	table.insert(lines, string.format("  boot: ClientBootReady=%s BootScreenDone=%s loadingSeconds=%s",
		tostring(lp:GetAttribute("ClientBootReady")), tostring(lp:GetAttribute("BootScreenDone")),
		tostring(workspace:GetAttribute("Kart_LoadingSeconds"))))

	local stale: { string } = {}
	for id in failed do
		table.insert(stale, string.format("%s (%d heal attempt(s))", id, attempts[id] or 0))
	end
	table.insert(lines, string.format("  failed fetches: %d%s", #stale,
		if #stale > 0 then "\n    " .. table.concat(stale, "\n    ") else ""))

	local pg = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	local blank, checked = 0, 0
	if pg then
		for _, d in pg:GetDescendants() do
			if (d:IsA("ImageLabel") or d:IsA("ImageButton")) and d.Visible then
				local id = (d :: any).Image
				if string.match(id, "^rbxassetid://") then
					checked += 1
					local status = ContentProvider:GetAssetFetchStatus(id)
					if status ~= Enum.AssetFetchStatus.Success then
						blank += 1
						table.insert(lines, string.format("  IMAGE %s = %s (%s)", d:GetFullName(), id, status.Name))
					end
				end
			end
		end
	end
	table.insert(lines, string.format("  on-screen images: %d checked, %d not resident", checked, blank))

	local scripts = ReplicatedStorage:FindFirstChild("Scripts")
	local okScene, MatchScene = pcall(require, (scripts and scripts:FindFirstChild("MatchScene")) :: any)
	local kart = if okScene and MatchScene then MatchScene.findByOwner(Players.LocalPlayer.UserId) else nil
	if not kart then
		table.insert(lines, "  own kart: NOT in this client's DataModel (replication, not content)")
	else
		local hidden, unfetched, parts = 0, 0, 0
		for _, d in kart:GetDescendants() do
			if d:IsA("BasePart") then
				parts += 1
				if d.LocalTransparencyModifier >= 1 or d.Transparency >= 1 then
					hidden += 1
				end
			end
			if d:IsA("MeshPart") and d.MeshId ~= ""
				and ContentProvider:GetAssetFetchStatus(d.MeshId) ~= Enum.AssetFetchStatus.Success then
				unfetched += 1
			end
		end
		table.insert(lines, string.format("  own kart %s: %d part(s), %d invisible, %d mesh(es) not resident",
			kart:GetFullName(), parts, hidden, unfetched))
	end

	local out = table.concat(lines, "\n")
	print(out)
	return out
end

function AssetPreload.done(): boolean
	return finished
end

function AssetPreload.progress(): (number, number)
	return loaded, total
end

return AssetPreload
