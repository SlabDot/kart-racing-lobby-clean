--@title: ScreenManager
--[[@description:
	Central controller for full-screen "modal" screens (loading, vote, selection). Only one is
	active at a time; ScreenManager owns the handoff between them so going modal->modal is a
	smooth dark wipe crossfade instead of a hard Enabled cut (the "loading -> map" jump).

	A screen registers an id + a setVisible(visible) callback (it owns its own GUI). show(id)
	makes that the single active screen, transitioning from the current one; show(nil)/hide()
	clears to nothing (e.g. for racing). Transitions are serialized — a request mid-wipe is
	queued — so rapid phase changes can't overlap. A small screen state machine.
]]

local Players = game:GetService("Players")

local spr = require(script.Parent:WaitForChild("spr"))
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local COVER = Color3.fromRGB(8, 9, 13) -- matches the dark selector/loading backdrops
-- The cover fades out on a spring (damping ~1 = no overshoot, just a smooth accelerating reveal).
local REVEAL_DAMPING = 1
local REVEAL_FREQ = 6.5
local REVEAL_TIMEOUT = 1 -- safety cap so a wedged spring can't strand a transition

local ScreenManager = {}

-- A screen registers a setVisible callback and, optionally, its root GuiObject so we can pop its
-- content in as the cover clears (the crossfade + a little scale settle instead of a flat swap).
local screens: { [string]: (visible: boolean) -> () } = {}
local roots: { [string]: GuiObject } = {}
local currentId: string? = nil
local overlay: Frame? = nil
local transitioning = false
local queued: string? = nil
local hasQueued = false
-- The screen we are on our way TO. `currentId` only moves behind the cover, a wipe after show() was
-- called, and a caller that opens and closes inside that window asks getCurrent(), is told its own
-- screen is not up, and skips the teardown -- leaving the screen stranded once the wipe lands.
local pendingId: string? = nil
local hasPending = false

local function ensureOverlay(): Frame?
	if overlay then return overlay end
	local pg = Players.LocalPlayer and Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if not pg then return nil end
	local gui = Instance.new("ScreenGui")
	gui.Name = "ScreenTransition"
	gui.IgnoreGuiInset = true
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 5000 -- above every modal
	gui.Parent = pg
	local f = Instance.new("Frame")
	f.Size = UDim2.fromScale(1, 1)
	f.BackgroundColor3 = COVER
	f.BackgroundTransparency = 1 -- invisible except mid-wipe
	f.BorderSizePixel = 0
	f.Active = false
	f.Parent = gui
	overlay = f
	return f
end

function ScreenManager.register(id: string, setVisible: (visible: boolean) -> (), root: GuiObject?)
	screens[id] = setVisible
	if root then
		roots[id] = root
	end
	setVisible(false) -- managed screens start hidden
end

local function applyActive(id: string?)
	for sid, setVisible in screens do
		setVisible(sid == id)
	end
	currentId = id
	-- Pop the newly-active screen's content in as the cover clears, so it settles into place
	-- instead of hard-cutting on.
	local root = id and roots[id]
	if root then
		UIAnim.punch(root, 1.03)
	end
end

-- SOFT cover: eased in instead of snapped. The instant cover exists to hide a spawning character or
-- world (loading -> race) where a single frame of the real scene would be worse than a hard cut. Two
-- match-flow SCREENS handing over (vote -> selection) have no such problem: both float over the same
-- MatchBackdrop, so slamming to full black between them is a flash with nothing behind it to justify
-- the cost -- bright celebration, black, bright picker.
local SOFT_COVER_IN = 0.12

local function runTransition(target: string?, soft: boolean?)
	transitioning = true
	pendingId, hasPending = target, true
	local ov = ensureOverlay()
	-- A soft HIDE (target = nil) reveals a world that is already on screen behind the scrim, so there
	-- is nothing for a cover to mask -- dipping to black and back is a blink with no purpose, and it
	-- was the flash at the end of ability selection. Cover only when there is something to hide.
	if soft and target == nil then
		applyActive(nil)
		ov = nil
	end
	if ov then
		spr.stop(ov, "BackgroundTransparency")
		if soft then
			-- Ease to opaque, then swap underneath it. Waited out rather than sprung so the swap is
			-- guaranteed to happen while the cover is actually covering.
			local t0 = os.clock()
			while os.clock() - t0 < SOFT_COVER_IN do
				ov.BackgroundTransparency = 1 - (os.clock() - t0) / SOFT_COVER_IN
				task.wait()
			end
		end
		ov.BackgroundTransparency = 0
		applyActive(target) -- swap behind the opaque cover
		task.wait() -- let the new screen render a frame before revealing
		local revealed = false
		spr.completed(ov, function()
			revealed = true
		end)
		spr.target(ov, REVEAL_DAMPING, REVEAL_FREQ, { BackgroundTransparency = 1 })
		local t0 = os.clock()
		while not revealed and os.clock() - t0 < REVEAL_TIMEOUT do
			task.wait()
		end
	else
		applyActive(target) -- no overlay (no PlayerGui yet): plain swap
	end
	transitioning = false
	pendingId, hasPending = nil, false
	if hasQueued then
		local nextTarget = queued
		hasQueued, queued = false, nil
		if nextTarget ~= currentId then
			task.spawn(runTransition, nextTarget)
		end
	end
end

-- Make `id` the single active screen (nil = none). Crossfades from whatever's current.
-- `soft` eases the cover in rather than snapping to black; use it when handing between two screens
-- that already share a background, and leave it off when a world/character is being hidden.
function ScreenManager.show(id: string?, soft: boolean?)
	if transitioning then
		queued, hasQueued = id, true
		return
	end
	if id == currentId then
		return
	end
	task.spawn(runTransition, id, soft)
end

function ScreenManager.hide(soft: boolean?)
	ScreenManager.show(nil, soft)
end

-- Bow out only if `id` is the screen we are on (or headed for) — so a screen clearing itself can't
-- clobber a newer screen that already took over.
function ScreenManager.requestHide(id: string, soft: boolean?)
	if ScreenManager.isActive(id) then
		ScreenManager.show(nil, soft)
	end
end

function ScreenManager.getCurrent(): string?
	return currentId
end

-- What the screen WILL be once everything in flight lands: the answer anything asking "is my screen
-- up?" wants. getCurrent() is the raw state and lies for the length of a wipe (see pendingId).
function ScreenManager.intended(): string?
	if hasQueued then
		return queued
	end
	return if hasPending then pendingId else currentId
end

function ScreenManager.isActive(id: string): boolean
	return ScreenManager.intended() == id
end

return ScreenManager
