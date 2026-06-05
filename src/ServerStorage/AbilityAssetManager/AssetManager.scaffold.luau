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
		warn("[AssetManager] AbilityAssets root not found under ReplicatedStorage.Shared")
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
		stub.Parent = parent
		table.insert(created, stub)
	end

	return created
end

return Scaffold
