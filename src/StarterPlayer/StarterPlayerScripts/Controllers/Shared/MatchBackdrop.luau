--@title: MatchBackdrop
--[[@description:
	ONE shared full-screen backdrop for the match-flow screens (map vote, kart/ability selection,
	loading) so they all read on the SAME background instead of each owning a different, differently
	styled one. A single IgnoreGuiInset ScreenGui (so it fills under the topbar, all the way to the
	top) at a DisplayOrder just below those screens but above the lobby UI. Refcounted: overlapping
	show/hide calls don't fight.

	It's a SCRIM, not an opaque fill: MatchViewController points the camera at the blurred sky (map
	vote) / the map's start grid (selection), and this dark tint just floats over that blurred world
	for text contrast. Lobby chrome is already hidden by its "lobby" UI context during a vote, so the
	scrim doesn't bleed it. Fully opaque here again = back to a flat black background.

	API: MatchBackdrop.show() / MatchBackdrop.hide() / MatchBackdrop.reset()
	     MatchBackdrop.DISPLAY_ORDER  -- screens sit ABOVE this
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Enums = require(ReplicatedStorage.Scripts.Enums)
local Network = require(ReplicatedStorage.Scripts.Network)

local MatchBackdrop = {}

local COLOR = Color3.fromRGB(13, 15, 22)
-- 0 = opaque black (old look); 1 = pure blur. A light tint keeps floating text readable over a
-- bright blurred sky without hiding the world behind it.
local SCRIM_TRANSPARENCY = 0.4
MatchBackdrop.DISPLAY_ORDER = 39 -- under the screens (raise their ScreenGui DisplayOrder above this), over lobby UI (0)

local gui: ScreenGui? = nil
local refs = 0

local function ensure(): ScreenGui
	if gui and gui.Parent then
		return gui
	end
	local pg = Players.LocalPlayer:WaitForChild("PlayerGui")
	local existing = pg:FindFirstChild("MatchBackdrop")
	if existing and existing:IsA("ScreenGui") then
		gui = existing
		return existing
	end
	local g = Instance.new("ScreenGui")
	g.Name = "MatchBackdrop"
	g.IgnoreGuiInset = true
	g.ResetOnSpawn = false
	g.DisplayOrder = MatchBackdrop.DISPLAY_ORDER
	g.Enabled = false
	local f = Instance.new("Frame")
	f.Name = "Fill"
	f.Size = UDim2.fromScale(1, 1)
	f.BackgroundColor3 = COLOR
	f.BackgroundTransparency = SCRIM_TRANSPARENCY
	f.BorderSizePixel = 0
	f.Parent = g
	g.Parent = pg
	gui = g
	return g
end

function MatchBackdrop.show()
	local g = ensure()
	refs += 1
	g.Enabled = true
end

function MatchBackdrop.hide()
	refs = math.max(0, refs - 1)
	if refs == 0 and gui then
		-- Defer the disable: a screen handing off to the next (vote → selection) drops the count to 0
		-- then back to 1 within a frame; deferring lets the incoming show() cancel it, so the lobby
		-- never flashes between the two screens.
		local g = gui
		task.defer(function()
			if refs == 0 and g then
				g.Enabled = false
			end
		end)
	end
end

-- Force-clear regardless of refcount (e.g. a context reset).
function MatchBackdrop.reset()
	refs = 0
	if gui then
		gui.Enabled = false
	end
end

-- The scrim belongs to the screens BEFORE the race. Any of them going down without its hide() -- a
-- ranked ban vote handed to a picker that never opened, a screen torn down by a zone change -- leaves
-- the count holding a dark tint over the track that nothing else knows how to release. Once the
-- countdown is up there is no pre-race screen left to own it, so the phase clears it outright.
Network.onClient("RoundPhase", function(payload)
	if type(payload) == "table"
		and (payload.phase == Enums.Phase.Countdown
			or payload.phase == Enums.Phase.Racing
			or payload.phase == Enums.Phase.PostRace) then
		MatchBackdrop.reset()
	end
end)

return MatchBackdrop
