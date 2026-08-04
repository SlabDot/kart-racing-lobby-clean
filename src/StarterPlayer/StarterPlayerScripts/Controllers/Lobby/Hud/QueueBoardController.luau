--!nonstrict
--@title: QueueBoardController
--[[@description: The lobby queue board. One card per queue station anyone is standing in — the same
	authored VS card the local queue strip uses (LobbyUI.QueueBoard.Slot), stacked top-right under the
	Tab leaderboard (and at the top-right when that's closed). Pressing Join stands you on a free pad of
	that station. A station that has filled counts 3-2-1 above its card before it launches.
	Driven by the "QueueSnapshot" broadcast from LobbyQueueService; the station YOU are standing in is
	left out, because that one is already the JoinNoti card VsHudController raises. ]]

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

-- The card's footprint, in fractions of its own height — the authored design's proportions, the same
-- ones the local queue strip resolves its width from. Kept in step with VsHudController: they draw the
-- SAME frame, so a change to one that isn't made to the other shows up as two differently-shaped cards
-- on screen at once.
local TOP_H = 0.545454
local TILE_W = 1.13
local VS_W = 0.65
local CD_FRAC = 0.24 -- the slot's countdown strip, above the card (authored in QueueBoard.Slot)
local DESIGN_H = 198 / 1080 -- card height as a fraction of viewport height (docs/responsive-ui.md)

local RIGHT_MARGIN = 16
local TOP_MARGIN = 76 -- where the leaderboard itself starts, so a closed one leaves the board there
local GAP = 8 -- between the leaderboard and the first card
local BOTTOM_MARGIN = 24
local BOARD_W = 0.22 -- viewport fractions; matches the leaderboard's width

local COUNT_FROM = 3 -- seconds left when a filling station starts counting down out loud
local CUE_VOL = 0.3

local board: Frame
local slotTemplate: Frame
-- Live cards, keyed by station name so a repaint reuses them (a rebuild every 20Hz snapshot would
-- restart every avatar load and every animation on the board).
local cards: { [string]: Frame } = {}
-- Last second each station announced, so the 3-2-1 chirps once per number rather than per snapshot.
local spoken: { [string]: number } = {}

local function setText(node: Instance?, value: string)
	ShadowText.set(node, value)
end

-- ── docking ──────────────────────────────────────────────────────────────────
-- Under the leaderboard while it's up, at the leaderboard's own top edge when it isn't. Measured off
-- the live board rather than restated as a constant: the two live in different ScreenGuis, which need
-- not share a GUI inset, so only their absolute boxes can be compared.
local function dock()
	local view = workspace.CurrentCamera.ViewportSize
	local lb = UI.get("Leaderboard")
	local main = lb and lb:FindFirstChild("Main")
	local top = TOP_MARGIN
	if lb and lb.Enabled and main and main.AbsoluteSize.Y > 0 then
		top = main.AbsolutePosition.Y + main.AbsoluteSize.Y + GAP
	end
	-- Position.Y is kept pure-offset so the board's own origin can be recovered from it.
	local originY = board.AbsolutePosition.Y - board.Position.Y.Offset
	board.Position = UDim2.new(1, -RIGHT_MARGIN, 0, math.round(top - originY))
	board.Size = UDim2.new(BOARD_W, 0, 0, math.max(0, math.round(view.Y - top - BOTTOM_MARGIN)))
end

-- ── one card ─────────────────────────────────────────────────────────────────
local function tilesOf(holder: Frame, n: number): { Frame }
	local out: { Frame } = {}
	local template = holder:FindFirstChild("PlayerHolder") :: Frame?
	if not template then
		return out
	end
	for _, c in holder:GetChildren() do
		if c:IsA("Frame") and c ~= template then
			c:Destroy()
		end
	end
	table.insert(out, template)
	for i = 2, n do
		local tile = template:Clone()
		tile.LayoutOrder = i
		tile.Parent = holder
		table.insert(out, tile)
	end
	for i, tile in out do
		tile.LayoutOrder = i
	end
	return out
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
		local p = occupied and Players:GetPlayerByUserId(uid :: number) or nil
		local lvl = p and tonumber(p:GetAttribute("Level")) or nil
		level.Visible = lvl ~= nil
		if lvl then
			setText(level, tostring(lvl))
		end
	end
end

-- Slot height follows the CARD, whose width follows its team shape: a 2v2 is a wider, shorter card
-- than a 1v1 at the same board width. Clamped so no shape can spill past the board's edge.
local function sizeSlot(slot: Frame, teamCount: number, teamSize: number)
	local tiles = teamCount * teamSize
	local ratio = TOP_H * (TILE_W * tiles + VS_W * math.max(teamCount - 1, 0))
	local view = workspace.CurrentCamera.ViewportSize
	local cardH = math.min(view.Y * DESIGN_H, board.AbsoluteSize.X / math.max(ratio, 0.01))
	slot.Size = UDim2.fromOffset(math.round(ratio * cardH), math.round(cardH / (1 - CD_FRAC)))
end

local function makeCard(stationName: string): Frame
	local slot = slotTemplate:Clone()
	slot.Name = "Station_" .. stationName
	slot.Visible = true
	local join = slot.Card:FindFirstChild("JoinButton")
	if join and join:IsA("GuiButton") then
		UIAnim.bindButton(join)
		join.Activated:Connect(function()
			UiSound.play(UiSound.OPEN, 0.45)
			Network:FireServer("QueueJoinRequest", stationName)
		end)
	end
	slot.Parent = board
	UIAnim.riseIn(slot, 24)
	return slot
end

local function paint(slot: Frame, info: any)
	local teamCount = math.max(tonumber(info.teamCount) or 1, 1)
	local teamSize = math.max(tonumber(info.teamSize) or 1, 1)
	local pads = info.pads or {}
	local top = slot.Card.TopFrame

	sizeSlot(slot, teamCount, teamSize)

	-- The authored card draws exactly two sides. A station with more pads than that is shown as the
	-- first two — a 1v1v1 board card reads "who's in it", and the strip on your own screen is the one
	-- that has to be exact.
	local holders = { top:FindFirstChild("YourTeamHolder"), top:FindFirstChild("OtherTeamHolder") }
	for i, holder in holders do
		if holder then
			local members = pads[i] or {}
			for j, tile in tilesOf(holder :: Frame, teamSize) do
				fillTile(tile, members[j])
			end
		end
	end

	local countdown = tonumber(info.countdown)
	local starting = countdown ~= nil and info.starting == true
	-- The separator stays "VS" here, unlike the local strip: this card carries the count as the big
	-- number above the players, and printing it twice on one card reads as two different clocks.
	local show = starting and (countdown :: number) <= COUNT_FROM and (countdown :: number) > 0
	local cd = slot:FindFirstChild("Countdown[Shadow]")
	if cd then
		cd.Visible = show
		if show then
			setText(cd, tostring(countdown))
		end
	end
	return show, countdown
end

-- ── snapshot ─────────────────────────────────────────────────────────────────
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
	dock()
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
	local heightLeft = board.AbsoluteSize.Y
	for i, entry in wanted do
		local slot = cards[entry.name] or makeCard(entry.name)
		cards[entry.name] = slot
		slot.LayoutOrder = i
		local counting, countdown = paint(slot, entry.info)
		-- Cards past the bottom of the board are dropped rather than drawn half off-screen.
		heightLeft -= slot.AbsoluteSize.Y + GAP
		if heightLeft < 0 then
			break
		end
		used[entry.name] = true

		-- One chirp per NUMBER, not per snapshot: the board repaints at the poll rate, and the same
		-- second arrives a dozen times.
		if counting and spoken[entry.name] ~= countdown then
			spoken[entry.name] = countdown
			UiSound.play(UiSound.TICK, CUE_VOL, 0.8 + (COUNT_FROM - (countdown :: number)) * 0.15)
			UIAnim.punch(slot["Countdown[Shadow]"], 1.25)
		elseif not counting then
			spoken[entry.name] = nil
		end
	end

	for name, slot in cards do
		if not used[name] then
			cards[name] = nil
			spoken[name] = nil
			slot:Destroy()
		end
	end
end

function QueueBoardController:Init()
	player:WaitForChild("PlayerGui")
	-- Bounded: on a reserved match server the lobby HUD never arrives, and a bare WaitForChild here
	-- would stall the whole loader.
	local found = UI.wait("QueueBoard", 5)
	local template = found and found:FindFirstChild("Slot")
	if not (found and template) then
		warn("[QueueBoardController] LobbyUI.QueueBoard/Slot missing; queue board disabled")
		return
	end
	board = found :: Frame
	slotTemplate = (template :: Frame):Clone()
	-- Whatever the designer left in the board (the template, any mock cards) is not state; the
	-- snapshot is.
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
	dock()

	local lb = UI.get("Leaderboard")
	if lb then
		lb:GetPropertyChangedSignal("Enabled"):Connect(dock)
	end
	workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(dock)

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
