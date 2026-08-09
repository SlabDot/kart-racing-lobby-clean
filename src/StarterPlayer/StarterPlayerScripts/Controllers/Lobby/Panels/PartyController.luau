--@title: PartyController
--[[@description:
	Drives every party roster in the lobby: the horizontal strip beside the PLAY button
	(LobbyHUD.PartyStrip) and the vertical rail down the side of the Play picker
	(ModalUI.GamemodeHolder.PartyRail). Both are the same widget — a PlayerViewer circle that is always
	you, then one avatar circle per other member, then a single (+) invite while the party has room —
	so they share one paint. (+) opens the Invite Friends panel (InviteFriendsController), which owns
	both invite routes from there. Incoming in-server invites show the shared Accept/Decline popup
	(Shared/RequestPrompt). Reads PartyState to repaint. Missing GUI disables it.

	Owns the client's party state: getState/observe are how everything else reads it, and
	leave/kick/promote are the only places the roster remotes are named.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local Controllers = script:FindFirstAncestor("Controllers")
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))
local PadHint = require(Controllers:WaitForChild("Shared"):WaitForChild("PadHint"))
local RequestPrompt = require(Controllers:WaitForChild("Shared"):WaitForChild("RequestPrompt"))
local Notice = require(Controllers:WaitForChild("Shared"):WaitForChild("Notice"))

local PartyController = {}

local player = Players.LocalPlayer

local DEFAULT_MAX = 5 -- until the first PartyState lands (mirrors PartyService.MAX_PARTY)

type Roster = {
	you: GuiObject?, -- PlayerViewer frame; your headshot fills its MainCircle
	slots: { ImageButton },
	-- A widget authoring ONE circle (PartyStrip.AddPlayer) grows the rest from it on demand; a widget
	-- authoring the full run (PartyRail.Add1..N) leaves this nil and just uses what's there.
	template: ImageButton?,
}

local rosters: { Roster } = {}
local slotEmpty: { [ImageButton]: boolean } = {}
local currentMax = DEFAULT_MAX
-- Last state painted, so a roster that binds after one has landed doesn't sit empty until the next.
local members: { number } = { player.UserId }

local leaderId = player.UserId -- whose party we're in (defaults to our own)

local observers: { () -> () } = {}

local function headshotUrl(userId: number): string
	return `rbxthumb://type=AvatarHeadShot&id={userId}&w=150&h=150`
end

-- The avatar fills the styled MainCircle when the host has one (the PlayerViewer), else the host
-- itself (the (+) member slots). It takes the place of the design's empty ViewportFrame: a headshot
-- thumbnail is already a flat image, so there is no 3D view here to render into.
local function ensureHeadshot(host: GuiObject): ImageLabel
	local circle = host:FindFirstChild("MainCircle")
	local target = if circle and circle:IsA("GuiObject") then circle else host
	local viewport = target:FindFirstChildWhichIsA("ViewportFrame")
	if viewport then
		viewport.Visible = false
	end
	local img = target:FindFirstChild("Headshot") :: ImageLabel?
	if not img then
		img = Instance.new("ImageLabel")
		img.Name = "Headshot"
		img.BackgroundTransparency = 1
		img.AnchorPoint = Vector2.new(0.5, 0.5)
		img.Position = UDim2.fromScale(0.5, 0.5)
		img.Size = UDim2.fromScale(1, 1)
		img.ScaleType = Enum.ScaleType.Crop
		img.ZIndex = 5
		-- Rounds ITSELF, always. MainCircle's ClipsDescendants only clips to the rectangle, so relying
		-- on the host left a square avatar sitting over the round disc.
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = img
		img.Parent = target
	end
	return img
end

-- One Triangle badge PER ROSTER, on that roster's first (+) circle. Per-roster rather than one
-- globally: the lobby strip and the rail down the side of the Play picker are two separate rosters and
-- are never on screen together, so a single shared badge went to whichever bound first (the strip) and
-- left the picker's rail unmarked. Within ONE roster it still stays a single glyph — several (+) circles
-- all opening the same panel would read as several different shortcuts.
local padSlot: { [Instance]: ImageButton } = {} -- roster root -> the badged slot
local padDetach: { [Instance]: () -> () } = {}

-- Which roster a slot belongs to. inviteSlot/fillSlot are called per SLOT and have no roster to hand,
-- and the roster list is a handful of entries, so a scan is cheaper than threading it through.
local function rosterRootOf(slot: ImageButton): Instance?
	for _, roster in rosters do
		if table.find(roster.slots, slot) then
			return (roster.slots[1] :: Instance).Parent
		end
	end
	return nil
end

local function claimPadHint(slot: ImageButton)
	local root = rosterRootOf(slot)
	if not root or padSlot[root] ~= nil then
		return -- this roster's first (+) keeps it until it fills
	end
	padSlot[root] = slot
	padDetach[root] = PadHint.attach(slot, Enum.KeyCode.ButtonY, { scale = 0.46 })
end

local function releasePadHint(slot: ImageButton)
	local root = rosterRootOf(slot)
	if not root or padSlot[root] ~= slot then
		return
	end
	local detach = padDetach[root]
	if detach then
		detach()
	end
	padSlot[root], padDetach[root] = nil, nil
end

local function fillSlot(slot: ImageButton, userId: number)
	local img = ensureHeadshot(slot)
	img.Image = headshotUrl(userId)
	img.Visible = true
	local icon = slot:FindFirstChild("AddIcon")
	if icon and icon:IsA("GuiObject") then
		icon.Visible = false
	end
	slotEmpty[slot] = false
	releasePadHint(slot)
end

-- The lone (+) invite slot: no headshot, the authored AddIcon shows through.
local function inviteSlot(slot: ImageButton)
	local img = slot:FindFirstChild("Headshot")
	if img and img:IsA("GuiObject") then
		img.Visible = false
	end
	local icon = slot:FindFirstChild("AddIcon")
	if icon and icon:IsA("GuiObject") then
		icon.Visible = true
	end
	slotEmpty[slot] = true
	claimPadHint(slot)
end

local bindSlot: (slot: ImageButton) -> () -- assigned below: it needs `invite`

local function slotAt(roster: Roster, index: number): ImageButton?
	local existing = roster.slots[index]
	if existing then
		return existing
	end
	local template = roster.template
	if not template then
		return nil
	end
	local clone = template:Clone()
	clone.Name = `{template.Name}{index}`
	clone.LayoutOrder = index -- the strip sorts by LayoutOrder, and the PlayerViewer is 0
	clone.Parent = template.Parent
	roster.slots[index] = clone
	bindSlot(clone)
	return clone
end

local function paintRoster(roster: Roster, others: { number })
	if roster.you then
		ensureHeadshot(roster.you).Image = headshotUrl(player.UserId)
	end

	-- You + one avatar circle per other member + a single (+) while there's room — never more
	-- than currentMax circles total (you count as one), so a full party is all avatars, no (+).
	local memberCap = if roster.template then currentMax - 1 else math.min(currentMax - 1, #roster.slots)
	local used = 0
	for _, uid in others do
		if used >= memberCap then
			break
		end
		local slot = slotAt(roster, used + 1)
		if not slot then
			break
		end
		used += 1
		slot.Visible = true
		fillSlot(slot, uid)
	end
	if used < memberCap and 1 + #others < currentMax then
		local slot = slotAt(roster, used + 1)
		if slot then
			used += 1
			slot.Visible = true
			inviteSlot(slot)
		end
	end
	for i = used + 1, #roster.slots do
		roster.slots[i].Visible = false
	end
end

local function paint()
	local others: { number } = {}
	for _, uid in members do
		if uid ~= player.UserId then
			table.insert(others, uid)
		end
	end
	for _, roster in rosters do
		paintRoster(roster, others)
	end
end

local function onPartyState(payload: any)
	if type(payload) ~= "table" then
		return
	end
	leaderId = if typeof(payload.leaderId) == "number" then payload.leaderId else player.UserId
	if typeof(payload.max) == "number" then
		currentMax = payload.max
	end
	local list: { number } = {}
	if type(payload.members) == "table" then
		for _, m in payload.members do
			if type(m) == "table" and typeof(m.userId) == "number" then
				table.insert(list, m.userId)
			end
		end
	end
	members = list
	paint()
	for _, fn in observers do
		task.spawn(fn)
	end
end

-- The roster as everything outside this file sees it. `members` always leads with the leader when a
-- party exists and is just us otherwise, so a caller can index it as party seats.
function PartyController.getState(): { leaderId: number, members: { number }, max: number }
	local list = table.clone(members)
	if #list == 0 then
		list = { player.UserId }
	end
	return { leaderId = leaderId, members = list, max = currentMax }
end

function PartyController.isLeader(): boolean
	return leaderId == player.UserId
end

-- A party of one is nobody's party: the strip shows you alone either way, so "in a party" is what
-- gates Leave, Kick and Promote rather than the existence of a leader.
function PartyController.inParty(): boolean
	return #members > 1
end

function PartyController.leave()
	if PartyController.inParty() then
		Network:FireServer("PartyLeaveRequest")
	end
end

function PartyController.kick(userId: number)
	if PartyController.isLeader() and userId ~= player.UserId then
		Network:FireServer("PartyKickRequest", { targetUserId = userId })
	end
end

function PartyController.promote(userId: number)
	if PartyController.isLeader() and userId ~= player.UserId then
		Network:FireServer("PartyPromoteRequest", { targetUserId = userId })
	end
end

function PartyController.observe(fn: () -> ()): () -> ()
	table.insert(observers, fn)
	return function()
		local i = table.find(observers, fn)
		if i then
			table.remove(observers, i)
		end
	end
end

local function onInvited(payload: any)
	if type(payload) ~= "table" or typeof(payload.fromUserId) ~= "number" then
		return
	end
	local fromUserId = payload.fromUserId
	RequestPrompt.show({
		text = `{payload.fromName or "A player"} invited you to their party`,
		ttl = 20,
		accept = "Join",
		respond = function(accept)
			Network:FireServer("PartyInviteResponse", { fromUserId = fromUserId, accept = accept })
		end,
	})
end

local function invite()
	-- Lazy: InviteFriendsController reads our state, so requiring it at the top would be a cycle.
	require(script.Parent:WaitForChild("InviteFriendsController")).Open()
end

function bindSlot(slot: ImageButton)
	UIAnim.bindButton(slot)
	slot.Activated:Connect(function()
		if slotEmpty[slot] then
			invite()
		end
	end)
end

-- One roster per authored widget. The two differ only in the direction their UIListLayout runs, so
-- nothing below cares which it is holding.
local function addRoster(root: Instance): Roster?
	local slots: { ImageButton } = {}
	for i = 1, 8 do
		local s = root:FindFirstChild("Add" .. i)
		if s and s:IsA("ImageButton") then
			table.insert(slots, s)
		end
	end
	local template: ImageButton? = nil
	if #slots == 0 then
		local single = root:FindFirstChild("AddPlayer")
		if single and single:IsA("ImageButton") then
			template = single
			table.insert(slots, single)
		end
	end
	local you = root:FindFirstChild("PlayerViewer") :: GuiObject?
	if #slots == 0 and not you then
		return nil
	end
	for _, slot in slots do
		bindSlot(slot)
	end
	local roster: Roster = { you = you, slots = slots, template = template }
	table.insert(rosters, roster)
	return roster
end

function PartyController:Init()
	player:WaitForChild("PlayerGui")
	local gui = UI.wait("LobbyHUD", 10) -- the party dock is merged into LobbyHUD now
	local strip = gui and gui:FindFirstChild("PartyStrip", true)
	if strip then
		addRoster(strip)
	else
		warn("[PartyController] LobbyHUD.PartyStrip missing; party strip disabled")
	end

	-- The vertical rail down the side of the Play picker. Its own widget rather than a re-parent of
	-- the strip: the picker hides the whole lobby HUD while it is up (PlayMenuController's focus), and
	-- the rail rides the panel's open/close animation because it lives inside it.
	local picker = UI.wait("GamemodeHolder", 10)
	local rail = picker and picker:FindFirstChild("PartyRail", true)
	if rail then
		addRoster(rail)
	end

	paint()
end

function PartyController:Start()
	if #rosters == 0 then
		return
	end
	Network.OnClientEvent("PartyState"):Connect(onPartyState)
	Network.OnClientEvent("PartyInvited"):Connect(onInvited)
	-- Being removed is otherwise indistinguishable from the leader disbanding: both arrive as a
	-- PartyState that says you're solo.
	Network.OnClientEvent("PartyKicked"):Connect(function(payload)
		local by = if type(payload) == "table" then payload.byName else nil
		Notice.fail(`{by or "The leader"} removed you from the party`)
	end)
end

return PartyController
