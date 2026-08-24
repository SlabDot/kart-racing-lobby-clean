--!strict
--@title: WorldPanelInput
--[[@description:
	Makes world-surface panels (the leaderboard board, the ability stand) inert while a lobby menu is
	open. A world panel takes input through a raycast at its part, so dropping CanQuery kills its hover
	AND its presses in one property — no per-button gating, and nothing to keep in step as panels grow
	buttons.

	Callers pass a `reset` because hiding input is not the same as ending a hover: Roblox does not fire
	MouseLeave for a button that stops being hittable, so whatever was hovered at that moment would
	keep its hover pose forever. `reset` puts that panel's motion back.

	The same raycast is also why YOUR OWN CHARACTER is made non-queryable here once a panel exists:
	standing in front of a board, your torso is simply nearer the camera than the surface and takes the
	press. Mouse.Target ignores the local character; this hit test does not. Client-local (CanQuery set
	on the client does not replicate), and only the local rig — everyone else stays clickable.

	Client-only helper: no Init/Start, required on demand. ]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))

local WorldPanelInput = {}

local GROUP = "panel"

type Entry = { part: BasePart, reset: (() -> ())? }

local entries: { Entry } = {}
local suppressed = false
local started = false

local function applySuppression()
	for i = #entries, 1, -1 do
		local entry = entries[i]
		-- Streamed-out parts are dropped here rather than needing every caller to unregister.
		if not entry.part:IsDescendantOf(Workspace) then
			table.remove(entries, i)
		else
			entry.part.CanQuery = not suppressed
		end
	end
end

local player = Players.LocalPlayer
local characterConn: RBXScriptConnection? = nil
local partsConn: RBXScriptConnection? = nil

local function clearCharacter(character: Model)
	for _, d in character:GetDescendants() do
		if d:IsA("BasePart") then
			d.CanQuery = false
		end
	end
end

-- Accessories and limbs land after CharacterAdded, so the pass is repeated as parts arrive rather
-- than run once — a hat is as good a click-blocker as a torso.
local function ownCharacter()
	if characterConn then
		return
	end
	local function bind(character: Model)
		clearCharacter(character)
		-- Retired on the next body: a respawn that REPLACES the character rather than destroying it
		-- leaves the old one's signal connected, and every respawn would add another.
		if partsConn then
			partsConn:Disconnect()
		end
		partsConn = character.DescendantAdded:Connect(function(d)
			if d:IsA("BasePart") then
				d.CanQuery = false
			end
		end)
	end
	characterConn = player.CharacterAdded:Connect(bind)
	if player.Character then
		bind(player.Character)
	end
end

local function start()
	if started then
		return
	end
	started = true
	ownCharacter()
	-- Driven by MenuManager rather than polled. The old comment here claimed the manager had no change
	-- signal; MenuManager.observe has always been there, so this asked "is a menu open?" every 150ms for
	-- the whole session AND still let world panels eat input for up to that long after one opened.
	MenuManager.observe(function()
		local open = MenuManager.groupOpen(GROUP)
		if open == suppressed then
			return
		end
		suppressed = open
		applySuppression()
		if not suppressed then
			return
		end
		for _, entry in entries do
			if entry.reset then
				task.spawn(entry.reset)
			end
		end
	end)
end

-- `part` is the surface the panel's SurfaceGui sits on. Registering takes ownership of its CanQuery.
function WorldPanelInput.register(part: BasePart, reset: (() -> ())?)
	for _, entry in entries do
		if entry.part == part then
			return -- a streaming re-bind, not a second panel
		end
	end
	table.insert(entries, { part = part, reset = reset })
	part.CanQuery = not suppressed
	start()
end

-- For press handlers, which can still be mid-gesture when a menu opens.
function WorldPanelInput.blocked(): boolean
	return MenuManager.groupOpen(GROUP)
end

return WorldPanelInput
