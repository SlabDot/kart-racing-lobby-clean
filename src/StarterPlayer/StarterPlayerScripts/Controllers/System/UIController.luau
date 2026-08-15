--@title: UIController
--[[@description:
	The one driver for the centralized UI (Scripts/UI): flattens the StarterGui Lobby/Training/
	Match/Spectate/Shared folders to PlayerGui at runtime, and maps the local player's zone
	(Scripts/PlayerState) to the lobby-chrome contexts so the chrome auto-hides while karting.
	Anything else (spectate, cutscenes) just calls `UI.setContext("<name>", true/false, "<owner>")`.
]]

local StarterGui = game:GetService("StarterGui")

local Scripts = script.Parent.Parent:WaitForChild("Shared")
local UI = require(Scripts:WaitForChild("UI"))
local PlayerState = require(Scripts:WaitForChild("PlayerState"))
local MenuManager = require(Scripts:WaitForChild("MenuManager"))
local Transitions = require(Scripts:WaitForChild("Transitions"))

local UIController = {}

-- SetCore throws until the CoreGui registers the callback, so retry off the Init thread.
local function disableResetButton()
	task.spawn(function()
		for _ = 1, 60 do
			if pcall(StarterGui.SetCore, StarterGui, "ResetButtonCallback", false) then
				return
			end
			task.wait(0.25)
		end
		warn("[UIController] could not disable the Esc-menu reset button")
	end)
end

function UIController:Init()
	-- UI.init() is called earlier from ClientInit (before the loader) so the flatten beats the
	-- controllers' WaitForChilds; this controller just drives the chrome.
	disableResetButton()
end

function UIController:Start()
	-- A MENU BELONGS TO THE ZONE IT WAS OPENED IN, and a race is not a place any of them may follow you
	-- into. Every path into a match ends in the same zone change however it started — a queue launching,
	-- an accepted 1v1, a party pulled in, an admin teleport — so this is the one place that has to close
	-- them, and nothing that opens a panel has to remember a thing.
	-- Training is on the list because it is a place panels legitimately open (the loadout, the garage
	-- via M); the observe below is what keeps the LOBBY's panels from riding in there, since that move is
	-- active-zone to active-zone and fires no exit at all.
	local Zone = Transitions.Zone
	Transitions.register("Menus", {
		zones = { Zone.Lobby, Zone.Queue, Zone.Garage, Zone.Training },
		exit = function()
			MenuManager.closeAll()
		end,
		audit = function()
			local open = MenuManager.openIds()
			return if #open > 0 then `menus still open: {table.concat(open, ", ")}` else nil
		end,
	})

	-- Only the three coarse states below gate any HUD, so a Lobby<->Queue<->Garage move can't change
	-- what's visible. Worth short-circuiting: Queue flips every time someone steps on or off a
	-- matchmaking pad, and UI.apply() walks the whole PlayerGui once per managed HUD.
	local wasLobby, wasTraining, wasMatch = nil, nil, nil
	PlayerState.observe(function()
		local lobby, training, match = PlayerState.isLobby(), PlayerState.isTraining(), PlayerState.isMatch()
		if lobby == wasLobby and training == wasTraining and match == wasMatch then
			return
		end
		wasLobby, wasTraining, wasMatch = lobby, training, match

		-- Leaving the lobby side (karting OR spectating) hides the lobby ScreenGui, which does NOT tell
		-- MenuManager its panel closed — it would stay flagged open (suppressing prompts) and still be
		-- there on the way back. Close first so the hide lands on an already-shut panel.
		-- EVERYTHING, not the "panel" group: a layered child (an item card, the gift picker, the garage's
		-- stats sheet) has no group of its own, and whether it went with the panel underneath came down to
		-- which key `entries` handed out first.
		if not lobby then
			MenuManager.closeAll()
		end
		UI.setContext("training", training, "UIController")
		UI.setContext("match", match, "UIController")
		-- Re-assert all HUD policies, so lobby chrome that was left disabled (e.g. toggled off in
		-- Studio while testing) snaps back on whenever we're in the lobby.
		UI.apply()
	end)
end

return UIController
