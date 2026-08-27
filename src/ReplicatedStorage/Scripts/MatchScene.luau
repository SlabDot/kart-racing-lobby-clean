--!strict
--@title: MatchScene
--[[@description:
	Single source of truth for the per-match runtime "scenes" in the Workspace. Each matchmaking
	instance owns one scene folder holding its live instances, so a match's stuff is physically
	grouped — trivial to find, clear (destroy the scene) and spectate:

		Workspace.Matches
		  ├─ Lobby   { Karts, VFX, SFX, Props, Riders }  -- free-roam (MatchId "") : lobby + training
		  ├─ M1      { Karts, VFX, SFX, Props, Riders }  -- one per active match (matchId = scene id)
		  └─ SIM1    { ... }                              -- debug/sim layers

		VFX / SFX / Props are ABILITY-owned and are emptied wholesale by AbilitySweep at PostRace.
		Riders is not: it holds the driver rigs of karts with no player behind them (bots, training
		dummies), which have to survive that sweep to sit in the victory shot.

	Nothing else should hardcode Workspace.Karts: ask MatchScene. The kart Model still carries its
	MatchId attribute (the layer primitive in MatchLayer); the scene is just where it physically
	lives. Server creates scenes authoritatively (they replicate); clients observe/find them.
]]

local RunService = game:GetService("RunService")
local Players = game:GetService("Players")

local MatchLayer = require(script.Parent.MatchLayer)

local MatchScene = {}

local MATCHES_ROOT = "Matches"
local LOBBY_SCENE = "Lobby"
local SUBFOLDERS = { "Karts", "VFX", "SFX", "Props", "Riders" }

MatchScene.MATCHES_ROOT = MATCHES_ROOT
MatchScene.LOBBY_SCENE = LOBBY_SCENE

local IS_SERVER = RunService:IsServer()

-- "" / nil → "Lobby"; otherwise the matchId itself names the scene.
function MatchScene.sceneId(matchId: string?): string
	if matchId == nil or matchId == "" then
		return LOBBY_SCENE
	end
	return matchId
end

-- Is this SCENE a real match? Not the same question as MatchLayer.isMatch, which takes a LAYER id:
-- the lobby layer is "" but its scene is named "Lobby", so isMatch reads the lobby scene as a match
-- and the spectate scans that filtered on it offered the lobby up as something to watch.
function MatchScene.isMatchScene(name: string): boolean
	return name ~= LOBBY_SCENE and MatchLayer.isMatch(name)
end

local function findRoot(): Instance?
	return workspace:FindFirstChild(MATCHES_ROOT)
end

local function ensureFolder(parent: Instance, name: string): Folder
	local f = parent:FindFirstChild(name)
	if f and f:IsA("Folder") then
		return f :: Folder
	end
	local made = Instance.new("Folder")
	made.Name = name
	made.Parent = parent
	return made
end

-- Last-resort parent when no scene subfolder is available (should be near-unreachable once the
-- Lobby scene exists). A single NAMED folder instead of the raw workspace root: keeps stray
-- instances grouped + greppable, and gives sweepLoose() one place to clear. Everything parented
-- here still self-expires via its own Debris/Scope; this just stops anything stranding loose at
-- the root where destroyScene can never reach it.
local LOOSE_NAME = "_LooseFX"
local looseCache: Folder? = nil
local function looseParent(): Folder
	if looseCache and looseCache.Parent then
		return looseCache
	end
	looseCache = ensureFolder(workspace, LOOSE_NAME)
	return looseCache
end

-- Clear any stranded loose-fallback instances. Cheap backstop for teardown paths that don't
-- destroy a scene (legacy RoundService rounds live in the never-destroyed Lobby scene).
function MatchScene.sweepLoose()
	local f = workspace:FindFirstChild(LOOSE_NAME)
	if f then
		f:ClearAllChildren()
	end
end

-- The scene folder for a matchId. Server: create-or-get (with its subfolders). Client: find (nil
-- until it replicates).
function MatchScene.scene(matchId: string?): Folder?
	local id = MatchScene.sceneId(matchId)
	if IS_SERVER then
		local root = ensureFolder(workspace, MATCHES_ROOT)
		local scene = root:FindFirstChild(id)
		if not (scene and scene:IsA("Folder")) then
			scene = ensureFolder(root, id)
			for _, sub in SUBFOLDERS do
				ensureFolder(scene :: Folder, sub)
			end
		end
		return scene :: Folder
	end
	local root = findRoot()
	local scene = root and root:FindFirstChild(id)
	return if scene and scene:IsA("Folder") then scene :: Folder else nil
end

-- A scene subfolder ("Karts" / "VFX" / "SFX" / "Props" / "Riders"). Server create-or-get; client find.
function MatchScene.subFolder(matchId: string?, sub: string): Folder?
	local scene = MatchScene.scene(matchId)
	if not scene then
		return nil
	end
	if IS_SERVER then
		return ensureFolder(scene, sub)
	end
	local f = scene:FindFirstChild(sub)
	return if f and f:IsA("Folder") then f :: Folder else nil
end

function MatchScene.kartsFolder(matchId: string?): Folder?
	return MatchScene.subFolder(matchId, "Karts")
end

-- Every scene's Karts folder (all matches + Lobby), for scans.
function MatchScene.allKartFolders(): { Folder }
	local out: { Folder } = {}
	local root = findRoot()
	if root then
		for _, scene in root:GetChildren() do
			local kf = scene:FindFirstChild("Karts")
			if kf and kf:IsA("Folder") then
				table.insert(out, kf :: Folder)
			end
		end
	end
	return out
end

-- Every kart Model across all scenes (replaces `workspace.Karts:GetChildren()` scans).
function MatchScene.eachKart(): { Model }
	local out: { Model } = {}
	for _, kf in MatchScene.allKartFolders() do
		for _, m in kf:GetChildren() do
			if m:IsA("Model") then
				table.insert(out, m)
			end
		end
	end
	return out
end

-- findByOwner / bodyOf were O(scenes x karts) linear scans (a GetAttribute per kart) on every
-- call, and they're hit constantly (abilities + per-frame controllers). Maintain an index off
-- observeKarts so both are O(1) lookups. Lazily started on first query; one observer per runtime
-- (server / each client). OwnerUserId is unique across Karts folders -- decoys clear it and live
-- in Props -- so ownerIndex is 1:1.
local ownerIndex: { [number]: Model } = {}
local uidByKart: { [Model]: number } = {}
local bodyByKart: { [Model]: BasePart } = {}
local tracked: { [Model]: true } = {}
local attrConns: { [Model]: RBXScriptConnection } = {}
local indexStarted = false

local function reindexOwner(kart: Model)
	local prev = uidByKart[kart]
	local raw = kart:GetAttribute("OwnerUserId")
	local cur = if typeof(raw) == "number" then raw else nil
	if prev == cur then return end
	if prev ~= nil and ownerIndex[prev] == kart then ownerIndex[prev] = nil end
	uidByKart[kart] = cur
	if cur ~= nil then ownerIndex[cur] = kart end
end

local function indexKart(kart: Model)
	if tracked[kart] then return end
	tracked[kart] = true
	-- OwnerUserId can replicate after the Model (client) or change mid-match, so track it live.
	attrConns[kart] = kart:GetAttributeChangedSignal("OwnerUserId"):Connect(function()
		reindexOwner(kart)
	end)
	reindexOwner(kart)
end

local function unindexKart(kart: Model)
	tracked[kart] = nil
	bodyByKart[kart] = nil
	local c = attrConns[kart]
	if c then c:Disconnect(); attrConns[kart] = nil end
	local uid = uidByKart[kart]
	uidByKart[kart] = nil
	if uid ~= nil and ownerIndex[uid] == kart then ownerIndex[uid] = nil end
end

local function ensureIndex()
	if indexStarted then return end
	indexStarted = true
	-- Future adds/removes come through the observer (existing karts are task.spawned by it)...
	MatchScene.observeKarts(indexKart, unindexKart)
	-- ...but seed current karts synchronously too (indexKart is idempotent), so a query on the
	-- same frame the index starts already sees them instead of waiting a deferred frame.
	for _, kf in MatchScene.allKartFolders() do
		for _, m in kf:GetChildren() do
			if m:IsA("Model") then indexKart(m) end
		end
	end
end

function MatchScene.findByOwner(userId: number): Model?
	ensureIndex()
	local m = ownerIndex[userId]
	if m and m.Parent then return m end
	return nil
end

-- Cached "Body" BasePart of a kart (replaces the per-call FindFirstChild in Karts.getBody).
-- Only tracked (scene) karts are cached; an untracked model falls through to a direct lookup.
--
-- A THIN BOT KART HAS NO `Body`, and this returning nil for one made every bot in every match
-- untargetable by every offensive ability: `Karts.opponents` drops a kart with no body, so the
-- broad phase each ability runs through came back empty in a full race. The strip pass ships a bot
-- as its overlapProbe ALONE (Spawn's thin-replication pass) and the client grafts the bodywork
-- locally, so "no Body" is the normal state of a bot server-side, not a broken kart.
--
-- The probe IS the kart's part there: its assembly root, its PrimaryPart, what inst.rootPart points
-- at. But it is PARKED far outside every arena (the skeleton is moved out of the streaming regions),
-- and on a PLAYER kart the Body is never moved server-side either -- so this part answers "which
-- instance is this kart", never "where is it". Read position through Karts.getPos / KartRegistry.
--
-- The fallback is deliberately NOT cached: on a client the graft adds a real Body a moment later,
-- and a cached probe would outlive it.
function MatchScene.bodyOf(kart: Model?): BasePart?
	if not kart then return nil end
	local b = bodyByKart[kart]
	if b and b.Parent then return b end
	ensureIndex()
	local found = kart:FindFirstChild("Body")
	if found and found:IsA("BasePart") then
		if tracked[kart] then bodyByKart[kart] = found :: BasePart end
		return found :: BasePart
	end
	local primary = kart.PrimaryPart
	return if primary and primary.Parent then primary else nil
end

-- Watch every scene's Karts folder (present + future scenes / Karts subfolders), firing onAdded /
-- onRemoved for kart Models. Returns a disconnect fn. Client- and server-safe; handles the scene
-- subtree replicating in any order.
function MatchScene.observeKarts(onAdded: (Model) -> (), onRemoved: (Model) -> ()): () -> ()
	-- Per-instance connection groups (not one flat append-only list): when a scene is destroyed its
	-- group is disconnected and its key dropped, so a long-lived hub cycling many matches doesn't pile
	-- up dead connection objects + destroyed-instance keys (Roblox already auto-disconnects on
	-- Destroy; this is about not retaining the table entries).
	local watched: { [Instance]: { RBXScriptConnection } } = {}
	local rootConns: { RBXScriptConnection } = {}

	local function unwatch(inst: Instance)
		local group = watched[inst]
		if group then
			for _, c in group do
				c:Disconnect()
			end
			watched[inst] = nil
		end
	end

	-- Report the karts still in this folder as removed, then drop its group. Guarded on `watched`, so
	-- whichever teardown route arrives first does the work and the others are no-ops.
	local function retireKartFolder(kf: Instance)
		if not watched[kf] then
			return
		end
		for _, m in kf:GetChildren() do
			if m:IsA("Model") then
				onRemoved(m)
			end
		end
		unwatch(kf)
	end

	local function retireScene(scene: Instance)
		if not watched[scene] then
			return
		end
		local kf = scene:FindFirstChild("Karts")
		if kf then
			retireKartFolder(kf)
		end
		unwatch(scene)
	end

	local function watchKartFolder(kf: Instance)
		if watched[kf] then
			return
		end
		local group: { RBXScriptConnection } = {}
		watched[kf] = group
		-- The folder's OWN teardown signal. Re-finding it from the scene (which is what the root's
		-- ChildRemoved does) only works while it is still a child: a lookup that misses left the group
		-- keyed on a destroyed folder for the process's life, which is what retained them.
		table.insert(group, kf.Destroying:Once(function()
			retireKartFolder(kf)
		end))
		table.insert(group, kf.ChildAdded:Connect(function(c)
			if c:IsA("Model") then
				onAdded(c)
			end
		end))
		table.insert(group, kf.ChildRemoved:Connect(function(c)
			if c:IsA("Model") then
				onRemoved(c)
			end
		end))
		for _, m in kf:GetChildren() do
			if m:IsA("Model") then
				task.spawn(onAdded, m)
			end
		end
	end

	local function watchScene(scene: Instance)
		if watched[scene] then
			return
		end
		local group: { RBXScriptConnection } = {}
		watched[scene] = group
		table.insert(group, scene.Destroying:Once(function()
			retireScene(scene)
		end))
		table.insert(group, scene.ChildAdded:Connect(function(c)
			if c.Name == "Karts" then
				watchKartFolder(c)
			end
		end))
		local kf = scene:FindFirstChild("Karts")
		if kf then
			watchKartFolder(kf)
		end
	end

	local function watchRoot(root: Instance)
		if watched[root] then
			return
		end
		local group: { RBXScriptConnection } = {}
		watched[root] = group
		table.insert(group, root.ChildAdded:Connect(watchScene))
		table.insert(group, root.ChildRemoved:Connect(function(scene)
			-- Scene gone (destroyScene). Roblox fires the scene's removal HERE before its karts'
			-- own ChildRemoved, and we're about to disconnect that folder's listener -- so those
			-- per-kart events would never reach onRemoved and every consumer (owner index, contact
			-- octree, ...) would leak the destroyed karts. Report them now, THEN drop the groups.
			retireScene(scene)
		end))
		for _, scene in root:GetChildren() do
			watchScene(scene)
		end
	end

	local root = findRoot()
	if root then
		watchRoot(root)
	else
		table.insert(rootConns, workspace.ChildAdded:Connect(function(child)
			if child.Name == MATCHES_ROOT then
				watchRoot(child)
			end
		end))
	end

	return function()
		for _, group in watched do
			for _, c in group do
				c:Disconnect()
			end
		end
		table.clear(watched)
		for _, c in rootConns do
			c:Disconnect()
		end
		table.clear(rootConns)
	end
end

-- Tear a whole match scene down (karts + VFX + props in one shot). The Lobby scene is never removed.
function MatchScene.destroyScene(matchId: string?)
	local id = MatchScene.sceneId(matchId)
	if id == LOBBY_SCENE then
		return
	end
	local root = findRoot()
	local scene = root and root:FindFirstChild(id)
	if scene then
		scene:Destroy()
	end
end

-- Client: the VFX folder of the scene we're currently viewing (own match / spectated / Lobby), so
-- ability VFX land in the right scene. Never dumps at the Workspace root — falls back to the Lobby
-- scene's VFX (ensured at boot) so effects are always grouped.
function MatchScene.localVfxParent(): Instance
	if IS_SERVER then
		return MatchScene.subFolder(nil, "VFX") or looseParent()
	end
	local lp = Players.LocalPlayer
	local view = lp and lp:GetAttribute("ViewMatchId")
	local f = MatchScene.subFolder(if typeof(view) == "string" then view else nil, "VFX")
	return f or MatchScene.subFolder("", "VFX") or looseParent()
end

-- Client counterpart of localVfxParent for LONGER-LIVED gameplay props (traps, dropped items,
-- decoys, barriers) — the viewer scene's Props folder, so they group with the scene and are swept
-- by destroyScene rather than lingering in transient VFX.
function MatchScene.localPropsParent(): Instance
	if IS_SERVER then
		return MatchScene.subFolder(nil, "Props") or looseParent()
	end
	local lp = Players.LocalPlayer
	local view = lp and lp:GetAttribute("ViewMatchId")
	local f = MatchScene.subFolder(if typeof(view) == "string" then view else nil, "Props")
	return f or MatchScene.subFolder("", "Props") or looseParent()
end

-- The VFX folder of the scene a kart OWNER's effects belong to (resolved from the kart's MatchId).
-- Server- and client-safe; use for effects/props spawned with an owner context (not just the viewer).
function MatchScene.vfxFolderForOwner(ownerUserId: number): Instance
	local kart = MatchScene.findByOwner(ownerUserId)
	local matchId = kart and kart:GetAttribute("MatchId")
	local f = MatchScene.subFolder(if typeof(matchId) == "string" then matchId else nil, "VFX")
	return f or MatchScene.subFolder("", "VFX") or looseParent()
end

-- The Props folder for an owner's scene (for longer-lived gameplay props: traps, dropped items).
function MatchScene.propsFolderForOwner(ownerUserId: number): Instance
	local kart = MatchScene.findByOwner(ownerUserId)
	local matchId = kart and kart:GetAttribute("MatchId")
	local f = MatchScene.subFolder(if typeof(matchId) == "string" then matchId else nil, "Props")
	return f or MatchScene.subFolder("", "Props") or looseParent()
end

return MatchScene
