--!nonstrict
--@title: VsHudController
--[[@description: The queue card. While you stand on a queue pad the authored LobbyHUD.JoinNoti rises at
	the bottom of the screen: your pad's team on the left, the pad you are up against on the right, one
	authored tile per slot (avatar + level, dim while the slot is empty), and the big VS counting the
	station down once it fills. Driven by the "QueueSnapshot" broadcast from LobbyQueueService.
	The authored JoinButton is the LEAVE button: it fires QueueLeaveRequest, which drops your claim on
	the pad without making you walk off it.
	The card sizes ITSELF (applySize): every authored width inside it resolves off the card's height, so
	a 5v5 station is a wider card rather than tiles spilling out of the art. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local Shared = Controllers:WaitForChild("Shared")
local UI = require(Shared:WaitForChild("UI"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local UiSound = require(Shared:WaitForChild("UiSound"))
local ShadowText = require(Shared:WaitForChild("ShadowText"))
local Network = require(ReplicatedStorage.Scripts.Network)

local VsHudController = {}

local player = Players.LocalPlayer

-- The card is drawn entirely in fractions of its own height: the TopFrame is 0.545 of it, and every
-- width inside the TopFrame (a player tile, the VS label) is a fraction of THAT height. So the whole
-- card is one number wide once you know how many tiles it holds — no measuring, no feedback loop with
-- the UIScale that riseIn puts on it.
local TOP_H = 0.545454 -- TopFrame height / card height
local TILE_W = 1.13 -- PlayerHolder width / TopFrame height
local VS_W = 0.65 -- VS label width / TopFrame height
local DESIGN_H = 198 -- the card at the size it was drawn; the clamps below only ever shrink it
local MAX_VIEW_W, MAX_VIEW_H = 0.92, 0.3

local CUE_JOIN, CUE_JOIN_VOL, CUE_JOIN_PITCH = "Hop", 0.4, 1.1
local CUE_FULL = "Countdown"

local card: Frame
local aspect: UIAspectRatioConstraint?
local topFrame: Frame
local vsLabels: { TextLabel } = {}
local vsText = "VS"
local sides: { [string]: { holder: Frame, template: Frame, tiles: { Frame } } } = {}
local leaveButton: GuiButton?

local showing = false
local counting = false
-- Leave is answered by the server's next poll, so snapshots taken BEFORE it landed still list you.
-- Without this window the card flicks back up for one of them and drops again a moment later. Bounded,
-- so a dropped request just means the card returns rather than the queue going invisible.
local LEAVE_GRACE = 2
local leavingUntil = 0
-- Last roster drawn, per side, so a slot that FILLS can pop and chirp while a repaint of the same
-- roster stays silent (the snapshot re-broadcasts on every countdown second).
local drawn: { [string]: { number } } = { YourTeamHolder = {}, OtherTeamHolder = {} }

-- Level rides a player attribute, not leaderstats: that folder is Volts only now (DataService
-- PUBLIC_ATTRS publishes the rest).
local function levelOf(uid: number): number?
	local p = Players:GetPlayerByUserId(uid)
	return p and tonumber(p:GetAttribute("Level")) or nil
end

local setText = ShadowText.set

local function applySize(tiles: number)
	local ratio = TOP_H * (TILE_W * tiles + VS_W)
	local view = workspace.CurrentCamera.ViewportSize
	local h = math.min(DESIGN_H, view.X * MAX_VIEW_W / ratio, view.Y * MAX_VIEW_H)
	card.Size = UDim2.fromOffset(math.round(ratio * h), math.round(h))
	if aspect then
		aspect.AspectRatio = ratio -- the constraint is FitWithinMaxSize; leaving it at the 1v1 ratio would clamp a 5v5 card back to two tiles wide
	end
end

local function fillTile(tile: Frame, uid: number?)
	local body = tile:FindFirstChild("Player")
	local avatar = body and body:FindFirstChild("Avatar")
	local level = body and body:FindFirstChild("LevelHolder")
	local occupied = uid ~= nil and uid ~= 0
	if avatar and avatar:IsA("ImageLabel") then
		avatar.Visible = occupied
		if occupied then
			avatar.Image = string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150", uid :: number)
		end
	end
	if level and level:IsA("GuiObject") then
		local lvl = if occupied then levelOf(uid :: number) else nil
		level.Visible = lvl ~= nil
		if lvl then
			setText(level, tostring(lvl))
		end
	end
end

-- Grow/shrink a side to `n` authored tiles. Cloned from the template captured at Init, so extra slots
-- are the designer's tile and not a code-drawn approximation of it.
local function setSlotCount(side: string, n: number)
	local s = sides[side]
	while #s.tiles > n do
		local last = table.remove(s.tiles)
		if last then
			last:Destroy()
		end
	end
	while #s.tiles < n do
		local tile = s.template:Clone()
		tile.LayoutOrder = #s.tiles + 1
		tile.Visible = true
		tile.Parent = s.holder
		table.insert(s.tiles, tile)
	end
end

local function paintSide(side: string, members: { number }, teamSize: number, silent: boolean)
	setSlotCount(side, teamSize)
	local before = drawn[side]
	local after: { number } = {}
	for i, tile in sides[side].tiles do
		local uid = members[i] or 0
		after[i] = uid
		if uid ~= (before[i] or 0) then
			fillTile(tile, uid)
			if uid ~= 0 and not silent then
				-- The BODY, not the tile: the tile is a UIListLayout child, and scaling one of those
				-- reflows every slot next to it.
				local body = tile:FindFirstChild("Player")
				if body then
					UIAnim.punch(body, 1.12)
				end
				UiSound.play(CUE_JOIN, CUE_JOIN_VOL, CUE_JOIN_PITCH)
			elseif uid == 0 and not silent then
				UiSound.play(UiSound.TICK, 0.25, 0.85)
			end
		end
	end
	drawn[side] = after
end

-- The station this player is standing in, plus which pad is theirs. The pad they are NOT on is the one
-- the card draws opposite them — with more than two pads that is simply the next one along.
local function myStation(snap: any): (any?, number?)
	for _, info in snap do
		for padIndex, members in (info.pads or {}) do
			if type(members) == "table" then
				for _, uid in members do
					if uid == player.UserId then
						return info, padIndex
					end
				end
			end
		end
	end
	return nil, nil
end

local function show(silent: boolean)
	showing = true
	UIAnim.riseIn(card, 40)
	if not silent then
		UiSound.play(UiSound.OPEN, 0.45)
	end
end

local function hide()
	if not showing then
		return
	end
	showing = false
	counting = false
	for side in drawn do
		drawn[side] = {}
	end
	UIAnim.sinkOut(card, 40)
	UiSound.play(UiSound.CLOSE, 0.4)
end

local function onSnapshot(snap: any)
	if type(snap) ~= "table" then
		return
	end
	local info, myPad = myStation(snap)
	if not info then
		leavingUntil = 0
		hide()
		return
	end
	if os.clock() < leavingUntil then
		return
	end

	local pads = info.pads or {}
	local teamCount = math.max(tonumber(info.teamCount) or 1, 1)
	local teamSize = math.max(tonumber(info.teamSize) or 1, 1)
	local otherPad = (myPad % teamCount) + 1
	local first = not showing

	applySize(teamSize * 2)
	paintSide("YourTeamHolder", pads[myPad] or {}, teamSize, first)
	paintSide("OtherTeamHolder", if otherPad ~= myPad then pads[otherPad] or {} else {}, teamSize, first)

	local countdown = tonumber(info.countdown)
	for _, label in vsLabels do
		label.Text = if countdown then tostring(countdown) else vsText
	end
	if countdown and not counting then
		counting = true
		UiSound.play(CUE_FULL, 0.5)
	elseif not countdown then
		counting = false
	end

	if first then
		show(false)
	end
end

function VsHudController:Init()
	player:WaitForChild("PlayerGui")
	-- Bounded: on a reserved match server the lobby HUD never arrives, and a bare WaitForChild here
	-- used to stall the whole loader.
	local hud = UI.wait("LobbyHUD", 5)
	local found = hud and hud:WaitForChild("JoinNoti", 5)
	local top = found and found:FindFirstChild("TopFrame")
	if not (found and top) then
		warn("[VsHudController] LobbyHUD.JoinNoti/TopFrame missing; queue card disabled")
		return
	end
	card = found :: Frame
	topFrame = top :: Frame
	aspect = card:FindFirstChildOfClass("UIAspectRatioConstraint")
	card.Visible = false

	for _, side in { "YourTeamHolder", "OtherTeamHolder" } do
		local holder = topFrame:FindFirstChild(side)
		local tile = holder and holder:FindFirstChild("PlayerHolder")
		if not (holder and tile) then
			warn(string.format("[VsHudController] JoinNoti.TopFrame.%s.PlayerHolder missing; queue card disabled", side))
			card = nil :: any
			return
		end
		tile.LayoutOrder = 1
		sides[side] = { holder = holder :: Frame, template = (tile :: Frame):Clone(), tiles = { tile :: Frame } }
		fillTile(tile :: Frame, nil)
	end

	-- The VS in the middle doubles as the countdown, so keep what the designer wrote to put back.
	local vs = topFrame:FindFirstChild("Txt[Shadow]")
	-- Written half by half rather than through ShadowText.set (the countdown reuses the collected
	-- labels), so the pin that set() would have done has to happen here: measured live, this pair's
	-- shadow box was a third of its text's, which TextScaled turns into two different font sizes.
	ShadowText.pin(vs)
	for _, d in (if vs then vs:GetDescendants() else {}) do
		if d:IsA("TextLabel") then
			table.insert(vsLabels, d)
		end
	end
	if vs and vs:IsA("TextLabel") then
		table.insert(vsLabels, vs)
		vsText = vs.Text
	end

	leaveButton = (card:FindFirstChild("LeaveButton") or card:FindFirstChild("JoinButton")) :: GuiButton?
	applySize(2)
end

function VsHudController:Start()
	if not card then
		return
	end
	if leaveButton then
		UIAnim.bindButton(leaveButton)
		leaveButton.Activated:Connect(function()
			-- Hidden here rather than on the server's next snapshot: the pad is released within a poll,
			-- but a button you press twice because nothing happened is a button that reads as broken.
			leavingUntil = os.clock() + LEAVE_GRACE
			hide()
			Network:FireServer("QueueLeaveRequest")
		end)
	end
	workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
		if showing then
			applySize(#sides.YourTeamHolder.tiles + #sides.OtherTeamHolder.tiles)
		end
	end)

	-- QueueSnapshot is created lazily by LobbyQueueService, which only runs on the hub. On a reserved
	-- match server it never appears, so bound the wait and bail — this is a lobby-only HUD.
	local events = ReplicatedStorage:WaitForChild("Events", 10)
	local remote = events and events:WaitForChild("QueueSnapshot", 10)
	if not remote then
		return
	end
	(remote :: RemoteEvent).OnClientEvent:Connect(onSnapshot)
end

return VsHudController
