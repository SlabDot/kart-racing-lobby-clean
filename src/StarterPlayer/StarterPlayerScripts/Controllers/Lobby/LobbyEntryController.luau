--@title: LobbyEntryController
--[[@description:
	The lobby's ENTER half. Every other owner tears down what IT holds on the way out (see
	docs/zones-and-transitions.md); this one states what a clean lobby looks like and asserts it on
	every ARRIVAL — entering the Lobby zone, and every respawn, which no zone change covers at all.

	It exists because an exit that never ran leaves nothing to notice it: a match that ended without a
	handoff, a controller unloaded mid-teardown, a claim leaked by a zone we were never told we left.
	Asserting the baseline on the way IN is what makes the lobby correct anyway, rather than correct
	only when every teardown before it behaved.
]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local CameraKit = Import("CameraKit")
local PlayerState = Import("PlayerState")
local Transitions = Import("Transitions")
local UI = Import("UI")
local Zones = Import("Scripts/Zones")

local LobbyEntryController = {}

local player = Players.LocalPlayer

-- Only when nothing has claimed it. A kart, the garage and a spectate view each own the camera on
-- purpose and handle their own respawns; taking it off them here would be this module causing the bug
-- it is here to prevent.
local function handBackCamera()
	if not CameraKit.isOwned() then
		CameraKit.release()
	end
end

local function assertLobby()
	-- A match-scoped claim outlives its controller when a match ends without a clean handoff, and a
	-- leaked one both pins the camera and silences CameraKit's watchdog. MatchSpectateController retires
	-- the scope on the way OUT of a match-side zone; doing it again on the way IN costs nothing and
	-- covers the arrivals that never ran that exit at all.
	CameraKit.retireScope(CameraKit.Scope.Match)
	handBackCamera()
	UI.apply() -- re-resolve every managed screen against the contexts that are actually live
end

function LobbyEntryController:Init() end

function LobbyEntryController:Start()
	-- Fires on registration too when the lobby is already the live zone (Transitions adopts it), so the
	-- baseline is asserted once at boot as well as on every later arrival.
	Transitions.register("LobbyEntry", {
		zones = { Transitions.Zone.Lobby },
		enter = assertLobby,
	})

	-- A respawn is an arrival the zone system cannot see: same zone, same character model name, brand
	-- new Humanoid — and a camera still pointed at the old one shows the player nothing at all.
	-- CameraKit's watchdog would catch that about a second later; this makes it the same frame.
	player.CharacterAdded:Connect(function()
		if Zones.isLobbySide(PlayerState.get()) then
			assertLobby()
		else
			handBackCamera()
		end
	end)
end

return LobbyEntryController
