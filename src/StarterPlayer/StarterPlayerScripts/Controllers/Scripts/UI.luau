--@title: UI
--[[@description:
	Centralized client UI control point (sits alongside ScreenManager for modal screens and
	MenuManager for toggleable menus). Three concerns, so controllers don't reinvent them:

	  * LAYOUT  — StarterGui is organized into Lobby/Training/Match/Spectate/Shared folders; at
	    runtime these are flattened up to PlayerGui so every name lookup works regardless of nesting.
	  * LOOKUP  — UI.get(name) / UI.wait(name, t): one folder-agnostic way to find any ScreenGui.
	  * VISIBILITY — one declarative registry (UI.Huds) maps each managed ScreenGui to a POLICY; the
	    active CONTEXT set (training / match / spectate / showcase / …) drives show/hide. Controllers
	    flip a context with UI.setContext(name, on); the registry does the rest.

	ADD A NEW UI — pick ONE of:
	  * Authored lobby HUD that should hide while karting → add a line to UI.Huds below.
	  * Code-built / dynamic HUD → call UI.register("MyHud", policy) from its controller's Init.
	Policies:
	  "lobby"            visible only in the idle lobby; hides when ANY context is active (chrome).
	  { keep = {ctx} }   visible in the lobby AND these contexts; hidden in any other.
	  { show = {ctx} }   hidden by default; visible ONLY while one of these contexts is active.
	  "manual"           only force-HIDDEN when a context starts; its own controller decides return.
	See docs/ui-system.md.
]]

local Players = game:GetService("Players")

local UI = {}

local player = Players.LocalPlayer

-- Managed ScreenGuis -> visibility policy (see header). The single place to reason about chrome.
UI.Huds = {
	-- Idle-lobby chrome: present only when nothing else is going on.
	LobbyHUD = "lobby",
	LobbyInfoHud = "lobby",
	ShopUI = "lobby",
	KartUI = "lobby",
	Import1 = "lobby",
	PlayMenu = "lobby", -- the PLAY dock + party strip
	MatchmakeSearch = "lobby", -- the "Searching for players" banner
	-- The Exit-Training toggle survives the training context but hides everywhere else.
	TrainingButton = { keep = { training = true } },
	-- Self-managed popup: only force-hidden when a context starts; its controller reopens it.
	-- (KartShowcase is intentionally absent — its own controller fully owns it via setContext.)
	PlayerProfileUI = "manual",
}

local FOLDER_NAMES = { Lobby = true, Training = true, Match = true, Spectate = true, Shared = true }

local pg: Instance? = nil
local activeContexts: { [string]: boolean } = {}
local initialized = false

local function gui(): Instance?
	pg = pg or player:FindFirstChild("PlayerGui")
	return pg
end

-- LOOKUP --------------------------------------------------------------------

function UI.get(name: string): Instance?
	local g = gui()
	return g and g:FindFirstChild(name, true)
end

function UI.wait(name: string, timeout: number?): Instance?
	local g = pg or player:WaitForChild("PlayerGui")
	pg = g
	local found = g:FindFirstChild(name, true)
	if found then
		return found
	end
	local deadline = os.clock() + (timeout or 10)
	while os.clock() < deadline do
		g.DescendantAdded:Wait()
		found = g:FindFirstChild(name, true)
		if found then
			return found
		end
	end
	return nil
end

-- VISIBILITY ----------------------------------------------------------------

local function anyActive(): boolean
	return next(activeContexts) ~= nil
end

-- Resolve a single HUD's Enabled from its policy + the active contexts. `manual` HUDs are only
-- ever forced off (returns nil = "leave Enabled alone" when no context is active).
local function visibleUnder(policy: any): boolean?
	if policy == "lobby" then
		return not anyActive()
	elseif policy == "manual" then
		return if anyActive() then false else nil
	elseif type(policy) == "table" then
		if policy.keep then
			for ctx in activeContexts do
				if not policy.keep[ctx] then
					return false
				end
			end
			return true
		elseif policy.show then
			for ctx in policy.show do
				if activeContexts[ctx] then
					return true
				end
			end
			return false
		end
	end
	return nil
end

local function applyHuds()
	local g = gui()
	if not g then
		return
	end
	for name, policy in UI.Huds do
		local s = g:FindFirstChild(name, true)
		if s and s:IsA("ScreenGui") then
			local enabled = visibleUnder(policy)
			if enabled ~= nil then
				s.Enabled = enabled
			end
		end
	end
end

-- Mark a context active/inactive (training / match / spectate / showcase / …) and re-apply.
function UI.setContext(context: string, active: boolean)
	local was = activeContexts[context] == true
	activeContexts[context] = active or nil
	if was ~= active then
		applyHuds()
	end
end

-- Register (or replace) a HUD's policy at runtime, then apply it immediately.
function UI.register(name: string, policy: any)
	UI.Huds[name] = policy
	applyHuds()
end

function UI.isLobby(): boolean
	return not anyActive()
end

-- LAYOUT (flatten) ----------------------------------------------------------

local function hoist(child: Instance)
	local g = gui()
	if g and child:IsA("ScreenGui") then
		child.Parent = g
	end
end

local function watchFolder(node: Instance)
	if node:IsA("Folder") and FOLDER_NAMES[node.Name] then
		for _, child in node:GetChildren() do
			hoist(child)
		end
		node.ChildAdded:Connect(hoist) -- ResetOnSpawn re-copies land back in the folder
	end
end

-- Called ONCE from ClientInit, BEFORE ModuleLoader.Start — so the watcher is connected and the
-- existing ScreenGuis are hoisted before any controller's Init does playerGui:WaitForChild.
-- Idempotent (a stray second call is a no-op).
function UI.init()
	if initialized then
		return
	end
	initialized = true
	local g = player:WaitForChild("PlayerGui")
	pg = g
	for _, node in g:GetChildren() do
		watchFolder(node)
	end
	g.ChildAdded:Connect(watchFolder)
	applyHuds()
end

return UI
