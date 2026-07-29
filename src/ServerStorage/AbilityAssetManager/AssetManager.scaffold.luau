--!nonstrict
-- nonstrict: Studio plugin module; mutates the DataModel (creates Instances).
--@title: AssetManager.scaffold
--[[@description:
	Stub-creation half of the Ability Asset Manager plugin (split out of
	AssetManager.core, which is now read-only scan/report):

	  * stub(category, leafName)  — build ONE editable placeholder Instance for a
	    category: a Sound with a blank SoundId, a Part+ParticleEmitter for VFX, or a
	    Model+PrimaryPart — so the artist just pastes an id / paints the emitter.
	  * paths(id, paths)          — for each "Cat/.../Leaf" need, ensure the folder
	    chain under AbilityAssets/<id> and create the leaf via stub() (skipping leaves
	    that already exist). Returns the created Instances.

	Location/resolve goes through AssetPaths (shared with core). See Util/Assets.luau
	for the runtime path scheme these stubs are authored to satisfy.
]]

local AssetPaths = require(script.Parent:FindFirstChild("AssetPaths"))
local SoundManifest = require(script.Parent:FindFirstChild("SoundManifest"))

local Scaffold = {}

-- Find-or-create a child Folder named `name` under `parent`.
local function ensureFolder(parent: Instance, name: string): Folder
	local existing = parent:FindFirstChild(name)
	if existing and existing:IsA("Folder") then return existing end
	local f = Instance.new("Folder")
	f.Name = name
	f.Parent = parent
	return f
end

-- Walk / create a "A/B/C" folder chain under `root`; nil path returns `root` itself.
local function ensureNestedFolder(root: Instance, path: string?): Instance
	local parent: Instance = root
	if path then
		for seg in string.gmatch(path, "[^/]+") do
			parent = ensureFolder(parent, seg)
		end
	end
	return parent
end

-- ── public: stub one leaf ────────────────────────────────────────────────────

-- Build an editable stub for `leafName` in category `category`.
function Scaffold.stub(category: string, leafName: string): Instance
	if category == "Sounds" then
		local s = Instance.new("Sound")
		s.Name = leafName
		s.SoundId = "" -- paste the rbxassetid here, then press play to test
		return s
	elseif category == "Models" then
		local m = Instance.new("Model")
		m.Name = leafName
		local root = Instance.new("Part")
		root.Name = "Root"
		root.Size = Vector3.new(2, 2, 2)
		root.Anchored = true
		root.CanCollide = false
		root.Transparency = 0.4
		root.Parent = m
		m.PrimaryPart = root
		return m
	end
	-- VFX (and any other category): a paintable emitter on an invisible anchor part.
	local part = Instance.new("Part")
	part.Name = leafName
	part.Size = Vector3.new(1, 1, 1)
	part.Transparency = 1
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	local emitter = Instance.new("ParticleEmitter")
	emitter.Rate = 20
	emitter.Lifetime = NumberRange.new(0.6, 1.0)
	emitter.Parent = part
	return part
end

-- ── public: scaffold a set of needed paths ───────────────────────────────────

-- Create stubs for each "Cat/.../Leaf" path under AbilityAssets/<id>, making any
-- missing folders along the way. Skips a path whose leaf already exists. Returns the
-- created leaf Instances (caller owns ChangeHistory + Selection).
function Scaffold.paths(id: string, paths: { string }): { Instance }
	local froot = AssetPaths.assetsRoot()
	if not froot then
		warn("[AssetManager] AbilityAssets root not found under ReplicatedStorage.Assets")
		return {}
	end
	local idFolder = ensureFolder(froot, id)
	local created: { Instance } = {}

	for _, path in paths do
		-- Split into segments; last is the leaf, earlier are folders (incl. category).
		local segs: { string } = {}
		for seg in string.gmatch(path, "[^/]+") do
			table.insert(segs, seg)
		end
		if #segs == 0 then continue end
		local category = segs[1]
		local leafName = segs[#segs]

		-- Walk/create folders for every segment except the leaf.
		local parent: Instance = idFolder
		for i = 1, #segs - 1 do
			parent = ensureFolder(parent, segs[i])
		end

		if parent:FindFirstChild(leafName) then continue end -- already there
		local stub = Scaffold.stub(category, leafName)
		-- If the SoundManifest knows this id/Sounds/<leaf>, fill the stub's id so the
		-- scaffold lands a ready-to-play Sound instead of a blank one.
		if category == "Sounds" and stub:IsA("Sound") then
			local entry = SoundManifest.ABILITY[id] and SoundManifest.ABILITY[id][leafName]
			if entry then Scaffold.applySound(stub, entry) end
		end
		stub.Parent = parent
		table.insert(created, stub)
	end

	return created
end

-- ── public: fill Sound ids from the manifest ─────────────────────────────────

-- Copy a manifest entry { id, volume?, looped? } onto a Sound.
function Scaffold.applySound(s: Sound, entry: { id: string, volume: number?, looped: boolean? })
	s.SoundId = entry.id
	if entry.volume ~= nil then s.Volume = entry.volume end
	if entry.looped ~= nil then s.Looped = entry.looped end
end

-- Create / fill every Sound in the manifest: ability sounds at
-- AbilityAssets/<id>/Sounds/<name>, skin overrides at
-- AbilityAssets/<id>/Skins/<skinId>/Sounds/<name> (so Assets.playSound resolves both), and the
-- loose kart / race / UI library at Shared/SoundLibrary/<name>. Idempotent — an existing
-- Sound keeps its place; only its id/volume/looped are (re)written from the manifest.
-- Returns the touched Instances (caller owns ChangeHistory + Selection).
function Scaffold.fillFromManifest(): { Instance }
	local froot = AssetPaths.assetsRoot()
	if not froot then
		warn("[AssetManager] AbilityAssets root not found under ReplicatedStorage.Assets")
		return {}
	end
	local touched: { Instance } = {}

	-- Find-or-create a Sound named `name` under `parent`, then apply `entry`.
	local function ensureSound(parent: Instance, name: string, entry)
		local s = parent:FindFirstChild(name)
		if not (s and s:IsA("Sound")) then
			if s then s:Destroy() end -- a non-Sound squatting the name
			s = Instance.new("Sound")
			s.Name = name
			s.Parent = parent
		end
		Scaffold.applySound(s, entry)
		table.insert(touched, s)
	end

	for id, sounds in SoundManifest.ABILITY do
		local soundsFolder = ensureFolder(ensureFolder(froot, id), "Sounds")
		for name, entry in sounds do
			ensureSound(soundsFolder, name, entry)
		end
	end

	for id, skins in SoundManifest.SKIN or {} do
		local skinsFolder = ensureFolder(ensureFolder(froot, id), "Skins")
		for skinId, sounds in skins do
			local soundsFolder = ensureFolder(ensureFolder(skinsFolder, skinId), "Sounds")
			for name, entry in sounds do
				ensureSound(soundsFolder, name, entry)
			end
		end
	end

	-- Loose library under ReplicatedStorage.Sounds.SoundLibrary (froot is now the
	-- top-level Assets folder, so froot.Parent is ReplicatedStorage). Entries may name a
	-- `folder` ("Engine", "Karts/Kart1", …); a Sound already sitting flat (or in the wrong
	-- folder) is MOVED into place rather than duplicated, so SoundKit's recursive
	-- by-name lookup stays unambiguous.
	local rs = froot.Parent
	if rs and #SoundManifest.LIBRARY > 0 then
		local sounds = ensureFolder(rs, "Sounds")
		local lib = ensureFolder(sounds, "SoundLibrary")
		for _, entry in SoundManifest.LIBRARY do
			local target = ensureNestedFolder(lib, entry.folder)
			local existing = lib:FindFirstChild(entry.name, true)
			if existing and existing:IsA("Sound") then
				if existing.Parent ~= target then existing.Parent = target end
				Scaffold.applySound(existing, entry)
				table.insert(touched, existing)
			else
				if existing then existing:Destroy() end -- a non-Sound squatting the name
				ensureSound(target, entry.name, entry)
			end
		end
	end

	return touched
end

return Scaffold
