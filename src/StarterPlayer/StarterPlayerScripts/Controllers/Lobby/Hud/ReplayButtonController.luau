--!nonstrict
--@title: ReplayButtonController
--[[@description:
	LobbyHUD.Replay -- the win screen's rematch offer, made again in the lobby. RematchService opens a
	lobby window for the roster of a match nobody replayed, so a party standing in the hub together can
	go again without walking back through the queue. Reads "Replay (1/2)"; the match relaunches once
	everyone still there has pressed it.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))

local ReplayButtonController = {}

local player = Players.LocalPlayer

local ACCEPT_FLASH = Color3.fromRGB(255, 214, 110)

local frame: GuiObject? = nil
local session = { active = false, count = 0, total = 0, mine = false }

-- A rematch is "these people, again", so a window everyone else has left has nothing in it: the
-- button goes rather than offering a press that can only fall through.
local function wanted(): boolean
	return session.active and session.total > 1 and not UI.exclusiveActive()
end

local function apply()
	if not frame then
		return
	end
	frame.Visible = wanted()
	ShadowText.set(frame, ("Replay (%d/%d)"):format(session.count, session.total))
end

local function onStatus(payload: any)
	if type(payload) ~= "table" or not payload.lobby then
		return
	end
	local was = session.count
	session.active = payload.active == true
	session.count = tonumber(payload.count) or 0
	session.total = tonumber(payload.total) or 0
	session.mine = payload.mine == true
	local shown = frame and frame.Visible
	apply()
	if session.active and session.count > was and shown then
		UIAnim.flash(frame, ACCEPT_FLASH)
		UiSound.play(UiSound.TICK, 0.35, 1.25)
	end
end

function ReplayButtonController:Init()
	player:WaitForChild("PlayerGui")
	local hud = UI.wait("LobbyHUD", 10)
	-- Typed: a name search can hand back the same-named UIGradient beside it, which leaves the button
	-- both stuck visible and dead.
	local found = hud and hud:FindFirstChild("Replay", true)
	frame = (if found and found:IsA("GuiObject") then found else nil) :: GuiObject?
	if not frame then
		warn("[ReplayButton] LobbyHUD.Replay missing — a finished party has no way to go again")
		return
	end
	UI.own(frame, wanted)
	apply()
end

function ReplayButtonController:Start()
	if not frame then
		return
	end
	UI.onChanged(apply)
	Network.onClient("RematchStatus", onStatus)

	local button = (if frame:IsA("GuiButton") then frame else frame:FindFirstChild("Main")) :: GuiButton?
	if not button then
		warn("[ReplayButton] LobbyHUD.Replay has no button — it will do nothing")
		return
	end
	UIAnim.bindButton(button)
	button.Activated:Connect(function()
		if not session.active then
			return
		end
		-- Flipped here so the press answers on the frame it happened; the server's next packet is the
		-- truth and overwrites it either way.
		session.mine = not session.mine
		session.count = math.clamp(session.count + (if session.mine then 1 else -1), 0, session.total)
		apply()
		UiSound.play(UiSound.TICK, 0.4, if session.mine then 1.35 else 0.9)
		Network:FireServer("RematchVote", { want = session.mine })
	end)
end

return ReplayButtonController
