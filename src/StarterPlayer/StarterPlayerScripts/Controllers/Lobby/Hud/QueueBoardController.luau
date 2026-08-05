--!nonstrict
--@title: QueueBoardController
--[[@description: The lobby queue board. One card per queue station anyone is standing in — the authored
	LobbyUI.QueueBoard card, cloned per station into the board's own list layout. Pressing Join stands you
	on a free pad of that station; the VS between the teams counts a filling station down.
	Driven by the "QueueSnapshot" broadcast from LobbyQueueService; the station YOU are standing in is
	left out, because that one is already the JoinNoti card VsHudController raises.
	The authored geometry is the design: nothing here writes a card's Size or the board's Position. The
	one measurement code owns is the avatar footprint, which the art draws differently per team size. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local Shared = Controllers:WaitForChild("Shared")
local UI = require(Shared:WaitForChild("UI"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local UiSound = require(Shared:WaitForChild("UiSound"))
local ShadowText = require(Shared:WaitForChild("ShadowText"))
local Network = require(ReplicatedStorage.Scripts.Network)

local QueueBoardController = {}

local player = Players.LocalPlayer

-- Avatar footprint per card, keyed by how many players the station seats. Authored values — a 1v1 card
-- fills its team box with one head, a 4v4 packs eight — so they are copied, never derived.
local PICTURE_2 = UDim2.fromScale(1, 1)
local PICTURE_4 = UDim2.fromScale(0.6, 0.7)
local PICTURE_MANY = UDim2.fromScale(0.55, 0.55)

local MAX_CARDS = 4 -- what the board's authored height holds

local COUNT_FROM = 3 -- seconds left when a filling station starts counting down out loud
local CUE_VOL = 0.3
local CUE_JOIN, CUE_JOIN_VOL, CUE_JOIN_PITCH = "Hop", 0.3, 1.15

local ENTER_SCALE = 0.82
local EXIT_SCALE = 0.85
local EXIT_TIME = 0.16
local TILE_PUNCH = 1.2
local COUNT_PUNCH = 1.25
local GLOW_MULT, GLOW_PERIOD = 1.035, 0.8

local board: Frame
local cardTemplate: Frame
local vsText = "VS"

-- Live cards, keyed by station name so a repaint reuses them (a rebuild every snapshot would restart
-- every avatar load and every animation on the board).
type Entry = {
	frame: Frame,
	drawn: { [string]: { number } }, -- roster last painted per side, so only a slot that FILLS pops
	spoken: number?, -- last second announced, so 3-2-1 chirps once per number rather than per snapshot
	sawIdle: boolean, -- this card has been seen NOT counting; until then its countdown is silent
	glow: (() -> ())?,
}
local cards: { [string]: Entry } = {}

local function pictureSize(seats: number): UDim2
	if seats <= 2 then
		return PICTURE_2
	elseif seats <= 4 then
		return PICTURE_4
	end
	return PICTURE_MANY
end

local function sideOf(card: Frame, name: string): Frame?
	local row = card:FindFirstChild("Frame")
	local side = row and row:FindFirstChild(name)
	return (side and side:IsA("Frame")) and side or nil
end

-- Grow/shrink a side to `n` avatars, cloned from the designer's own Picture.
local function tilesOf(holder: Frame, n: number): { ImageLabel }
	local out: { ImageLabel } = {}
	for _, c in holder:GetChildren() do
		if c:IsA("ImageLabel") then
			table.insert(out, c)
		end
	end
	if #out == 0 then
		return out
	end
	for i = #out, n + 1, -1 do
		out[i]:Destroy()
		out[i] = nil
	end
	for i = #out + 1, n do
		local tile = out[1]:Clone()
		tile.Parent = holder
		out[i] = tile
	end
	for i, tile in out do
		tile.LayoutOrder = i
	end
	return out
end

local function fillTile(tile: ImageLabel, uid: number?, size: UDim2)
	local occupied = uid ~= nil and uid ~= 0
	tile.Size = size
	tile.Visible = occupied
	if occupied then
		tile.Image = string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150", uid :: number)
	end
end

local function makeCard(stationName: string): Entry
	local card = cardTemplate:Clone()
	card.Name = "Station_" .. stationName
	card.Visible = true
	local join = card:FindFirstChild("Join")
	local button = join and join:FindFirstChildWhichIsA("GuiButton")
	if button then
		local joinArt = join:FindFirstChild("Background")
		UIAnim.bindButton(button, {
			target = join :: GuiObject,
			lift = 3,
			wobble = 3,
			lights = if joinArt and joinArt:IsA("GuiObject") then { joinArt } else nil,
			lightDim = 0.3,
		})
		button.Activated:Connect(function()
			UiSound.play(UiSound.OPEN, 0.45)
			Network:FireServer("QueueJoinRequest", stationName)
		end)
	end
	card.Parent = board
	-- Grows into the list rather than appearing in it. punch() sets the scale NOW and springs to 1, so
	-- there is no frame where the card sits full-size before the entrance starts.
	UIAnim.fadeTree(card, 1, 0)
	UIAnim.punch(card, ENTER_SCALE)
	UIAnim.fadeTree(card, 0)
	return { frame = card, drawn = {}, spoken = nil, sawIdle = false }
end

local function stopGlow(entry: Entry)
	if entry.glow then
		entry.glow()
		entry.glow = nil
	end
end

local function dropCard(entry: Entry)
	stopGlow(entry)
	local card = entry.frame
	-- Renamed and shoved to the end of the list while it leaves: the same station can be re-added on the
	-- very next snapshot, and two frames answering to one station name is a card that never gets painted.
	card.Name = card.Name .. "_out"
	card.LayoutOrder = 1000
	UIAnim.scaleTo(card, EXIT_SCALE)
	UIAnim.fadeTree(card, 1, EXIT_TIME, function()
		card:Destroy()
	end)
end

local function paintSide(entry: Entry, name: string, members: { number }, teamSize: number, size: UDim2, silent: boolean)
	local holder = sideOf(entry.frame, name)
	if not holder then
		return
	end
	local before = entry.drawn[name] or {}
	local after: { number } = {}
	for i, tile in tilesOf(holder, teamSize) do
		local uid = members[i] or 0
		after[i] = uid
		-- Painted every time, not only on a change: a slot the diff calls "unchanged" can still be
		-- wearing the last occupant's avatar after the card was reused. The diff owns the pop, never
		-- the content.
		fillTile(tile, uid, size)
		if uid ~= 0 and uid ~= (before[i] or 0) and not silent then
			UIAnim.punch(tile, TILE_PUNCH)
			UiSound.play(CUE_JOIN, CUE_JOIN_VOL, CUE_JOIN_PITCH)
		end
	end
	entry.drawn[name] = after
end

local function paint(entry: Entry, info: any, silent: boolean): (boolean, number?)
	local card = entry.frame
	local teamSize = math.max(tonumber(info.teamSize) or 1, 1)
	local teamCount = math.max(tonumber(info.teamCount) or 1, 1)
	local size = pictureSize(teamSize * teamCount)
	local pads = info.pads or {}

	-- The authored card draws exactly two sides. A station with more pads than that is shown as the
	-- first two — a 1v1v1 board card reads "who's in it", and the strip on your own screen is the one
	-- that has to be exact.
	for i, name in { "Left", "Right" } do
		paintSide(entry, name, pads[i] or {}, teamSize, size, silent)
	end

	local countdown = tonumber(info.countdown)
	local starting = countdown ~= nil and info.starting == true
	local counting = starting and (countdown :: number) <= COUNT_FROM and (countdown :: number) > 0
	local row = card:FindFirstChild("Frame")
	local versus = row and row:FindFirstChild("Versus")
	if versus and versus:IsA("GuiObject") then
		ShadowText.set(versus, if counting then tostring(countdown) else vsText)
		if counting and entry.spoken ~= countdown then
			UIAnim.punch(versus, COUNT_PUNCH)
		end
	end

	local art = card:FindFirstChild("Background")
	if counting and not entry.glow and art and art:IsA("GuiObject") then
		entry.glow = UIAnim.pulse(art, GLOW_MULT, GLOW_PERIOD)
	elseif not counting then
		stopGlow(entry)
	end
	return counting, countdown
end

local function myStation(snap: any): string?
	for name, info in snap do
		for _, members in (info.pads or {}) do
			if type(members) == "table" and table.find(members, player.UserId) then
				return name
			end
		end
	end
	return nil
end

local function onSnapshot(snap: any)
	if type(snap) ~= "table" then
		return
	end
	local mine = myStation(snap)

	local wanted: { { name: string, info: any } } = {}
	for name, info in snap do
		if name ~= mine and (tonumber(info.count) or 0) > 0 and info.launching ~= true then
			table.insert(wanted, { name = name, info = info })
		end
	end
	-- Closest to starting first: a full station outranks one with a single player standing on it.
	table.sort(wanted, function(a, b)
		local ca, cb = tonumber(a.info.count) or 0, tonumber(b.info.count) or 0
		if ca ~= cb then
			return ca > cb
		end
		return a.name < b.name
	end)

	local used: { [string]: boolean } = {}
	for i = 1, math.min(#wanted, MAX_CARDS) do
		local item = wanted[i]
		local entry = cards[item.name]
		local fresh = entry == nil
		if not entry then
			entry = makeCard(item.name)
			cards[item.name] = entry
		end
		entry.frame.LayoutOrder = i
		used[item.name] = true

		local counting, countdown = paint(entry, item.info, fresh)
		-- One chirp per NUMBER, not per snapshot: the board repaints at the poll rate, and the same
		-- second arrives more than once. A card that has never been seen idle stays silent — the
		-- station you just stepped off is mid-countdown the instant it becomes a board card, and
		-- announcing it there is the 3-2-1 following you off the pad.
		if counting then
			if entry.sawIdle and entry.spoken ~= countdown then
				UiSound.play(UiSound.TICK, CUE_VOL, 0.8 + (COUNT_FROM - (countdown :: number)) * 0.15)
			end
			entry.spoken = countdown
		else
			entry.spoken = nil
			entry.sawIdle = true
		end
	end

	for name, entry in cards do
		if not used[name] then
			cards[name] = nil
			dropCard(entry)
		end
	end
end

function QueueBoardController:Init()
	player:WaitForChild("PlayerGui")
	-- Bounded: on a reserved match server the lobby HUD never arrives, and a bare WaitForChild here
	-- would stall the whole loader.
	local found = UI.wait("QueueBoard", 5)
	local template = found and found:FindFirstChildWhichIsA("Frame")
	if not (found and template) then
		warn("[QueueBoardController] LobbyUI.QueueBoard is missing its card; queue board disabled")
		return
	end
	board = found :: Frame
	cardTemplate = (template :: Frame):Clone()

	local row = cardTemplate:FindFirstChild("Frame")
	local versus = row and row:FindFirstChild("Versus")
	if versus and versus:IsA("TextLabel") then
		vsText = versus.Text
	end
	-- Down to one avatar per side up front: paint clones back up to the station's team size, and the
	-- mock roster the designer left in would otherwise be the floor rather than the template.
	for _, name in { "Left", "Right" } do
		local holder = sideOf(cardTemplate, name)
		if holder then
			tilesOf(holder, 1)
		end
	end

	-- Whatever the designer left in the board (the mock cards) is not state; the snapshot is.
	for _, c in board:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
end

function QueueBoardController:Start()
	if not board then
		return
	end
	-- QueueSnapshot is created lazily by LobbyQueueService, which only runs on the hub; on a reserved
	-- match server it never appears. Bounded, then bail — this is a lobby-only HUD.
	local events = ReplicatedStorage:WaitForChild("Events", 10)
	local remote = events and events:WaitForChild("QueueSnapshot", 10)
	if not remote then
		return
	end
	(remote :: RemoteEvent).OnClientEvent:Connect(onSnapshot)
end

return QueueBoardController
