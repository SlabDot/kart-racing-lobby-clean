--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AssetPreload
--[[@description:
	Warms the small certainly-seen set at join (map vote images, race banner words) and everything
	else on its real signal: a kart's meshes when it spawns, an ability's content when a cast becomes
	likely. One batch in flight at a time so warms never race each other (or the world) for the pipe.

	API:
		AssetPreload.warm()               -- idempotent; safe from any thread that may yield
		AssetPreload.warmAuthored()       -- race-moment authored art (countdown, result panels); yields
		AssetPreload.warmAbility(id)      -- that ability's content + clone prewarm; never yields
		AssetPreload.warmRacers()         -- every ability on the current grid
		AssetPreload.warmKart(id, model?) -- that kart template's meshes/liveries; never yields
		AssetPreload.watchKarts()         -- warm every kart as it spawns into this client
		AssetPreload.audit()              -- failures + on-screen image status + own kart, one string
		AssetPreload.done() / .progress() -- catalog state, for the boot screen
	/preloadaudit (staff) prints audit() into the caller's own F9 console via Start().
]]

local ContentProvider = game:GetService("ContentProvider")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local BannerConfig = require(Config.BannerConfig)
local MapConfig = require(Config.MapConfig)
local KartSkinConfig = require(Config.KartSkinConfig)

local AssetPreload = {}

local loaded = 0
local total = 0
local finished = false
local warmed = false

-- Studio reports Failure for valid ids through the whole ContentProvider surface; only a live
-- client's verdicts mean anything.
local TRUST_FETCH_STATUS = not RunService:IsStudio()

local FAILURE_STATUS: { [Enum.AssetFetchStatus]: true } = {
	[Enum.AssetFetchStatus.Failure] = true,
	[Enum.AssetFetchStatus.TimedOut] = true,
}

-- id -> the status that condemned it, for audit(). A Sound is never recorded: PreloadAsync reports
-- Failure for any sound not yet played, which is every sound we warm.
local failed: { [string]: Enum.AssetFetchStatus } = {}
local soundIds: { [string]: true } = {}

local function noteSound(id: any)
	if type(id) == "string" and id ~= "" then
		soundIds[id] = true
	end
end

-- The single door every warm goes through. ONE BATCH IN FLIGHT: a race start fires several warms at
-- once (catalog, authored screens, karts, abilities), and letting them fan out is how healthy ids
-- came back TimedOut on slow clients.
local batchBusy = false

local function preloadBatch(items: { any }, label: string, onResolved: (() -> ())?)
	if #items == 0 then
		return
	end
	while batchBusy do
		task.wait(0.1)
	end
	batchBusy = true
	local ok, err = pcall(ContentProvider.PreloadAsync, ContentProvider, items, function(id: string, status)
		if onResolved then
			onResolved()
		end
		if status == Enum.AssetFetchStatus.Success then
			failed[id] = nil
		elseif TRUST_FETCH_STATUS and FAILURE_STATUS[status] and not soundIds[id]
			and string.match(id, "^rbxassetid://%d") ~= nil then
			failed[id] = status
		end
	end)
	batchBusy = false
	if not ok then
		warn(string.format("[AssetPreload] %s failed: %s", label, tostring(err)))
	end
end

-- The join catalog: only what a player certainly sees before opening anything — the map vote images
-- and the race banner words. Icons draw inside panels the player opens (the open animation hides the
-- fetch) and sounds fetch themselves when a Sound replicates.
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
	for _, banner in BannerConfig do
		add(banner.word)
		add(banner.line)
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

-- FETCHED IS NOT DRAWN. PreloadAsync gets the bytes; the decode into a drawable texture happens on
-- the first frame the image is actually RENDERED, and on a phone that is a visible beat. It is only
-- ever noticed on art that appears for well under a second on a beat that cannot wait — 3 / 2 / 1 /
-- GO, the +1 LAP and OVERTIME banners — which is why those pop in exactly once, on the run where it
-- matters. Drawing each id at one pixel under everything else pays the decode while nobody is
-- looking. Cheap: a handful of 1px labels for two frames.
local PRIME_FRAMES = 2
local function primeImages(ids: { string })
	if #ids == 0 then
		return
	end
	local pg = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if not pg then
		return
	end
	local screen = Instance.new("ScreenGui")
	screen.Name = "AssetPrime"
	screen.DisplayOrder = -1000
	screen.ResetOnSpawn = false
	screen.Parent = pg
	for _, id in ids do
		local img = Instance.new("ImageLabel")
		img.BackgroundTransparency = 1
		-- Rendered, so it rasterises; not 1, which lets the engine skip it entirely.
		img.ImageTransparency = 0.99
		img.Size = UDim2.fromOffset(1, 1)
		img.Image = id
		img.Parent = screen
	end
	for _ = 1, PRIME_FRAMES do
		RunService.RenderStepped:Wait()
	end
	screen:Destroy()
end

-- THE AUTHORED RACE MOMENTS. Most authored art is the engine's to load: it ships with the screen and
-- is on screen from the moment that screen opens, so it is resident by the time anyone reads it. These
-- are the exception -- art authored INVISIBLE and revealed for under a second on a beat that cannot
-- wait for a fetch (3 / 2 / 1 / GO, the banner words, the result panels). Cold on a phone they arrive
-- after the beat they were the point of, which is exactly the pop-in this exists to remove.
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
	local ids: { string } = {}
	local seen: { [string]: true } = {}
	for _, name in AUTHORED_SCREENS do
		local screen = pg:WaitForChild(name, AUTHORED_WAIT)
		for _, d in if screen then screen:GetDescendants() else {} do
			-- Only uploaded art. An rbxthumb:// avatar bust is per-player and written at runtime, so
			-- there is nothing here to warm for it.
			local image = if d:IsA("ImageLabel") or d:IsA("ImageButton") then (d :: any).Image else ""
			if string.match(image, "^rbxassetid://") then
				table.insert(items, d)
				if not seen[image] then
					seen[image] = true
					table.insert(ids, image)
				end
			end
		end
	end
	preloadBatch(items, "authored")
	-- The banner WORDS are swapped in at runtime from BannerConfig, so they are in no authored screen
	-- to be found by the walk above — and they are the other art that has to be right on the frame it
	-- appears (+1 LAP over the road, OVERTIME, the result words).
	for _, banner in BannerConfig do
		for _, id in { banner.word, banner.line } do
			if type(id) == "string" and string.match(id, "^rbxassetid://") and not seen[id] then
				seen[id] = true
				table.insert(ids, id)
			end
		end
	end
	primeImages(ids)
end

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

-- Per ability, at the moments a cast becomes likely (picked in Selection, equipped in training, on
-- the grid) — most of the roster is never cast in a session, so nothing here is in warm().
local warmedAbilities: { [string]: true } = {}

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
	local items = contentOf(folder)
	if #items == 0 then
		return
	end
	task.spawn(function()
		preloadBatch(items, "ability " .. abilityId)
		-- Content is resident; park the expensive CLONE too, so the first cast pays for neither.
		-- See docs/ability-asset-cost.md — Shield's shell is 339 instances and ~6 ms to build.
		local okPrewarm, err = pcall(function()
			require(ReplicatedStorage.Scripts.Abilities.Util.Assets).prewarmAbility(abilityId)
		end)
		if not okPrewarm then
			warn(string.format("[AssetPreload] %s prewarm failed: %s", abilityId, tostring(err)))
		end
	end)
end

-- Every ability on the current grid, ours and theirs: a racer's rack rides their kart as Ability1..3
-- (the spectate mirror attributes), so one scan covers the abilities that will be cast AT us too.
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

-- The kart model itself: its meshes only start downloading when the spawned kart first draws, which
-- is the starting grid — and a MeshPart whose fetch fails can never be re-pointed (MeshId is not
-- script-writable), so fetching before the moment of need is the only defence meshes have.
local warmedKarts: { [string]: true } = {}

-- `modelName` is the MODEL skin, the same override Lifecycle builds from.
function AssetPreload.warmKart(kartId: string, modelName: string?): boolean
	local key = if modelName and #modelName > 0 then kartId .. "/" .. modelName else kartId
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

-- "The kart isn't there", "the icon is blank" and "the map is untextured" all look the same to a
-- player: never replicated, replicated-but-hidden, or there with content that never arrived. This
-- answers which, for the screen and the local kart, in one call.
function AssetPreload.audit(): string
	local lp = Players.LocalPlayer
	local lines: { string } = { "=== AssetPreload audit ===" }
	table.insert(lines, string.format("  preloaded %d/%d, queue=%d", loaded, total, ContentProvider.RequestQueueSize))
	table.insert(lines, string.format("  boot: ClientBootReady=%s BootScreenDone=%s loadingSeconds=%s",
		tostring(lp:GetAttribute("ClientBootReady")), tostring(lp:GetAttribute("BootScreenDone")),
		tostring(workspace:GetAttribute("Kart_LoadingSeconds"))))

	local stale: { string } = {}
	for id, status in failed do
		table.insert(stale, string.format("%s (%s)", id, status.Name))
	end
	table.insert(lines, string.format("  failed fetches: %d%s", #stale,
		if #stale > 0 then "\n    " .. table.concat(stale, "\n    ") else ""))

	local pg = lp:FindFirstChildOfClass("PlayerGui")
	local checked, byStatus = 0, {} :: { [string]: number }
	if pg then
		for _, d in pg:GetDescendants() do
			if (d:IsA("ImageLabel") or d:IsA("ImageButton")) and d.Visible then
				local id = (d :: any).Image
				if string.match(id, "^rbxassetid://") then
					checked += 1
					local status = ContentProvider:GetAssetFetchStatus(id)
					if status ~= Enum.AssetFetchStatus.Success then
						byStatus[status.Name] = (byStatus[status.Name] or 0) + 1
						-- Only a verdict earns its own line: None is a panel not yet opened, Loading is
						-- in flight, and spelling those out buried the failures past the 16k print cap.
						if FAILURE_STATUS[status] then
							table.insert(lines, string.format("  IMAGE %s = %s (%s)", d:GetFullName(), id, status.Name))
						end
					end
				end
			end
		end
	end
	local counts: { string } = {}
	for name, n in byStatus do
		table.insert(counts, string.format("%s=%d", name, n))
	end
	table.sort(counts)
	table.insert(lines, string.format("  on-screen images: %d checked, not resident: %s",
		checked, if #counts > 0 then table.concat(counts, " ") else "none"))

	local scripts = ReplicatedStorage:FindFirstChild("Scripts")
	local okScene, MatchScene = pcall(require, (scripts and scripts:FindFirstChild("MatchScene")) :: any)
	local kart = if okScene and MatchScene then MatchScene.findByOwner(lp.UserId) else nil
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

-- /preloadaudit lands here. The audit is client state, so the server command can only ask this
-- client to print its own copy; the print mirrors to the caller's F9 console.
function AssetPreload.Start()
	local Network = require(ReplicatedStorage.Scripts.Network)
	Network.onClient("PreloadAudit", function()
		AssetPreload.audit() -- audit() prints its own report; printing the return doubled it
	end)
end

return AssetPreload
