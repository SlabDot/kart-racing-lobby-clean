--!strict
--@title: MatchScene
--[[@description:
	Single source of truth for the per-match runtime "scenes" in the Workspace. Each matchmaking
	instance owns one scene folder holding its live instances, so a match's stuff is physically
	grouped — trivial to find, clear (destroy the scene) and spectate:

		Workspace.Matches
		  ├─ Lobby   { Karts, VFX, SFX, Props }   -- free-roam (MatchId "") : lobby + training
		  ├─ M1      { Karts, VFX, SFX, Props }   -- one per active match (matchId = scene id)
		  └─ SIM1    { ... }                       -- debug/sim layers

	Nothing else should hardcode Workspace.Karts: ask MatchScene. The kart Model still carries its
	MatchId attribute (the layer primitive in MatchLayer); the scene is just where it physically
	lives. Server creates scenes authoritatively (they replicate); clients observe/find them.
]]

local RunService = game:GetService("RunService")
local Players = game:GetService("Players")

local MatchScene = {}

local MATCHES_ROOT = "Matches"
local LOBBY_SCENE = "Lobby"
local SUBFOLDERS = { "Karts", "VFX", "SFX", "Props" }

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

-- A scene subfolder ("Karts" / "VFX" / "SFX" / "Props"). Server create-or-get; client find.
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

function MatchScene.findByOwner(userId: number): Model?
	for _, kf in MatchScene.allKartFolders() do
		for _, m in kf:GetChildren() do
			if m:IsA("Model") and m:GetAttribute("OwnerUserId") == userId then
				return m
			end
		end
	end
	return nil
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

	local function watchKartFolder(kf: Instance)
		if watched[kf] then
			return
		end
		local group: { RBXScriptConnection } = {}
		watched[kf] = group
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
			-- Scene gone (destroyScene): drop its + its Karts folder's groups so they don't accumulate.
			local kf = scene:FindFirstChild("Karts")
			if kf then
				unwatch(kf)
			end
			unwatch(scene)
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
		return MatchScene.subFolder(nil, "VFX") or workspace
	end
	local lp = Players.LocalPlayer
	local view = lp and lp:GetAttribute("ViewMatchId")
	local f = MatchScene.subFolder(if typeof(view) == "string" then view else nil, "VFX")
	return f or MatchScene.subFolder("", "VFX") or workspace
end

-- The VFX folder of the scene a kart OWNER's effects belong to (resolved from the kart's MatchId).
-- Server- and client-safe; use for effects/props spawned with an owner context (not just the viewer).
function MatchScene.vfxFolderForOwner(ownerUserId: number): Instance
	local kart = MatchScene.findByOwner(ownerUserId)
	local matchId = kart and kart:GetAttribute("MatchId")
	local f = MatchScene.subFolder(if typeof(matchId) == "string" then matchId else nil, "VFX")
	return f or MatchScene.subFolder("", "VFX") or workspace
end

-- The Props folder for an owner's scene (for longer-lived gameplay props: traps, dropped items).
function MatchScene.propsFolderForOwner(ownerUserId: number): Instance
	local kart = MatchScene.findByOwner(ownerUserId)
	local matchId = kart and kart:GetAttribute("MatchId")
	local f = MatchScene.subFolder(if typeof(matchId) == "string" then matchId else nil, "Props")
	return f or MatchScene.subFolder("", "Props") or workspace
end

return MatchScene
