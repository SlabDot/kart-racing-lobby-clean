--!nonstrict
--@title: VsHudController
--[[@description: The queue card. While you stand on a queue pad the authored LobbyHUD.QueueCard rises at
	the bottom of the screen: your pad's team first, then every pad you are up against, one authored tile
	per slot (avatar + level + device, dashes while the slot is empty), and the VS between each pair
	counting the station down once it fills. Driven by the "QueueSnapshot" broadcast from LobbyQueueService.
	The card's bottom slot holds two authored sections and shows exactly one (all three stacked overflow
	the card). Until the station has rivals AND has waited START_OPEN_AFTER seconds (`startOpen`, the
	server's call) it recruits: the InviteFriends banner, whose Invite opens the Invite Friends panel.
	Past that the banner gives way to Start — it fires QueueStartRequest and ONE press sends the station
	into its countdown, however short-handed it is. Leaving is walking off the pad.
	The card sizes ITSELF (applySize): every authored width inside it resolves off the card's height, so
	a 5v5 or a 2v2v2 station is a wider card rather than tiles spilling out of the art. That size takes
	the CARD_SCALE knob, a touch-device boost and the menu scale slider — the card owns its own size, so
	it drops UI.autoScale's binding rather than take the slider twice. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local Shared = Controllers:WaitForChild("Shared")
local Import = require(Shared:WaitForChild("Import"))
local UI = require(Shared:WaitForChild("UI"))
local MatchLayer = require(game:GetService("ReplicatedStorage"):WaitForChild("Scripts"):WaitForChild("MatchLayer"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local HudScale = require(Shared:WaitForChild("HudScale"))
local InputMode = require(Shared:WaitForChild("InputMode"))
local UiSound = require(Shared:WaitForChild("UiSound"))
local Notice = require(Shared:WaitForChild("Notice"))
local ShadowText = require(Shared:WaitForChild("ShadowText"))
local Network = require(ReplicatedStorage.Scripts.Network)
local PlayerCard = require(ReplicatedStorage.Scripts.PlayerCard)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)

local VsHudController = {}

local player = Players.LocalPlayer

-- The card is drawn entirely in fractions of its own height: the TopFrame is 0.545 of it, and every
-- width inside the TopFrame (a player tile, a VS label) is a fraction of THAT height. So the whole
-- card is one number wide once you know how many tiles and separators it holds — no measuring, no
-- feedback loop with the UIScale that riseIn puts on it.
local TOP_H = 0.545454 -- TopFrame height / card height
local TILE_W = 1.13 -- PlayerHolder width / TopFrame height
local VS_W = 0.65 -- VS label width / TopFrame height
-- The card was drawn 198 px tall on a 1080p screen. As a PIXEL constant it stayed 198 px on every
-- device, so it read a third of a phone and a postage stamp on a tablet -- AbsoluteSize is raw pixels
-- (docs/responsive-ui.md). As a fraction of viewport height it holds the same physical size instead.
local DESIGN_H = 198 / 1080
-- A width-driven floor for the same 198 px card at 16:9, so nothing moves on a monitor. The card is
-- drawn entirely in fractions of its own HEIGHT, so on a 20:9 phone a height fraction alone left it a
-- sliver of a very wide screen; the wider the aspect, the more this one wins.
local DESIGN_W = 198 / 1920
-- Design knob on top of the fit, for tuning the card everywhere at once. 1 = the authored size.
local CARD_SCALE = 1
-- Phones read the card at arm's length on the smallest screen we ship, and a finger has to land on
-- Start. Device, not aspect: a 16:9 tablet needs this as much as a wide phone does.
local TOUCH_SCALE = 1.5

-- The LAYOUT rule, the same pair InGameHud gates on: isTouchDevice() alone is false in Studio's
-- emulator (it reports a mouse), which is exactly where the phone layout gets checked.
local function touchLayout(): boolean
	return InputMode.isTouch() or InputMode.isTouchDevice()
end
local SCALE_GROUP = "menu" -- lobby chrome, so it follows the menu slider rather than the HUD one
local MAX_VIEW_W, MAX_VIEW_H = 0.92, 0.36

local CUE_JOIN, CUE_JOIN_VOL, CUE_JOIN_PITCH = "Hop", 0.4, 1.1
local CUE_FULL = "Countdown"
local READY_WORD = "Ready"
-- Recruiting and starting are two authored SECTIONS now, not two labels on one button: the InviteFriends
-- banner rides above the roster (LayoutOrder -1) and Start sits under it. Exactly one is ever visible —
-- all three stacked come to 1.31 of the card's height, so the art only fits with one of them down.
local SWAP_FADE = 0.16
local SWAP_PUNCH = 1.08

type Side = { holder: Frame, template: Frame, tiles: { Frame } }
type Separator = { root: TextLabel, labels: { TextLabel } }

local card: Frame
local aspect: UIAspectRatioConstraint?
local topFrame: Frame
local vsText = "VS"
-- Sides in draw order, yours first. A station has one pad per team, so a 1v1v1 pad ring is three of
-- these with a VS between each pair; the art only authors two, so the rest are clones of the opponent
-- side and of its separator.
local sides: { Side } = {}
local separators: { Separator } = {}
local sideTemplate: Frame
local separatorTemplate: TextLabel
local startFrame: GuiObject?
local startButton: GuiButton?
local startTitle: TextLabel?
local startText = "Start" -- the authored word, captured at Init
local inviteSection: GuiObject? -- the "Race your friends!" banner shown in Start's place while recruiting
-- Which of the two sections is up. Mirrors the server's own `startOpen` so a press can be answered on
-- the frame it happens; the server re-derives the gate regardless.
local startOpen = false

local showing = false
local counting = false
-- The start cue is a ~3s "3-2-1" VOICE clip, not a blip: stepping off the pad while it plays used to
-- leave it counting down a station you had already left. Held so leaving can cut it.
local countdownCue: Sound? = nil
-- Last roster drawn, per side, so a slot that FILLS can pop and chirp while a repaint of the same
-- roster stays silent (the snapshot re-broadcasts on every countdown second).
local drawn: { { number } } = {}

-- Level rides a player attribute, not leaderstats: that folder is empty now (DataService
-- PUBLIC_ATTRS publishes everything public).
local function levelOf(uid: number): number?
	local p = Players:GetPlayerByUserId(uid)
	return p and tonumber(p:GetAttribute("Level")) or nil
end

local function deviceIconOf(uid: number): string?
	local p = Players:GetPlayerByUserId(uid)
	local device = p and p:GetAttribute("DeviceType")
	return if type(device) == "string" then PlayerCard.DEVICE_ICON[device] else nil
end

local function setVisible(parent: Instance, name: string, on: boolean): Instance?
	local node = parent:FindFirstChild(name)
	if node and node:IsA("GuiObject") then
		node.Visible = on
	end
	return node
end

local function applySize(tiles: number, seps: number)
	local ratio = TOP_H * (TILE_W * tiles + VS_W * seps)
	local view = workspace.CurrentCamera.ViewportSize
	local want = math.max(view.Y * DESIGN_H, view.X * DESIGN_W)
		* CARD_SCALE
		* (if touchLayout() then TOUCH_SCALE else 1)
		* HudScale.groupScale(SCALE_GROUP)
	-- The caps stay outside the multipliers: a wide station or a slider at 2x may not run the card off
	-- the screen, and it may not eat the lobby behind it.
	local h = math.min(want, view.X * MAX_VIEW_W / ratio, view.Y * MAX_VIEW_H)
	card.Size = UDim2.fromOffset(math.round(ratio * h), math.round(h))
	if aspect then
		aspect.AspectRatio = ratio -- the constraint is FitWithinMaxSize; leaving it at the 1v1 ratio would clamp a wider card back to two tiles
	end
end

local function resize()
	local tiles = 0
	for _, side in sides do
		tiles += #side.tiles
	end
	applySize(tiles, #separators)
end

-- The tile carries BOTH looks in one frame: the player one (avatar / level / device / shine) and the
-- empty one (`Empty`, the dashes). Every flag is written on every paint rather than toggled from what
-- it was — a tile is handed a different slot's player the moment the roster shifts.
local function fillTile(tile: Frame, uid: number?)
	local occupied = uid ~= nil and uid ~= 0

	local avatar = setVisible(tile, "Avatar", occupied)
	if occupied and avatar and avatar:IsA("ImageLabel") then
		avatar.Image = string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150", uid :: number)
	end
	local empty = setVisible(tile, "Empty", not occupied)
	if empty and empty:IsA("GuiObject") then
		UIAnim.dots(empty, not occupied)
	end
	setVisible(tile, "Shine", occupied)

	local lvl = if occupied then levelOf(uid :: number) else nil
	local level = setVisible(tile, "Level", lvl ~= nil)
	local levelText = level and level:FindFirstChild("Level")
	if lvl and levelText and levelText:IsA("TextLabel") then
		levelText.Text = tostring(lvl)
	end

	-- Hidden rather than left on the authored glyph until the client has reported its device, the same
	-- way the overhead plate treats it.
	local art = if occupied then deviceIconOf(uid :: number) else nil
	local platform = setVisible(tile, "Platform", art ~= nil)
	local icon = platform and platform:FindFirstChild("Icon")
	if art and icon and icon:IsA("ImageLabel") then
		icon.Image = art
	end
end

-- Grow/shrink a side to `n` authored tiles. Cloned from the template captured at Init, so extra slots
-- are the designer's tile and not a code-drawn approximation of it.
local function setSlotCount(side: Side, n: number)
	while #side.tiles > n do
		local last = table.remove(side.tiles)
		if last then
			last:Destroy()
		end
	end
	while #side.tiles < n do
		local tile = side.template:Clone()
		tile.LayoutOrder = #side.tiles + 1
		tile.Visible = true
		tile.Parent = side.holder
		table.insert(side.tiles, tile)
	end
end

-- The art ships SEVERAL PlayerHolders per side — the designer authored both looks next to each other,
-- one filled and one showing the empty dashes, in a different order on each side. Only one is a slot:
-- how many tiles a side really has is the station's teamSize (setSlotCount). The filled one is kept as
-- the template so a cloned slot starts from the complete art.
local function makeSide(holder: Frame): Side?
	local slots: { Frame } = {}
	for _, child in holder:GetChildren() do
		if child.Name == "PlayerHolder" and child:IsA("Frame") then
			table.insert(slots, child)
		end
	end
	local keep: Frame? = nil
	for _, slot in slots do
		local avatar = slot:FindFirstChild("Avatar")
		if avatar and avatar:IsA("GuiObject") and avatar.Visible then
			keep = slot
			break
		end
	end
	keep = keep or slots[1]
	if not keep then
		return nil
	end
	for _, slot in slots do
		if slot ~= keep then
			slot:Destroy()
		end
	end
	keep.LayoutOrder = 1
	local template = keep:Clone()
	fillTile(keep, nil)
	return { holder = holder, template = template, tiles = { keep } }
end

local function makeSeparator(label: TextLabel): Separator
	-- Written half by half rather than through ShadowText.set (the countdown reuses the collected
	-- labels), so the pin that set() would have done has to happen here: measured live, this pair's
	-- shadow box was a third of its text's, which TextScaled turns into two different font sizes.
	ShadowText.pin(label)
	local labels: { TextLabel } = { label }
	for _, d in label:GetDescendants() do
		if d:IsA("TextLabel") then
			table.insert(labels, d)
		end
	end
	return { root = label, labels = labels }
end

-- The TopFrame is one horizontal list: side, separator, side, separator, side…
local function setTeamCount(n: number)
	while #sides > n do
		local side = table.remove(sides)
		if side then
			side.holder:Destroy()
		end
		table.remove(drawn)
	end
	while #sides < n do
		local holder = sideTemplate:Clone()
		holder.Parent = topFrame
		local side = makeSide(holder)
		if not side then
			holder:Destroy()
			break
		end
		table.insert(sides, side)
		table.insert(drawn, {})
	end
	while #separators > math.max(#sides - 1, 0) do
		local sep = table.remove(separators)
		if sep then
			sep.root:Destroy()
		end
	end
	while #separators < #sides - 1 do
		local label = separatorTemplate:Clone()
		label.Parent = topFrame
		table.insert(separators, makeSeparator(label))
	end
	for i, side in sides do
		side.holder.LayoutOrder = (i - 1) * 2
	end
	for i, sep in separators do
		sep.root.LayoutOrder = (i - 1) * 2 + 1
	end
end

local function paintSide(index: number, members: { number }, teamSize: number, silent: boolean)
	local side = sides[index]
	if not side then
		return
	end
	setSlotCount(side, teamSize)
	local before = drawn[index] or {}
	local after: { number } = {}
	for i, tile in side.tiles do
		local uid = members[i] or 0
		after[i] = uid
		-- Painted every time, not only on a change: `drawn` is cleared when the card hides but the tiles
		-- keep whoever they were last showing, so an empty slot the diff calls "unchanged" would still be
		-- wearing the last opponent's avatar. The diff decides the pop and the chirp, never the content.
		fillTile(tile, uid)
		if uid ~= (before[i] or 0) then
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
	drawn[index] = after
end

-- The station this player is standing in, plus which pad is theirs. The pads they are NOT on are the
-- ones the card draws opposite them, walked in ring order from their own so they always sit leftmost.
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

-- Ambient life on whichever button is up. Both sections wear the same authored `Equip` ramp (rot 90),
-- so the highlight slides ALONG it while a few degrees of swing rock it side to side — deliberately on
-- a different period, or the two retrace one path and the button reads as a looping GIF. Small numbers:
-- UIGradient does not tile, and a big slide drags the ramp's flat end across a button this short.
local SHINE = { amount = 0.18, period = 2.4 }
local SWIRL = { arc = 14, period = 3.7 }
local shineStop: { [GuiObject]: () -> () } = {}

-- Started and stopped WITH the section: a tween on a hidden card is invisible work, and UIAnim's loops
-- hold their instance alive until stopped.
local function setShine(node: GuiObject?, on: boolean)
	if not node then
		return
	end
	local stop = shineStop[node]
	if on == (stop ~= nil) then
		return
	end
	if stop then
		stop()
		shineStop[node] = nil
		return
	end
	local ramps: { UIGradient } = {}
	for _, d in node:GetDescendants() do
		if d:IsA("UIGradient") and d.Name == "Equip" then
			table.insert(ramps, d)
		end
	end
	if #ramps == 0 then
		return -- nothing authored to animate; leave the art alone
	end
	local slide, swing = UIAnim.shine(ramps, SHINE), UIAnim.swirl(ramps, SWIRL)
	shineStop[node] = function()
		slide()
		swing()
	end
end

-- Only the ARRIVING section is animated; the leaving one goes at once. Both are UIListLayout children
-- and the two of them plus the roster overflow the card, so a fade-out would have them share the slot
-- for the length of it. Fading rather than popping for the same family of reason: a UIScale changes
-- AbsoluteSize, which the layout re-measures, so a spring on Start would wobble the roster above it.
local function swapSection(node: GuiObject?, on: boolean, punch: GuiObject?)
	if not node or node.Visible == on then
		return
	end
	setShine(node, on)
	if not on then
		node.Visible = false
		return
	end
	UIAnim.fadeTree(node, 1, 0)
	node.Visible = true
	UIAnim.fadeTree(node, 0, SWAP_FADE)
	-- The punch lands on a DESCENDANT, never the layout child itself — same measuring problem.
	if punch then
		UIAnim.punch(punch, SWAP_PUNCH)
	end
end

-- One press starts the station, so the button confirms YOUR press rather than counting votes: a
-- fraction here would say the countdown is waiting on people it isn't waiting on.
local function paintStart(open: boolean, ready: number, _total: number, mine: boolean)
	startOpen = open
	swapSection(startFrame, open, startTitle)
	swapSection(inviteSection, not open)
	if not startTitle then
		return
	end
	local label = if mine or ready > 0 then READY_WORD else startText
	if startTitle.Text ~= label then
		startTitle.Text = label
	end
end

local function stopCountdownCue()
	if countdownCue then
		countdownCue:Stop()
		countdownCue:Destroy()
		countdownCue = nil
	end
end

local function show(silent: boolean)
	showing = true
	-- Re-armed explicitly: hide() stops the loops without touching Visible, so swapSection would see
	-- the section already in the state it wants and never restart them.
	setShine(if startOpen then startFrame else inviteSection, true)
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
	setShine(startFrame, false)
	setShine(inviteSection, false)
	stopCountdownCue()
	table.clear(drawn)
	UIAnim.sinkOut(card, 40)
	UiSound.play(UiSound.CLOSE, 0.4)
end

local function onSnapshot(snap: any)
	if type(snap) ~= "table" then
		return
	end
	local info, myPad = myStation(snap)
	if not info then
		hide()
		return
	end

	local pads = info.pads or {}
	local teamCount = math.max(tonumber(info.teamCount) or 1, 1)
	local teamSize = math.max(tonumber(info.teamSize) or 1, 1)
	local first = not showing

	setTeamCount(teamCount)
	applySize(teamSize * teamCount, math.max(teamCount - 1, 0))
	for i = 1, #sides do
		local padIndex = ((myPad - 1 + i - 1) % teamCount) + 1
		paintSide(i, pads[padIndex] or {}, teamSize, first)
	end

	local readySet = info.ready
	paintStart(
		info.startOpen == true,
		tonumber(info.readyCount) or 0,
		tonumber(info.count) or 0,
		type(readySet) == "table" and readySet[player.UserId] == true
	)

	local countdown = tonumber(info.countdown)
	for _, sep in separators do
		for _, label in sep.labels do
			label.Text = if countdown then tostring(countdown) else vsText
		end
	end
	-- Both timers land in `countdown`, but only the full-house one is the match actually starting; the
	-- wait timer can still run out of seats to fill. Cueing on that would fire the start sting a minute
	-- early, every time someone stepped on a second pad.
	local starting = countdown ~= nil and info.starting == true
	if starting and not counting then
		counting = true
		countdownCue = UiSound.play(CUE_FULL, 0.5)
	elseif not starting then
		counting = false
		stopCountdownCue()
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
	local found = hud and hud:FindFirstChild("QueueCard", true) -- nested under LobbyHUD.Main
	local top = found and found:FindFirstChild("TopFrame")
	if not (found and top) then
		warn("[VsHudController] LobbyHUD.QueueCard/TopFrame missing; queue card disabled")
		return
	end
	card = found :: Frame
	topFrame = top :: Frame
	aspect = card:FindFirstChildOfClass("UIAspectRatioConstraint")
	card.Visible = false
	-- The card sizes ITSELF and folds the slider into that size, so UI.autoScale's binding on it would
	-- apply the same multiplier a second time (and re-home a frame riseIn is moving).
	HudScale.releaseAutoAncestors(card)

	local mine = topFrame:FindFirstChild("YourTeamHolder")
	local other = topFrame:FindFirstChild("OtherTeamHolder")
	-- The VS in the middle doubles as the countdown, so keep what the designer wrote to put back.
	local vs = topFrame:FindFirstChild("Txt[Shadow]")
	if not (mine and other and vs and vs:IsA("TextLabel")) then
		warn("[VsHudController] QueueCard.TopFrame is missing a team holder or the VS label; queue card disabled")
		card = nil :: any
		return
	end
	-- Cloned before anything touches them: a 1v1v1 card DESTROYS the extra sides when the player walks
	-- onto a 1v1 pad, and these are the only copies left to rebuild them from.
	sideTemplate = (other :: Frame):Clone()
	separatorTemplate = vs:Clone()
	vsText = vs.Text

	for _, holder in { mine, other } do
		local side = makeSide(holder :: Frame)
		if not side then
			warn(string.format("[VsHudController] QueueCard.TopFrame.%s.PlayerHolder missing; queue card disabled", holder.Name))
			card = nil :: any
			return
		end
		table.insert(sides, side)
		table.insert(drawn, {})
	end
	table.insert(separators, makeSeparator(vs))

	local start = card:FindFirstChild("Start")
	startFrame = start :: GuiObject?
	startButton = start and start:FindFirstChild("Main") :: GuiButton?
	startTitle = start and start:FindFirstChild("Title") :: TextLabel?
	if startTitle then
		startText = startTitle.Text -- the designer's word, not one of ours
	end
	if not startButton then
		warn("[VsHudController] QueueCard.Start.Main missing; the station can only start on its own timer")
	end

	inviteSection = card:FindFirstChild("InviteFriends") :: GuiObject?
	if inviteSection then
		local invite = (inviteSection :: Instance):FindFirstChild("Invite")
		local main = invite and invite:FindFirstChild("Main") :: GuiButton?
		if main then
			UIAnim.bindButton(main, { target = invite :: GuiObject })
			main.Activated:Connect(function()
				UiSound.play(UiSound.OPEN, 0.45)
				-- Roblox's own invite prompt, NOT our panel: standing on a pad, the useful invite is to a
				-- friend who isn't here yet, and our panel can only reach people already in this server.
				-- The LaunchData rides along, so accepting lands them in this party (and, when Roblox can
				-- route it, in this server).
				Import("PartyController").promptInvite()
			end)
		else
			warn("[VsHudController] QueueCard.InviteFriends.Invite.Main missing; the banner can't open the panel")
		end
	end
	-- Neither section is trusted to start in the right state: the art ships both visible so the designer
	-- can see them, and the first snapshot is what decides. Recruiting is the honest opening state — a
	-- station you just stepped onto has nobody to race yet.
	if startFrame then
		startFrame.Visible = false
	end
	if inviteSection then
		inviteSection.Visible = true
	end
	resize()
end

function VsHudController:Start()
	if not card then
		return
	end
	if startButton then
		UIAnim.bindButton(startButton)
		startButton.Activated:Connect(function()
			-- Recruiting lives on the InviteFriends banner now; this button only ever votes. It is not
			-- even on screen while the station is closed, so a press here IS a ready-check.
			if not startOpen then
				return
			end
			-- No local echo: the vote is a toggle the SERVER owns, and it comes back on the next
			-- snapshot (~a poll away) with everyone else's in it.
			UiSound.play(UiSound.TICK, 0.4, 1.25)
			Network:FireServer("QueueStartRequest")
		end)
	end
	-- The server drops you from the queue the moment a match claims you, so the snapshot hides this
	-- anyway — but the card must never survive INTO a match, and that is one dropped broadcast away.
	player:GetAttributeChangedSignal("MatchId"):Connect(function()
		local matchId = player:GetAttribute("MatchId")
		if showing and MatchLayer.isMatch(matchId) then
			hide()
		end
	end)
	workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
		if showing then
			resize()
		end
	end)
	-- Unconditional, unlike the viewport: a slider moved while the card is down has to be in the size it
	-- comes back up at, and the next show() does not re-measure on its own.
	HudScale.onGroupChanged(resize)
	InputMode.changed(resize)

	-- QueueSnapshot is created lazily by LobbyQueueService, which only runs on the hub. On a reserved
	-- match server it never appears, so this is bounded AND off the Start thread: the loader runs every
	-- Start in one chain, so waiting here for a remote that is never coming charged the whole boot 20
	-- seconds (both waits) on exactly the servers that can least afford it — the ones where a race is
	-- already being built while the client dresses.
	task.spawn(function()
		local events = ReplicatedStorage:WaitForChild("Events", 10)
		local remote = events and events:WaitForChild("QueueSnapshot", 10)
		if not remote then
			return
		end
		(remote :: RemoteEvent).OnClientEvent:Connect(onSnapshot)

		-- Standing on a full pad seats you nowhere, and a pad that ignores you reads as broken. The
		-- server says this once per arrival, so it needs no debounce here.
		local padFull = events:FindFirstChild("QueuePadFull")
		if padFull and padFull:IsA("RemoteEvent") then
			padFull.OnClientEvent:Connect(function()
				Notice.fail(NoticeConfig.Text.PadFull, { icon = IconConfig.LOCK })
			end)
		end
	end)
end

return VsHudController
