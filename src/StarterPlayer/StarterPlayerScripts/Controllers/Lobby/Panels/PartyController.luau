--@title: PartyController
--[[@description:
	Drives every party roster in the lobby: the horizontal strip beside the PLAY button
	(LobbyHUD.PartyStrip) and the vertical rail down the side of the Play picker
	(ModalUI.GamemodeHolder.PartyRail). Both are the same widget — a PlayerViewer circle that is always
	you, then one avatar circle per other member, then a single (+) invite while the party has room —
	so they share one paint. Every filled circle opens that player's profile card (your own included —
	the world hover never targets self). (+) opens the Invite Friends panel (InviteFriendsController),
	which owns both invite routes from there. Incoming in-server invites show the shared Accept/Decline popup
	(Shared/RequestPrompt). Reads PartyState to repaint. Missing GUI disables it.

	Owns the client's party state: getState/observe are how everything else reads it, canInvite is the
	client's read of who is reachable, and leave/kick/promote are the only places the roster remotes
	are named. Every answer the server gives an invite (PartyInviteResult) becomes a toast here, so no
	other screen has to describe a refusal it cannot see the reason for.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SocialService = game:GetService("SocialService")

local Network = require(ReplicatedStorage.Scripts.Network)
local Zones = require(ReplicatedStorage.Scripts.Zones)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)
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
local slotUser: { [ImageButton]: number } = {} -- who a filled circle shows, so pressing it opens their card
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
	slotUser[slot] = userId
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
	slotUser[slot] = nil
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

-- The invite prompt this file currently owns, or nil. RequestPrompt is shared with 1v1 challenges and
-- shows one question at a time, so "hide the invite" has to know the frame is still ours — a duel
-- prompt that replaced ours must not be dismissed by our news. Identity, not a boolean: the replaced
-- request's own respond runs during show(), and it compares against whoever owns the frame now.
local liveInvite: ((accept: boolean, pressed: boolean) -> ())? = nil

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
	-- Landing in a party retires any invite still on screen. Nobody can invite someone already in a
	-- party, but an invite that arrived BEFORE we joined keeps its popup, and answering it would move
	-- us out of the party we are looking at. The server drops those too; this is the half the player
	-- can see. Not RequestPrompt.hide() unconditionally — the frame may since have gone to a 1v1.
	if #list > 1 and liveInvite then
		liveInvite = nil
		RequestPrompt.hide()
	end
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

-- For "only <name> can start the queue". Nil when we lead, or when the leader isn't resolvable.
function PartyController.leaderName(): string?
	if leaderId == player.UserId then
		return nil
	end
	local leader = Players:GetPlayerByUserId(leaderId)
	return if leader then leader.DisplayName else nil
end

-- The `why` vocabulary, shared with the server (PartyService.busyWhy sends these codes) and with the
-- Play menu, so one player being unavailable is described the same way wherever it is reported.
local ZONE_WHY: { [string]: string } = {
	[Zones.Zone.Match] = "match",
	[Zones.Zone.Spectate] = "spectate",
	[Zones.Zone.Training] = "training",
	[Zones.Zone.Queue] = "pad",
}
local WHY_LINE: { [string]: string } = {
	match = "in a match",
	spectate = "spectating",
	training = "in training",
	pad = "on a queue pad",
	queue = "in the queue",
	away = "not in this server",
}

-- Why this player is unavailable, or nil. The client can only see the Zone attribute — a Play-menu
-- ticket and a pad commitment do not replicate — so the server always has the final say. An absent
-- Zone reads as free: the attribute lands a moment after the player does.
function PartyController.busyWhy(userId: number): string?
	local other = Players:GetPlayerByUserId(userId)
	if not other then
		return "away"
	end
	local zone = other:GetAttribute(Zones.ATTR)
	return if type(zone) == "string" then ZONE_WHY[zone] else nil
end

-- "in a match". Fits `{name} is {busyLine(why)}` and `You're {busyLine(why)}`.
function PartyController.busyLine(why: string?): string
	return NoticeConfig.Reason.Busy[tostring(why)] or "busy right now"
end

-- Someone the party could actually take right now: free, not already aboard, and with a seat left.
-- Only spares the player a button whose answer is already known; the server decides for real.
function PartyController.canInvite(userId: number): boolean
	if userId == player.UserId or table.find(members, userId) or #members >= currentMax then
		return false
	end
	return PartyController.busyWhy(userId) == nil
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

-- Roblox's OWN invite, aimed at a friend who isn't in this server — there is no Player here to send a
-- PartyInviteRequest at. `targetUserId` names one person via ExperienceInviteOptions.InviteUser;
-- omitting it opens Roblox's friend picker, which is what a bare "Invite" button wants.
--
-- The LaunchData is the whole point: PartyService reads "party=<leaderId>" on the joiner and drops
-- them straight into this party. Roblox routes an accepted invite to the SENDER'S server when it can,
-- so it usually lands them next to us; when it doesn't, the joiner is told rather than left wondering.
--
-- Lives here rather than in the panel because it reads party state and two screens now fire it: the
-- panel's rows and the queue card's Invite banner.
-- Yields on the permission check, so it always runs on its own thread.
function PartyController.promptInvite(targetUserId: number?, name: string?)
	local leaderId = PartyController.getState().leaderId
	task.spawn(function()
		if targetUserId then
			-- Roblox refuses some recipients outright (privacy settings, already in this server,
			-- platform limits). Asking first turns a prompt that silently never appears into an answer.
			local okCan, can = pcall(function()
				return SocialService:CanSendGameInviteAsync(player, targetUserId)
			end)
			if okCan and can == false then
				Notice.fail(NoticeConfig.fill(NoticeConfig.Say.CantInvite, { who = name or "them" }), {
					icon = `rbxthumb://type=AvatarHeadShot&id={targetUserId}&w=150&h=150`,
				})
				return
			end
		end
		local ok = pcall(function()
			local options = Instance.new("ExperienceInviteOptions")
			pcall(function()
				options.LaunchData = "party=" .. tostring(leaderId)
			end)
			if targetUserId then
				options.InviteUser = targetUserId
			end
			SocialService:PromptGameInvite(player, options)
		end)
		if not ok then
			-- Worst case fall back to the plain picker: an invite the player can still complete beats a
			-- button that did nothing because one option failed to apply.
			pcall(function()
				SocialService:PromptGameInvite(player)
			end)
		end
	end)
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
	-- `ignored` is the prompt answering for the player (a lapsed TTL, a newer request taking the
	-- frame). The server counts presses toward its cut-off, so silence must not be what bans a sender
	-- from ever inviting us again.
	local mine
	mine = function(accept: boolean, pressed: boolean)
		if liveInvite == mine then
			liveInvite = nil
		end
		Network:FireServer("PartyInviteResponse", {
			fromUserId = fromUserId,
			accept = accept,
			ignored = not pressed,
		})
	end
	liveInvite = mine
	RequestPrompt.show({
		text = `{payload.fromName or "A player"} invited you to their party`,
		ttl = 20,
		accept = "Join",
		respond = mine,
	})
end

-- Mashing Invite answers "pending" every time, and the same news twice is noise. A state repeated
-- inside this window is dropped, so one interaction is one toast however many presses it took.
local RESULT_REPEAT = 5
local lastResult: { [string]: number } = {}

local RESULT_ICON: { [string]: string } = {
	full = IconConfig.LOCK,
	blocked = IconConfig.LOCK,
	cooldown = IconConfig.HOURGLASS,
	toomany = IconConfig.HOURGLASS,
	pending = IconConfig.HOURGLASS,
}

-- The server's answer to an invite, in either direction. `name` is whoever the answer is about.
local function onInviteResult(payload: any)
	if type(payload) ~= "table" or typeof(payload.state) ~= "string" then
		return
	end
	local state = payload.state
	-- "That player" rather than "They": the server omits the name on the paths where it has nobody to
	-- name, and every line below has to still read as a sentence when it does.
	local who = if typeof(payload.name) == "string" then payload.name else "That player"
	local max = if typeof(payload.max) == "number" then payload.max else currentMax
	local what = PartyController.busyLine(payload.why)

	-- Success is SILENT. The player just pressed the button and the button's own receipt says so; a
	-- toast on top of that is the loudest thing on screen saying the least. `joined` is the exception —
	-- it lands whenever the other side answers, which may be long after they looked away.
	if state == "sent" then
		return
	end

	local line: string?
	if state == "joined" then
		line = `{who} joined the party`
	elseif state == "declined" then
		line = `{who} declined your invite`
	elseif state == "ignored" then
		line = `{who} didn't answer`
	elseif state == "full" then
		line = `Your party is full ({max} max)`
	elseif state == "lost" then
		line = "That party filled up"
	elseif state == "already" then
		line = `{who} is already in your party`
	elseif state == "theirs" then
		line = `{who} is in another party`
	elseif state == "busy" then
		line = `{who} is {what}`
	elseif state == "youBusy" then
		line = `You're {what}`
	elseif state == "pending" then
		line = `{who} already has your invite`
	elseif state == "cooldown" then
		line = `Wait before inviting {who} again`
	elseif state == "blocked" then
		line = `{who} isn't accepting your invites`
	elseif state == "toomany" then
		line = "Too many invites out — wait for a reply"
	elseif state == "gone" then
		line = `{who} isn't in this server`
	end
	if not line then
		return
	end

	-- Deduped on the LINE, not the state: two refusals that say the same thing are the same news
	-- however they were reached, and mashing a button must not stack them.
	if os.clock() - (lastResult[line] or -math.huge) < RESULT_REPEAT then
		return
	end
	lastResult[line] = os.clock()

	local icon = RESULT_ICON[state] or IconConfig.FLAG
	if state == "joined" then
		Notice.ok(line, { icon = icon })
	else
		Notice.fail(line, { icon = icon })
	end
end

local function invite()
	-- Lazy: InviteFriendsController reads our state, so requiring it at the top would be a cycle.
	require(script.Parent:WaitForChild("InviteFriendsController")).Open()
end

-- The strip is the only route to your OWN card: the world hover deliberately never targets self.
local function openProfile(userId: number)
	local other = Players:GetPlayerByUserId(userId)
	require(script.Parent:WaitForChild("PlayerProfileController")).openUserId(
		userId,
		if other then other.DisplayName else nil,
		if other then other.Name else nil
	)
end

function bindSlot(slot: ImageButton)
	UIAnim.bindButton(slot)
	slot.Activated:Connect(function()
		if slotEmpty[slot] then
			invite()
		elseif slotUser[slot] then
			openProfile(slotUser[slot])
		end
	end)
end

-- The PlayerViewer circle is authored as a plain frame, so it gets a transparent button of its own
-- rather than an input connection: bindButton's hover/press feedback only exists for a GuiButton.
local function bindYou(you: GuiObject)
	local button: GuiButton
	if you:IsA("GuiButton") then
		button = you
	else
		local overlay = Instance.new("ImageButton")
		overlay.Name = "ProfileButton"
		overlay.BackgroundTransparency = 1
		overlay.ImageTransparency = 1
		overlay.Size = UDim2.fromScale(1, 1)
		overlay.ZIndex = 10 -- over the headshot, which ensureHeadshot puts at 5
		overlay.Parent = you
		button = overlay
	end
	UIAnim.bindButton(button, { target = you })
	button.Activated:Connect(function()
		openProfile(player.UserId)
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
	if you then
		bindYou(you)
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

	-- The ranked picker authors the same rail, for the same reason the picker's is its own widget.
	local ranked = UI.wait("RankedHolder", 10)
	local rankedRail = ranked and ranked:FindFirstChild("PartyRail", true)
	if rankedRail then
		addRoster(rankedRail)
	end

	paint()
end

-- Connected even with no roster art bound: paint() over zero rosters is a no-op, and a missing strip
-- used to take the invite popup and every party answer down with it — the party still exists on the
-- server, so the player was in one with no way to see it or leave it.
function PartyController:Start()
	Network.onClient("PartyState", onPartyState)
	Network.onClient("PartyInvited", onInvited)
	Network.onClient("PartyInviteResult", onInviteResult)
	-- The hello. A player who arrives on a "party=" invite link is put in the party during their own
	-- PlayerAdded, seconds before this file exists, so the PartyState announcing it lands on nobody —
	-- they were in a party the server knew about and their screen didn't. Asking is what closes that.
	-- Off the Start thread: Network resolves a remote by WaitForChild, and the boot must not be able to
	-- hang on a service that failed to Init.
	task.spawn(function()
		Network:FireServer("PartyStateRequest")
	end)
	-- Being removed is otherwise indistinguishable from the leader disbanding: both arrive as a
	-- PartyState that says you're solo.
	Network.onClient("PartyKicked", function(payload)
		local by = if type(payload) == "table" then payload.byName else nil
		Notice.fail(NoticeConfig.fill(NoticeConfig.Say.RemovedYou, { who = by or "The leader" }), { icon = IconConfig.FLAG })
	end)
end

return PartyController
