--@title: UI
--[[@description:
	Centralized client UI registry + control point (sits alongside ScreenManager for modal screens
	and MenuManager for toggleable menus). It owns three cross-cutting concerns so individual
	controllers don't each reinvent them:

	  * LAYOUT — StarterGui is organized into Lobby/Training/Match/Spectate/Shared folders for
	    clarity; at runtime UI flattens those folders up to PlayerGui so every name lookup works
	    regardless of editor nesting (legacy `playerGui:WaitForChild("RaceHUD")` and UI.get alike).
	  * LOOKUP — UI.get(name) / UI.wait(name, t): one folder-agnostic way to find any ScreenGui.
	  * CHROME — UI.setHidden(source, bool): reason-based hiding of the lobby chrome while karting /
	    spectating. Stays hidden while ANY source wants it; restores when they've all cleared.

	UI.init() is called once (by UIController). Groups below are the source of truth for which
	ScreenGui belongs to which context.
]]

local Players = game:GetService("Players")

local UI = {}

local player = Players.LocalPlayer

-- Source of truth: which ScreenGui belongs to which context (matches the StarterGui folders;
-- code-built ones like KartShowcase/MatchHud/TrainingHud are listed too so callers can reason
-- about them even though their controllers create them at runtime).
UI.Groups = {
	Shared = { "KartHUD", "AbilityHUD", "MobileHud", "KartDebugHUD", "AdminPanel" },
	Lobby = { "LobbyHUD", "LobbyInfoHud", "ShopUI", "KartUI", "Import1", "PlayerProfileUI", "KartShowcase" },
	Match = { "RaceHUD", "Scoreboard", "RaceResults", "CheckpointArrow", "LoadingScreen", "SelectorUI", "MatchHud" },
	Spectate = { "SpectateHUD" },
	Training = { "TrainingHud" },
}

local FOLDER_NAMES = { Lobby = true, Training = true, Match = true, Spectate = true, Shared = true }

-- Lobby chrome that hides while karting/spectating. RESTORE is toggled both ways; HIDE_ONLY is
-- only forced off (its own controllers decide when it comes back — panel open / profile hover).
local CHROME_RESTORE = { "LobbyHUD", "LobbyInfoHud", "ShopUI", "KartUI", "Import1" }
-- KartShowcase is intentionally NOT here: it's a full-screen showroom HUD that its own controller
-- opens via UI.setHidden("showcase", true) — force-hiding it would fight that.
local CHROME_HIDE_ONLY = { "PlayerProfileUI" }

local pg: Instance? = nil
local hideSources: { [string]: true } = {}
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

-- CHROME --------------------------------------------------------------------

local function applyChrome()
	local g = gui()
	if not g then
		return
	end
	local hide = next(hideSources) ~= nil
	for _, name in CHROME_RESTORE do
		local s = g:FindFirstChild(name, true)
		if s and s:IsA("ScreenGui") then
			s.Enabled = not hide
		end
	end
	if hide then
		for _, name in CHROME_HIDE_ONLY do
			local s = g:FindFirstChild(name, true)
			if s and s:IsA("ScreenGui") then
				s.Enabled = false
			end
		end
	end
end

function UI.setHidden(source: string, hidden: boolean)
	local had = hideSources[source] == true
	if hidden then
		hideSources[source] = true
	else
		hideSources[source] = nil
	end
	if had ~= hidden then
		applyChrome()
	end
end

function UI.isHidden(): boolean
	return next(hideSources) ~= nil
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
	applyChrome()
end

return UI
