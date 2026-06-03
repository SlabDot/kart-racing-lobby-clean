--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: RuntimeToggles
--[[
	Runtime-mutable diagnostic toggles for the kart system. Unlike Debug.luau
	(which is a frozen profile loaded at attach time), these can be flipped
	mid-game via keybinds without rejoining.

	Exposed state:
	  FreezeClient            true while the local kart is frozen
	  FreezeFramesRemaining   how many render frames until auto-unfreeze
	  FreezeDurationFrames    how many frames a F2 press freezes for

	Public functions:
	  RuntimeToggles.beginFreeze()  start a timed freeze
	  RuntimeToggles.tickFreeze()   call each render frame to decrement and auto-unfreeze

	F2 triggers beginFreeze. tickFreeze runs at the start of OwnKartView's
	render bind. When it auto-unfreezes, it logs a summary of what happened
	during the freeze window.
]]

local RuntimeToggles = {
	FreezeClient = false,
	FreezeFramesRemaining = 0,
	FreezeDurationFrames = 30,    -- ~0.5s at 60fps; bump for longer freezes
}

-- Captured at freeze start so we can compare what changed during the window.
local freezeStartTime = 0
local freezeStartPos: Vector3? = nil
local freezeStartBodyPos: Vector3? = nil
local freezeStartStatePos: Vector3? = nil
local frameCounter = 0

function RuntimeToggles.beginFreeze(startPos: Vector3?, bodyPos: Vector3?, statePos: Vector3?)
	RuntimeToggles.FreezeClient = true
	RuntimeToggles.FreezeFramesRemaining = RuntimeToggles.FreezeDurationFrames
	freezeStartTime = os.clock()
	freezeStartPos = startPos
	freezeStartBodyPos = bodyPos
	freezeStartStatePos = statePos
	frameCounter = 0
	warn(string.format(
		"[FreezeBegin] duration=%d frames | startPos=%s bodyPos=%s statePos=%s",
		RuntimeToggles.FreezeDurationFrames,
		startPos and string.format("(%.1f,%.1f,%.1f)", startPos.X, startPos.Y, startPos.Z) or "nil",
		bodyPos and string.format("(%.1f,%.1f,%.1f)", bodyPos.X, bodyPos.Y, bodyPos.Z) or "nil",
		statePos and string.format("(%.1f,%.1f,%.1f)", statePos.X, statePos.Y, statePos.Z) or "nil"))
end

-- Call every render frame from OwnKartView. Logs per-frame deltas and
-- auto-unfreezes when the counter hits zero.
function RuntimeToggles.tickFreeze(currentBodyPos: Vector3?, currentStatePos: Vector3?, currentSnapPos: Vector3?)
	if not RuntimeToggles.FreezeClient then return end
	frameCounter = frameCounter + 1

	-- First tick of the freeze: capture the starting positions if the
	-- beginFreeze caller didn't have them yet (F2 fires from InputGather
	-- which doesn't have access to render-time state).
	if frameCounter == 1 then
		if not freezeStartBodyPos then freezeStartBodyPos = currentBodyPos end
		if not freezeStartStatePos then freezeStartStatePos = currentStatePos end
	end

	local startBody = freezeStartBodyPos
	local startState = freezeStartStatePos
	local bodyDelta = if (startBody and currentBodyPos) then (currentBodyPos - startBody).Magnitude else 0
	local stateDelta = if (startState and currentStatePos) then (currentStatePos - startState).Magnitude else 0
	local snapDelta = if (startBody and currentSnapPos) then (currentSnapPos - startBody).Magnitude else 0

	warn(string.format(
		"[FreezeFrame %2d] body=%s bodyDrift=%.2f state=%s stateDrift=%.2f snapDrift=%.2f",
		frameCounter,
		currentBodyPos and string.format("(%.1f,%.1f,%.1f)", currentBodyPos.X, currentBodyPos.Y, currentBodyPos.Z) or "nil",
		bodyDelta,
		currentStatePos and string.format("(%.1f,%.1f,%.1f)", currentStatePos.X, currentStatePos.Y, currentStatePos.Z) or "nil",
		stateDelta,
		snapDelta))

	RuntimeToggles.FreezeFramesRemaining = RuntimeToggles.FreezeFramesRemaining - 1
	if RuntimeToggles.FreezeFramesRemaining <= 0 then
		RuntimeToggles.FreezeClient = false
		local elapsed = os.clock() - freezeStartTime
		warn(string.format(
			"[FreezeEnd] frames=%d elapsed=%.3fs totalBodyDrift=%.2f totalStateDrift=%.2f — auto-unfreeze",
			frameCounter, elapsed, bodyDelta, stateDelta))
	end
end

return RuntimeToggles
