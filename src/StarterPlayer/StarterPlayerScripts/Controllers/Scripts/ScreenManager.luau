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

local TweenService = game:GetService("TweenService")
local Players = game:GetService("Players")

local REVEAL = 0.2 -- seconds to fade the cover back out (the visible part of the transition)
local COVER = Color3.fromRGB(8, 9, 13) -- matches the dark selector/loading backdrops

local ScreenManager = {}

local screens: { [string]: (visible: boolean) -> () } = {}
local currentId: string? = nil
local overlay: Frame? = nil
local transitioning = false
local queued: string? = nil
local hasQueued = false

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

function ScreenManager.register(id: string, setVisible: (visible: boolean) -> ())
	screens[id] = setVisible
	setVisible(false) -- managed screens start hidden
end

local function applyActive(id: string?)
	for sid, setVisible in screens do
		setVisible(sid == id)
	end
	currentId = id
end

local function runTransition(target: string?)
	transitioning = true
	local ov = ensureOverlay()
	if ov then
		ov.BackgroundTransparency = 0 -- INSTANT cover: hides a spawning character/world immediately
		applyActive(target) -- swap behind the opaque cover
		task.wait() -- let the new screen render a frame before revealing
		TweenService:Create(ov, TweenInfo.new(REVEAL, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { BackgroundTransparency = 1 }):Play()
		task.wait(REVEAL)
	else
		applyActive(target) -- no overlay (no PlayerGui yet): plain swap
	end
	transitioning = false
	if hasQueued then
		local nextTarget = queued
		hasQueued, queued = false, nil
		if nextTarget ~= currentId then
			task.spawn(runTransition, nextTarget)
		end
	end
end

-- Make `id` the single active screen (nil = none). Crossfades from whatever's current.
function ScreenManager.show(id: string?)
	if transitioning then
		queued, hasQueued = id, true
		return
	end
	if id == currentId then
		return
	end
	task.spawn(runTransition, id)
end

function ScreenManager.hide()
	ScreenManager.show(nil)
end

-- Bow out only if `id` is the active (or queued) screen — so a screen clearing itself can't
-- clobber a newer screen that already took over.
function ScreenManager.requestHide(id: string)
	if currentId == id or (hasQueued and queued == id) then
		ScreenManager.show(nil)
	end
end

function ScreenManager.getCurrent(): string?
	return currentId
end

return ScreenManager
