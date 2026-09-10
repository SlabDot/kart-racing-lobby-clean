--!nonstrict
--@title: HubButtonController
--[[@description:
	LobbyHUD.Hub -- the way off a reserved server. Its party keeps it as their lobby once the match is
	over (MatchHost), so this button is the only thing that takes anyone back to a public instance of
	this place. Hidden on a hub, which already IS that place.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))

local player = Players.LocalPlayer

-- The party still landing for the match this server was reserved for (MatchService stamps it): the
-- server refuses the trip for the whole of that window, so the button waits it out.
local PENDING_ATTR = "HostedMatchPending"

local HubButtonController = {}

-- A refusal is silent, so a press that bought no teleport has to expire or the button never returns.
local PRESS_HOLD = 5

local frame: GuiObject? = nil
local travelling = false

-- Re-asked on every UI pass (UI.own): LobbyHUD survives the matchmaking whitelist, so this button is
-- one of the few that a context can leave behind.
local function wanted(): boolean
	if travelling or workspace:GetAttribute(PENDING_ATTR) == true then
		return false
	end
	return MatchmakingConfig.IsMatchServer() and not UI.exclusiveActive()
end

local function apply()
	if frame then
		frame.Visible = wanted()
	end
end

function HubButtonController:Init()
	player:WaitForChild("PlayerGui")
	local hud = UI.wait("LobbyHUD", 10)
	-- Typed, not assumed: a name search can hand back a same-named UIGradient, which leaves the button
	-- both stuck visible and dead.
	local found = hud and hud:FindFirstChild("Hub", true)
	frame = (if found and found:IsA("GuiObject") then found else nil) :: GuiObject?
	if not frame then
		warn("[HubButton] LobbyHUD.Hub missing — a reserved server has no way back to a public lobby")
		return
	end
	UI.own(frame, wanted)
	apply() -- authored Visible; on a hub it would otherwise show for as long as Start takes to arrive
end

function HubButtonController:Start()
	if not frame then
		return
	end
	UI.onChanged(apply)
	workspace:GetAttributeChangedSignal(PENDING_ATTR):Connect(apply)

	-- Both shapes, like the PLAY button beside it: the art authors Hub AS the button, an older wrapper
	-- put the hit target in a `Main` child.
	local button = (if frame:IsA("GuiButton") then frame else frame:FindFirstChild("Main")) :: GuiButton?
	if not button then
		warn("[HubButton] LobbyHUD.Hub has no button — it will do nothing")
		return
	end
	UIAnim.bindButton(button)
	button.Activated:Connect(function()
		if travelling or not MatchmakingConfig.IsMatchServer() then
			return
		end
		-- No toast: the server marks them pending and TeleportScreen raises the same cover every other
		-- trip out of a server uses.
		travelling = true
		apply()
		Network:FireServer("HubReturnRequest")
		task.delay(PRESS_HOLD, function()
			travelling = false
			apply()
		end)
	end)
end

return HubButtonController
