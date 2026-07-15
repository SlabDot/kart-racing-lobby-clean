--@title: VsHudController
--[[@description: When the local player is standing on a queue pad, hides the BottomHotbar and shows
	the team-vs-team strip (LobbyHUD.VsFrame): one slot per team member, filled with avatar + name +
	level (read from replicated leaderstats), "···" for empty slots. The local player's own slot also
	shows their device (PC/Mobile/Console) and a streak fire-flame. Driven by the "QueueSnapshot"
	broadcast from LobbyQueueService; steps off the pad → hotbar back, strip hidden. ]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))

local VsHudController = {}

local player = Players.LocalPlayer

local vsFrame: Frame
local row: Frame
local slotTemplate: Frame
local vsTemplate: TextLabel
local hotbar: Frame?
local showing = false

local function deviceGlyph(): string
	if GuiService:IsTenFootInterface() then
		return "🎮"
	end
	if UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled then
		return "📱"
	end
	return "🖥"
end

local function ownStreak(): number
	return tonumber(DataController:Get("WinStreak")) or 0
end

local function levelOf(uid: number): number?
	local p = Players:GetPlayerByUserId(uid)
	local ls = p and p:FindFirstChild("leaderstats")
	local lvl = ls and ls:FindFirstChild("Level")
	return lvl and lvl:IsA("ValueBase") and (lvl :: any).Value or nil
end

local function fillSlot(slot: Frame, uid: number?)
	local avatar = slot:FindFirstChild("Avatar") :: ImageLabel
	local dots = slot:FindFirstChild("Dots") :: TextLabel
	local nameL = slot:FindFirstChild("PlayerName") :: TextLabel
	local levelL = slot:FindFirstChild("Level") :: TextLabel
	local deviceL = slot:FindFirstChild("Device") :: TextLabel
	local flameL = slot:FindFirstChild("Flame") :: TextLabel
	local stroke = slot:FindFirstChild("Stroke") :: UIStroke

	if uid and uid ~= 0 then
		local isLocal = uid == player.UserId
		avatar.Visible = true
		avatar.Image = ("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150"):format(uid)
		dots.Visible = false
		local p = Players:GetPlayerByUserId(uid)
		nameL.Text = if p then p.DisplayName else ""
		local lvl = levelOf(uid)
		levelL.Visible = lvl ~= nil
		levelL.Text = tostring(lvl or "")
		deviceL.Visible = isLocal
		if isLocal then
			deviceL.Text = deviceGlyph()
		end
		local streak = if isLocal then ownStreak() else 0
		flameL.Visible = streak > 0
		if streak > 0 then
			flameL.Text = "🔥" .. streak
		end
		stroke.Color = if isLocal then Color3.fromRGB(120, 220, 140) else Color3.fromRGB(70, 76, 104)
	else
		avatar.Visible = false
		dots.Visible = true
		nameL.Text = ""
		levelL.Visible = false
		deviceL.Visible = false
		flameL.Visible = false
		stroke.Color = Color3.fromRGB(70, 76, 104)
	end
end

local function rebuild(info: any)
	for _, c in row:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
	local pads = info.pads or {}
	local teamCount = tonumber(info.teamCount) or 0
	local teamSize = tonumber(info.teamSize) or 1
	local order = 0
	for t = 1, teamCount do
		if t > 1 then
			local vs = vsTemplate:Clone()
			vs.Visible = true
			order += 1
			vs.LayoutOrder = order
			vs.Parent = row
		end
		local members = if type(pads[t]) == "table" then pads[t] else {}
		for i = 1, teamSize do
			local slot = slotTemplate:Clone()
			slot.Visible = true
			order += 1
			slot.LayoutOrder = order
			fillSlot(slot, members[i])
			slot.Parent = row
		end
	end
end

-- The station this player is currently standing in (own userId in any pad), or nil.
local function activeStation(snap: any): any?
	for _, info in snap do
		for _, members in (info.pads or {}) do
			if type(members) == "table" then
				for _, uid in members do
					if uid == player.UserId then
						return info
					end
				end
			end
		end
	end
	return nil
end

local function onSnapshot(snap: any)
	if type(snap) ~= "table" then
		return
	end
	local info = activeStation(snap)
	if info then
		showing = true
		rebuild(info)
		if hotbar then
			hotbar.Visible = false
		end
		vsFrame.Visible = true
	elseif showing then
		showing = false
		vsFrame.Visible = false
		if hotbar then
			hotbar.Visible = true
		end
	end
end

function VsHudController:Init()
	player:WaitForChild("PlayerGui")
	-- Bounded waits: the bare WaitForChild here used to infinite-yield (stalling the whole
	-- loader for minutes) whenever the LobbyHUD hadn't replicated yet at Init time. LobbyHUD is a
	-- Frame inside the LobbyUI ScreenGui now, so resolve it by name at any depth.
	local hud = UI.wait("LobbyHUD", 5)
	local vs = hud and hud:WaitForChild("VsFrame", 5)
	local r = vs and vs:WaitForChild("Row", 5)
	local st = vs and vs:WaitForChild("SlotTemplate", 5)
	local vt = vs and vs:WaitForChild("VsTemplate", 5)
	if not (vs and r and st and vt) then
		warn("[VsHudController] LobbyHUD VsFrame/Row/SlotTemplate/VsTemplate missing; VS strip disabled")
		return
	end
	vsFrame = vs :: Frame
	row = r :: Frame
	slotTemplate = st :: Frame
	vsTemplate = vt :: TextLabel
	hotbar = (hud :: Instance):FindFirstChild("BottomHotbar") :: Frame?
	vsFrame.Visible = false
end

function VsHudController:Start()
	if not vsFrame then
		return
	end
	-- QueueSnapshot is created lazily by LobbyQueueService, which only runs on the hub/lobby.
	-- On a reserved match server it never appears, so a bare WaitForChild would yield forever and
	-- stall the loader's Start phase — bound the wait and bail (this is a lobby-only feature).
	local events = ReplicatedStorage:WaitForChild("Events", 10)
	local remote = events and events:WaitForChild("QueueSnapshot", 10)
	if not remote then
		return
	end
	(remote :: RemoteEvent).OnClientEvent:Connect(onSnapshot)
end

return VsHudController
