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

	Client-only helper: no Init/Start, required on demand. ]]

local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))

local WorldPanelInput = {}

-- MenuManager has no change signal, so this is polled — the same way InteractionController derives
-- its own suppression. Cheap (one table scan) and only acts on an edge.
local POLL = 0.15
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

local function start()
	if started then
		return
	end
	started = true
	task.spawn(function()
		while true do
			task.wait(POLL)
			local open = MenuManager.groupOpen(GROUP)
			if open ~= suppressed then
				suppressed = open
				applySuppression()
				if suppressed then
					for _, entry in entries do
						if entry.reset then
							task.spawn(entry.reset)
						end
					end
				end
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
