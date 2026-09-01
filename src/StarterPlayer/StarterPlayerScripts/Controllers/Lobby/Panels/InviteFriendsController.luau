--@title: InviteFriendsController
--[[@description:
	The authored StarterGui.ModalUI.InviteFriends panel — what the party (+) opens. Three tabs
	(All / Friends / In Lobby) over one card grid, a search box, and the live party roster (YourParty)
	down the side. Two authored card looks, and which one a row gets says what can be done with it:
	`UserNormal` (Invite + Challenge) for someone in THIS server — PartyInviteRequest and a 1v1 both
	reach them — and `UserFriend` (Invite alone) for a friend who is elsewhere or offline, who has no
	Player to point at, so their Invite goes out through Roblox's native prompt aimed AT THEM
	(ExperienceInviteOptions.InviteUser) carrying the same "party=<leaderId>" LaunchData.

	The party rail is where a party is EDITED: each occupied seat carries Kick + Promote (leader only),
	and your own seat carries Leave. All three go out through PartyController, which owns party state —
	this only paints it.

	Rows rank by how reachable someone is: in this server, then online elsewhere
	(GetFriendsOnlineAsync), then a few offline (one page of GetFriendsAsync). Capped at MAX_ROWS —
	the search box filters the full set, so the cap costs reach, not access.
]]

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local Zones = require(ReplicatedStorage.Scripts.Zones)
local DisplayName = require(ReplicatedStorage.Scripts.DisplayName)
local PlayerCard = require(ReplicatedStorage.Scripts.PlayerCard)
local Log = require(ReplicatedStorage.Scripts.Log)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UI = require(SharedUI:WaitForChild("UI"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local Conns = require(SharedUI:WaitForChild("Conns"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local PartyController = require(script.Parent:WaitForChild("PartyController"))

local InviteFriendsController = {}

local MENU_ID = "InviteFriends"
local PANEL_NAME = "InviteFriends"

-- Same band as the gift picker's 55/56, one step up so the two can never tie.
local SCRIM_Z, PANEL_Z = 57, 58

-- A "panel" like the rest: opening this REPLACES whatever is under it, including the Play picker whose
-- rail carries one of the two (+) buttons that reach it. That rail is why the round trip exists —
-- `returnToPlay` remembers that we took the picker's place, so dismissing this hands it back instead of
-- dropping the player in the lobby. It is only a round trip when the player DISMISSED us; being closed
-- because another panel opened means we were replaced, and there is nothing to go back to.
local PLAY_MENU_ID = "PlayMenu"
local returnToPlay = false
local SCRIM_COLOR = Color3.fromRGB(8, 9, 14)
local SCRIM_ALPHA = 0.45

local RECEIPT_TIME = 2
local CARD_STAGGER = 0.03
-- Floor for the entrance, in CARDS, used only when the grid can't be measured yet. Past what the
-- window shows the stagger runs behind the scroll and every card is a tween per descendant, which is
-- pure cost for something nobody sees.
local FADE_ROWS = 12
-- Friends are a web call, so the list is cached and only refetched when an open finds it this stale.
local FRIENDS_TTL = 60
-- Who can actually be reached comes first, so that is what we spend the request on. Offline friends
-- are padding: one page of the friend list, not the whole 200 paged in one card at a time.
local ONLINE_LIMIT = 50 -- GetFriendsOnlineAsync caps at 200; a screenful or two is all the grid shows
local OFFLINE_ROWS = 20
-- Hard ceiling on cards drawn, applied AFTER the tier sort so what survives is the reachable end of
-- the list. Anyone cut off is still findable by typing — the search filters the full set, not this.
-- The grid is 4 wide (UIGridLayout.FillDirectionMaxCells), so this is 5 rows of it.
local MAX_ROWS = 20

-- The tabs, in the order the art lays them out. `label` is written from here because the design ships
-- all three reading "All" — the widths differ, which is what fixes each label to a button.
local TABS = {
	{ name = "Button1", label = "All", source = "all" },
	{ name = "Button2", label = "Friends", source = "friends" },
	{ name = "Button3", label = "In Lobby", source = "lobby" },
}

local player = Players.LocalPlayer

local panel: Frame?
local scrim: Frame?
local grid: ScrollingFrame?
-- The two authored card looks. WHICH ONE a row gets is the answer to "can I 1v1 them?": UserNormal
-- ships Invite + Challenge for someone in THIS server, UserFriend ships Invite alone for a friend who
-- is elsewhere, where a native prompt is all that can reach them.
local templates: { [string]: Frame } = {}
local searchBox: TextBox?
local youSlot: Frame? -- YourParty.You: always the local player, never kickable
local partySlots: { Frame } = {} -- YourParty.User seats, in authored LayoutOrder

-- One pool PER LOOK, not one list of rows: the two cards are different trees, so a row can't change
-- which one it is. Order on screen is LayoutOrder, which the fill writes across both pools.
local pools: { [string]: { Frame } } = { normal = {}, friend = {} }
local activeSource = "all"
local query = ""
-- Keyed by cloned buttons, which every refill destroys — weak, or a search that retypes a few
-- characters leaves a row of dead entries behind for the session.
local restText: { [Instance]: string } = setmetatable({}, { __mode = "k" }) :: any
local receiptToken: { [Instance]: number } = setmetatable({}, { __mode = "k" }) :: any
local receiptUntil: { [Instance]: number } = setmetatable({}, { __mode = "k" }) :: any
-- The authored caption on the Invite button, read off the template once. `Busy` replaces it per row,
-- so the word has to be remembered from somewhere that no row has overwritten.
local inviteLabel = "Invite"
local partyFull = false -- refreshed per fill; every row's button reads it

type Entry = {
	userId: number,
	displayName: string,
	username: string,
	present: boolean, -- in THIS server: the only ones a party invite or a 1v1 can reach
	online: boolean, -- signed in somewhere (Roblox presence), whether or not that is this game
}

local friends: { Entry } = {}
local friendsFetchedAt = -math.huge
local fetching = false

-- ROSTER --------------------------------------------------------------------

local function inServer(userId: number): boolean
	return Players:GetPlayerByUserId(userId) ~= nil
end

local function lobbyEntries(): { Entry }
	local out: { Entry } = {}
	for _, p in Players:GetPlayers() do
		if p ~= player then
			table.insert(out, {
				userId = p.UserId,
				displayName = p.DisplayName,
				username = p.Name,
				present = true,
				online = true,
			})
		end
	end
	return out
end

-- Two DIFFERENT endpoints, because they answer different questions and only one of them knows about
-- presence. GetFriendsAsync's `IsOnline` field reports false for everyone (verified against a real
-- 50-friend account), so it can only be trusted for WHO your friends are. Presence comes from
-- GetFriendsOnlineAsync, which is the supported call for it — GetFriendsOnline is deprecated.
--
-- Field names are read defensively: the return is documented as `{any}` with no published shape, so
-- the first row's keys are logged once rather than assumed.
local function readOnlineRow(f: any): Entry?
	local id = tonumber(f.VisitorId or f.Id or f.UserId)
	if not id then
		return nil
	end
	local user = f.UserName or f.Username or f.Name
	local shown = f.DisplayName or user
	if not (user and shown) then
		return nil
	end
	return { userId = id, displayName = shown, username = user, present = false, online = true }
end

-- Yields — never call from Init/Start directly.
local function fetchFriends()
	if fetching or os.clock() - friendsFetchedAt < FRIENDS_TTL then
		return
	end
	fetching = true

	local out: { Entry } = {}
	local seen: { [number]: boolean } = {}

	local ok, online = pcall(function()
		return player:GetFriendsOnlineAsync(ONLINE_LIMIT)
	end)
	if ok and type(online) == "table" then
		if online[1] then
			local keys = {}
			for k in pairs(online[1]) do
				table.insert(keys, tostring(k))
			end
			table.sort(keys)
			Log.printf("[InviteFriends] online row keys: %s", table.concat(keys, ", "))
		end
		for _, f in online do
			local entry = readOnlineRow(f)
			if entry and not seen[entry.userId] then
				seen[entry.userId] = true
				table.insert(out, entry)
			end
		end
	else
		warn(`[InviteFriends] GetFriendsOnlineAsync failed: {tostring(online)}`)
	end
	local onlineCount = #out

	-- Offline padding, FIRST PAGE ONLY. Paging the whole friend list was the expensive part and it
	-- bought nothing: past a couple of dozen rows nobody scrolls, they type in the search box.
	local okAll, pages = pcall(function()
		return Players:GetFriendsAsync(player.UserId)
	end)
	if okAll and pages then
		local added = 0
		for _, f in pages:GetCurrentPage() do
			if added >= OFFLINE_ROWS then
				break
			end
			if f.Id and not seen[f.Id] then
				seen[f.Id] = true
				added += 1
				table.insert(out, {
					userId = f.Id,
					displayName = f.DisplayName or f.Username,
					username = f.Username,
					present = false,
					online = false,
				})
			end
		end
	else
		warn(`[InviteFriends] GetFriendsAsync failed: {tostring(pages)}`)
	end

	friends = out
	friendsFetchedAt = os.clock() -- set even on failure, so a dead endpoint isn't hammered per open
	fetching = false
	Log.printf("[InviteFriends] friends: %d online + %d offline (offline capped at %d)",
		onlineCount, #out - onlineCount, OFFLINE_ROWS)
end

local function matchesQuery(entry: Entry): boolean
	if query == "" then
		return true
	end
	return string.find(entry.displayName:lower(), query, 1, true) ~= nil
		or string.find(entry.username:lower(), query, 1, true) ~= nil
end

-- Three tiers, most reachable first: in this server (invite + 1v1 both work), online elsewhere
-- (the native prompt reaches them now), then a few offline (the prompt becomes a notification).
local function tier(e: Entry): number
	if e.present then
		return 0
	end
	return if e.online then 1 else 2
end

-- Whoever the active tab is for, deduped by userId and ranked by tier.
local function roster(): { Entry }
	local out: { Entry } = {}
	local seen: { [number]: boolean } = {}
	-- Anyone already in the party is on the rail beside this grid; offering to invite them again is a
	-- button whose only outcome is "they're already here".
	for _, userId in PartyController.getState().members do
		seen[userId] = true
	end
	local function add(list: { Entry })
		for _, e in list do
			if not seen[e.userId] and matchesQuery(e) then
				seen[e.userId] = true
				local here = inServer(e.userId)
				table.insert(out, {
					userId = e.userId,
					displayName = e.displayName,
					username = e.username,
					present = here,
					online = e.online or here, -- being in this server IS being online
				})
			end
		end
	end
	if activeSource ~= "friends" then
		add(lobbyEntries())
	end
	if activeSource ~= "lobby" then
		add(friends)
	end
	table.sort(out, function(a, b)
		local ta, tb = tier(a), tier(b)
		if ta ~= tb then
			return ta < tb
		end
		return a.displayName:lower() < b.displayName:lower()
	end)
	if #out > MAX_ROWS then
		Log.printf("[InviteFriends] %d rows trimmed to %d (search to reach the rest)", #out, MAX_ROWS)
		for i = #out, MAX_ROWS + 1, -1 do
			out[i] = nil
		end
	end
	return out
end

-- CARDS ---------------------------------------------------------------------

-- The art ships the avatar slot already — a MainCircle holding an (unused) ViewportFrame and a flat
-- ImageLabel, named PlayerImage on some copies and ImageLabel on others. A headshot thumbnail IS a
-- flat image, so the viewport never renders and the label is what we fill.
local function avatarOf(circle: GuiObject): ImageLabel?
	local img = circle:FindFirstChild("PlayerImage") or circle:FindFirstChild("ImageLabel")
	return if img and img:IsA("ImageLabel") then img else nil
end

local function setAvatar(circle: GuiObject, userId: number?)
	local viewport = circle:FindFirstChildWhichIsA("ViewportFrame")
	if viewport then
		viewport.Visible = false
	end
	local img = avatarOf(circle)
	if not img then
		return
	end
	img.Visible = userId ~= nil
	if not userId then
		return
	end
	-- Guarded: a pooled row usually keeps the same occupant across a refill, and rewriting the same
	-- thumbnail url still counts as a property write on every card, every keystroke.
	local url = `rbxthumb://type=AvatarHeadShot&id={userId}&w=150&h=150`
	if img.Image ~= url then
		img.Image = url
	end
end

-- The grid cards nest their name pair under NamesHolder, the party seats hold them directly — only the
-- two label names are fixed, so both are reached the same way.
local function setNames(info: Instance?, displayName: string, username: string)
	if not info then
		return
	end
	local shown = info:FindFirstChild("DisplayName", true)
	local handle = info:FindFirstChild("Username", true)
	if shown and shown:IsA("TextLabel") then
		DisplayName.fit(shown)
		shown.Text = displayName
	end
	if handle and handle:IsA("TextLabel") then
		DisplayName.fit(handle)
		handle.Text = if username ~= "" then DisplayName.user(username) else ""
	end
end

-- What they're playing on. Only knowable for someone in this server: DeviceService stamps the
-- attribute off that client's own report, so a friend in another server has no answer and shows none.
-- Two widgets wear it — a bare `Device` label on the grid cards, a `Platform` badge (Bg + Icon) on the
-- party seats — so the caller hands over whichever it has.
local function setDevice(host: GuiObject?, userId: number?)
	if not host then
		return
	end
	local other = if userId then Players:GetPlayerByUserId(userId) else nil
	local art = if other then PlayerCard.DEVICE_ICON[tostring(other:GetAttribute("DeviceType"))] else nil
	local icon = if host:IsA("ImageLabel") then host else host:FindFirstChild("Icon") :: ImageLabel?
	if icon and icon.Image ~= (art or "") then
		icon.Image = art or ""
	end
	host.Visible = art ~= nil
end

-- Every authored button in this panel is the same sandwich: an ImageButton wearing the art, a `Title`
-- caption, and a transparent `Main` TextButton on top. Main is what the press actually lands on, so
-- binding the ImageButton alone gets swallowed — bind Main, animate the shell.
local function bindPress(shell: GuiObject, onPress: () -> ())
	local main = shell:FindFirstChild("Main")
	local target = if main and main:IsA("GuiButton") then main else shell
	if not target:IsA("GuiButton") then
		return
	end
	UIAnim.bindButton(target, { target = shell })
	target.Activated:Connect(onPress)
end

-- The button's own caption IS the receipt: a party invite is never acked, so without it a press looks
-- like nothing happened.
local function receipt(shell: GuiObject, text: string)
	local title = shell:FindFirstChild("Title")
	if not (title and title:IsA("TextLabel")) then
		return
	end
	restText[shell] = restText[shell] or title.Text
	title.Text = text
	UIAnim.punch(shell, 1.08)
	local token = (receiptToken[shell] or 0) + 1
	receiptToken[shell] = token
	receiptUntil[shell] = os.clock() + RECEIPT_TIME
	task.delay(RECEIPT_TIME, function()
		if receiptToken[shell] == token then
			title.Text = restText[shell] or title.Text
		end
	end)
end

-- Whether a row can be invited is a state of the BUTTON, not a toast the player has to earn by
-- pressing it. Routed through restText so a receipt landing later restores this word rather than the
-- authored one; a receipt still on screen keeps it until it expires.
local function setInviteLabel(shell: GuiObject, text: string)
	local title = shell:FindFirstChild("Title")
	if not (title and title:IsA("TextLabel")) then
		return
	end
	restText[shell] = text
	if os.clock() >= (receiptUntil[shell] or 0) and title.Text ~= text then
		title.Text = text
	end
end

-- Out-of-server invites go through PartyController.promptInvite: it owns the party state the
-- LaunchData is built from, and the queue card fires the same call from its own Invite banner.

-- Handlers are connected ONCE per pooled card and read the row's current occupant from here, so a
-- refill never has to rebind anything.
local cardEntry: { [Frame]: Entry } = {}

local function bindCard(card: Frame)
	local buttons = card.ButtonsHolder
	local invite = buttons.Invite :: ImageButton
	local duel = buttons:FindFirstChild("Challenge") :: ImageButton?

	bindPress(invite, function()
		local entry = cardEntry[card]
		if not entry then
			return
		end
		-- A row still showing its receipt has already been pressed. Swallowing the repeat here is what
		-- keeps a mashed button from becoming a column of "already invited" toasts.
		if os.clock() < (receiptUntil[invite] or 0) then
			return
		end
		UiSound.play(UiSound.TICK, 0.4)
		if entry.present then
			-- The row already says Busy; the press is answered here rather than spent on a remote whose
			-- only possible reply is the word already printed on the button. A FULL party still goes to
			-- the server — "your party is full" is its answer to give, and it knows the real seat count.
			local why = if partyFull then nil else PartyController.busyWhy(entry.userId)
			if why then
				Notice.fail(NoticeConfig.fill(NoticeConfig.Say.PlayerBusy, { who = entry.displayName, why = PartyController.busyLine(why) }), {
					icon = `rbxthumb://type=AvatarHeadShot&id={entry.userId}&w=150&h=150`,
				})
				return
			end
			Network:FireServer("PartyInviteRequest", { targetUserId = entry.userId })
			-- The receipt IS the success notice; PartyController stays quiet on "sent" and only speaks
			-- when the answer is something this button can't show.
			receipt(invite, "Sent!")
		else
			PartyController.promptInvite(entry.userId, entry.displayName)
			receipt(invite, "Invited")
		end
	end)

	if duel then
		bindPress(duel, function()
			local entry = cardEntry[card]
			if not (entry and entry.present) then
				return
			end
			UiSound.play(UiSound.TICK, 0.4)
			Network:FireServer("DuelChallengeRequest", { targetUserId = entry.userId })
			receipt(duel, "Sent!")
		end)
	end
end

local function dressCard(card: Frame, entry: Entry)
	cardEntry[card] = entry
	setNames(card.InfoHolder, entry.displayName, entry.username)
	setAvatar(card.MainCircle, entry.userId)
	setDevice(card.InfoHolder:FindFirstChild("Device") :: GuiObject?, entry.userId)

	-- Busy is about the PERSON; full is about our party. Kept apart because a 1v1 cares only about the
	-- first — routing the duel button through canInvite hid it on every row the moment our own party
	-- filled up, which has nothing to do with whether they can be challenged.
	local busy = entry.present and PartyController.busyWhy(entry.userId) ~= nil
	local invite = card.ButtonsHolder:FindFirstChild("Invite")
	if invite and invite:IsA("GuiObject") then
		local label = if partyFull then "Full" elseif busy then "Busy" else inviteLabel
		setInviteLabel(invite, label)
	end

	-- A friend elsewhere is already on the Invite-only card. This is the other half: someone who IS here
	-- but can't be dropped into a match right now (already in one, on a pad) keeps the full card and
	-- loses the button. ButtonsHolder centres its row, so the lone Invite keeps its authored width and
	-- just re-centres — stretching it to fill the gap made it read as a banner.
	local duel = card.ButtonsHolder:FindFirstChild("Challenge")
	if duel and duel:IsA("GuiObject") then
		duel.Visible = entry.present and not busy
	end
end

-- Rows are POOLED, never destroyed: a refill runs on every keystroke in the search box, and
-- re-cloning + rebinding a few hundred cards per character is what made this crawl. The pool only
-- ever grows to the largest list shown, and surplus rows hide (both layouts skip invisible children).
local function cardAt(kind: string, index: number): Frame?
	local pool = pools[kind]
	local existing = pool[index]
	if existing then
		return existing
	end
	local list, template = grid, templates[kind]
	if not (list and template) then
		return nil
	end
	local card = template:Clone()
	card.Visible = false
	card.Parent = list
	bindCard(card)
	pool[index] = card
	return card
end

-- FADE_ROWS counts CARDS, and the grid is 4 wide, so the fixed number dressed three rows and left the
-- rest of the screenful to pop in. Measure instead: the entrance covers whatever the window shows.
local function fadeCards(): number
	local list = grid and grid:FindFirstChildOfClass("UIGridLayout")
	if not (grid and list) then
		return FADE_ROWS
	end
	local step = list.AbsoluteCellSize.Y + list.CellPadding.Y.Scale * grid.AbsoluteSize.Y + list.CellPadding.Y.Offset
	if step <= 0 then
		return FADE_ROWS
	end
	local rows = math.ceil(grid.AbsoluteWindowSize.Y / step)
	return math.max(FADE_ROWS, rows * math.max(list.FillDirectionMaxCells, 1))
end

local function fillGrid(animate: boolean?)
	if not (grid and templates.normal) then
		return
	end
	local entries = roster()
	local state = PartyController.getState()
	partyFull = #state.members >= state.max
	Log.printf("[InviteFriends] fill tab=%s query=%q -> %d rows (friendsCached=%d, pool=%d/%d)",
		activeSource, query, #entries, #friends, #pools.normal, #pools.friend)

	local fadeLimit = if animate then fadeCards() else 0
	local used = { normal = 0, friend = 0 }
	for i, entry in entries do
		local kind = if entry.present then "normal" else "friend"
		local card = cardAt(kind, used[kind] + 1)
		if not card then
			break
		end
		used[kind] += 1
		card.LayoutOrder = i
		dressCard(card, entry)
		card.Visible = true
		if i <= 3 then
			Log.printf("  [InviteFriends] row %d: %s (@%s) present=%s card=%s", i, entry.displayName, entry.username, tostring(entry.present), kind)
		end
		-- The entrance is for the OPEN only, and only for the rows you can actually see: fading a few
		-- hundred trees is a tween per descendant, and doing it again per keystroke was most of the lag.
		if animate and i <= fadeLimit then
			UIAnim.fadeTree(card, 1, 0)
			task.delay(CARD_STAGGER * (i - 1), function()
				if card.Parent then
					UIAnim.fadeTree(card, 0, 0.16)
				end
			end)
		end
	end
	for kind, pool in pools do
		for i = used[kind] + 1, #pool do
			pool[i].Visible = false
			cardEntry[pool[i]] = nil
		end
	end
end

-- Coalesced to one rebuild per frame. Several signals can fire together (a player joining flips both
-- the roster and someone's device attribute), and each used to drive a full rebuild of its own.
local fillQueued = false
local function requestFill()
	if fillQueued then
		return
	end
	fillQueued = true
	task.defer(function()
		fillQueued = false
		fillGrid(false)
	end)
end

-- TABS ----------------------------------------------------------------------

local function tabHolder(root: Frame, name: string): Frame?
	local holder = root.Holder.Header.ButtonsHolder:FindFirstChild(name)
	return if holder and holder:IsA("Frame") then holder else nil
end

-- Two-state art, but not two-state INSTANCES: one ImageButton wearing both a `Selected` and an
-- `Unselected` gradient, and picking a tab is enabling one and disabling the other.
local function paintTab(holder: Frame, on: boolean)
	local button = holder:FindFirstChild("Button")
	if not button then
		return
	end
	for _, name in { "Selected", "Unselected" } do
		local grad = button:FindFirstChild(name)
		if grad and grad:IsA("UIGradient") then
			grad.Enabled = if name == "Selected" then on else not on
		end
	end
end

local function selectTab(source: string)
	activeSource = source
	local root = panel
	if not root then
		Log.print("[InviteFriends] selectTab with no panel")
		return
	end
	Log.printf("[InviteFriends] tab -> %s", source)
	for _, tab in TABS do
		local holder = tabHolder(root, tab.name)
		if holder then
			paintTab(holder, tab.source == source)
		end
	end
	if source ~= "lobby" then
		task.spawn(function()
			fetchFriends()
			-- Not gated on `source` still being active: a tab switch made WHILE the fetch is in flight
			-- hits the in-progress guard and returns instantly with nothing, so the fetch that is
			-- actually running has to be what repaints, whichever tab is up by the time it lands.
			if MenuManager.isOpen(MENU_ID) then
				requestFill()
			end
		end)
	end
	fillGrid(true) -- a tab switch is a new screenful, so it gets the entrance (capped at what fits)
end

-- PARTY RAIL ----------------------------------------------------------------

-- Which member each seat currently holds. Kick/Promote are bound ONCE per seat and read this, so a
-- repaint never rebinds anything.
local seatUser: { [Frame]: number } = {}

local function bindSeat(slot: Frame)
	local buttons = slot:FindFirstChild("ButtonsHolder")
	if not buttons then
		return
	end
	local kick = buttons:FindFirstChild("Kick")
	local promote = buttons:FindFirstChild("Promote")
	if kick and kick:IsA("GuiObject") then
		bindPress(kick, function()
			local userId = seatUser[slot]
			if not userId then
				return
			end
			UiSound.play(UiSound.TICK, 0.4)
			PartyController.kick(userId)
		end)
	end
	if promote and promote:IsA("GuiObject") then
		bindPress(promote, function()
			local userId = seatUser[slot]
			if not userId then
				return
			end
			UiSound.play(UiSound.TICK, 0.4)
			PartyController.promote(userId)
		end)
	end
end

-- Filled vs empty is a state of the SEAT too, not just of what sits in it: an authored empty seat is
-- dimmed and a filled one is solid. Both numbers come off the art — `You` is always filled, and any
-- seat shipping an `Empty` caption is authored empty — so read them before ensureEmptyCaption gives
-- every seat a caption and blurs which was which.
local seatBg = { filled = 0, empty = 0.5 }

local function readSeatBg(you: Frame?, seats: { Frame })
	if you then
		seatBg.filled = you.BackgroundTransparency
	end
	for _, seat in seats do
		if seat:FindFirstChild("Empty") then
			seatBg.empty = seat.BackgroundTransparency
			break
		end
	end
end

-- The design's filled sample seat has no `Empty` caption — only the ones authored empty do — so that
-- seat went blank instead of reading "Empty" whenever the party was smaller than it. Borrow the caption
-- from a seat that has one; a seat that ships its own is left alone.
local function ensureEmptyCaption(seats: { Frame })
	local source: TextLabel? = nil
	for _, seat in seats do
		local empty = seat:FindFirstChild("Empty")
		if empty and empty:IsA("TextLabel") then
			source = empty
			break
		end
	end
	if not source then
		warn("[InviteFriends] no seat ships an `Empty` caption; empty party slots will read blank")
		return
	end
	for _, seat in seats do
		if not seat:FindFirstChild("Empty") then
			local copy = source:Clone()
			copy.Parent = seat
		end
	end
end

-- Your own seat. The art ships no control on it — the party edit buttons only exist on the OTHER
-- seats — so Leave borrows one of those: a member seat's ButtonsHolder cloned across with Promote
-- dropped and Kick relabelled. An authored ButtonsHolder on `You` (or a `Leave` button anywhere in it)
-- wins outright, so this falls away the moment the design ships one.
local leaveButton: GuiObject?

local function ensureLeaveButton(you: Frame, seat: Frame?)
	local existing = you:FindFirstChild("Leave", true)
	if existing and existing:IsA("GuiObject") then
		leaveButton = existing
	elseif seat and not you:FindFirstChild("ButtonsHolder") then
		local source = seat:FindFirstChild("ButtonsHolder")
		local template = source and source:FindFirstChild("Kick")
		if not (source and template and source:IsA("GuiObject") and template:IsA("GuiObject")) then
			return
		end
		local holder = source:Clone()
		for _, child in holder:GetChildren() do
			if child:IsA("GuiObject") and child.Name ~= "Kick" then
				child:Destroy()
			end
		end
		local button = holder:FindFirstChild("Kick") :: GuiObject
		button.Name = "Leave"
		local title = button:FindFirstChild("Title")
		if title and title:IsA("TextLabel") then
			title.Text = "Leave"
		end
		holder.Parent = you
		leaveButton = button
	end
	if leaveButton then
		bindPress(leaveButton, function()
			UiSound.play(UiSound.TICK, 0.4)
			PartyController.leave()
		end)
	end
end

-- One authored seat per party slot: filled seats show their occupant, empty ones show the `Empty`
-- caption. Nothing here builds a look — painting is choosing which authored half is visible.
local function paintParty()
	local state = PartyController.getState()
	local isLeader = PartyController.isLeader()

	local others: { number } = {}
	for _, userId in state.members do
		if userId ~= player.UserId then
			table.insert(others, userId)
		end
	end

	if youSlot then
		local you = youSlot
		setAvatar(you.MainCircle, player.UserId)
		setDevice(you.MainCircle:FindFirstChild("Platform") :: GuiObject?, player.UserId)
		setNames(you:FindFirstChild("InfoHolder"), player.DisplayName, player.Name)
	end
	if leaveButton then
		leaveButton.Visible = #others > 0
	end

	for i, slot in partySlots do
		local userId = others[i]
		local filled = userId ~= nil
		seatUser[slot] = userId
		slot.Visible = i + 1 <= state.max -- +1: `You` takes the first seat of the party
		slot.BackgroundTransparency = if filled then seatBg.filled else seatBg.empty

		local empty = slot:FindFirstChild("Empty")
		if empty and empty:IsA("GuiObject") then
			empty.Visible = not filled
		end
		local info = slot:FindFirstChild("InfoHolder")
		if info and info:IsA("GuiObject") then
			info.Visible = filled
		end
		-- Only the leader edits the roster; everyone else reads it.
		local buttons = slot:FindFirstChild("ButtonsHolder")
		if buttons and buttons:IsA("GuiObject") then
			buttons.Visible = filled and isLeader
		end

		-- The authored empty seat drops the WHOLE circle, not just the avatar inside it — hiding only the
		-- image left the disc behind on the one seat the designer shipped filled.
		local circle = slot.MainCircle
		circle.Visible = filled
		setAvatar(circle, userId)
		setDevice(circle:FindFirstChild("Platform") :: GuiObject?, userId)
		if filled then
			local other = Players:GetPlayerByUserId(userId)
			setNames(info, if other then other.DisplayName else "Player", if other then other.Name else "")
		end
	end
end

-- OPEN / CLOSE --------------------------------------------------------------

local function ensureScrim(under: Instance): Frame
	local existing = under:FindFirstChild("InviteScrim")
	if existing and existing:IsA("Frame") then
		return existing
	end
	-- Active, so it swallows presses aimed at the picker behind it without being a button of its own.
	local f = Instance.new("Frame")
	f.Name = "InviteScrim"
	f.Size = UDim2.fromScale(1, 1)
	f.BackgroundColor3 = SCRIM_COLOR
	f.BackgroundTransparency = SCRIM_ALPHA
	f.BorderSizePixel = 0
	f.Active = true
	f.Visible = false
	f.ZIndex = SCRIM_Z
	f.Parent = under
	return f
end

function InviteFriendsController.Open()
	Log.printf("[InviteFriends] Open() — panel=%s", tostring(panel ~= nil))
	if not panel then
		-- Never fail silently: the (+) still has a job to do, and a dead button is indistinguishable
		-- from a panel that never loaded.
		PartyController.promptInvite()
		return
	end
	-- Read BEFORE the open: MenuManager closes the picker as part of opening us.
	returnToPlay = MenuManager.isOpen(PLAY_MENU_ID)
	MenuManager.open(MENU_ID)
end

local function setOpen(open: boolean)
	local p = panel
	if not p then
		return
	end
	if open then
		Log.printf("[InviteFriends] opening (panel.Visible was %s, z=%d)", tostring(p.Visible), p.ZIndex)
		selectTab(activeSource)
		paintParty()
		if scrim then
			scrim.Visible = true
			UIAnim.fadeTree(scrim, 1, 0)
			UIAnim.fadeTree(scrim, 0, 0.15)
		end
		p.Visible = true
		UIAnim.riseIn(p)
	else
		if scrim then
			local s = scrim
			UIAnim.fadeTree(s, 1, 0.15, function()
				if not MenuManager.isOpen(MENU_ID) then
					s.Visible = false
				end
			end)
		end
		UIAnim.sinkOut(p, nil, function()
			if not MenuManager.isOpen(MENU_ID) then
				p.Visible = false
			end
		end)
		if returnToPlay then
			returnToPlay = false
			-- Deferred: when this close is a PEER opening, that peer is not flagged open yet — the
			-- registry closes the outgoing panel before it marks the incoming one. A frame later the
			-- open-set is final, and anything being up means we were replaced, not dismissed.
			task.defer(function()
				if not MenuManager.anyOpen() then
					MenuManager.open(PLAY_MENU_ID)
				end
			end)
		end
	end
end

-- ModalUI is IgnoreGuiInset, so a panel centred at 0.5 is centred on the PHYSICAL screen and the real
-- topbar eats its top edge — on a phone that bar is a far bigger share of a shorter viewport than any
-- authored margin allows for. Re-centre in the band BELOW it, and take the same height back out of the
-- size budget so the bottom edge doesn't pay for the move. The panel's constraint is FitWithinMaxSize,
-- so a shorter budget narrows it at its authored shape rather than squashing it.
local function fitBelowTopbar(p: Frame)
	local homeSize, homePos = p.Size, p.Position
	local function apply()
		local inset = GuiService.TopbarInset.Max.Y
		local size = UDim2.new(
			homeSize.X.Scale,
			homeSize.X.Offset,
			homeSize.Y.Scale,
			homeSize.Y.Offset - math.round(homeSize.Y.Scale * inset)
		)
		local pos = UDim2.new(
			homePos.X.Scale,
			homePos.X.Offset,
			homePos.Y.Scale,
			homePos.Y.Offset + math.round(inset * (1 - homePos.Y.Scale))
		)
		p.Size = size
		if p.Position ~= pos then
			p.Position = pos
			p:SetAttribute("_uiAnimHome", pos) -- riseIn/sinkOut spring back to this, not the authored centre
		end
	end
	apply()
	GuiService:GetPropertyChangedSignal("TopbarInset"):Connect(apply)
end

function InviteFriendsController:Init()
	-- Resolved THROUGH ModalUI, not by a bare name search: the queue card ships its own frame called
	-- InviteFriends, and UI.wait's recursive lookup makes no promise about which of the two it hands
	-- back. Binding the wrong one disables the panel and the (+) falls through to the native prompt.
	local modal = UI.wait("ModalUI", 10)
	local found = modal and modal:FindFirstChild(PANEL_NAME)
	if not (found and found:IsA("Frame")) then
		warn(`[InviteFriends] ModalUI.{PANEL_NAME} missing; the party (+) falls back to the native prompt`)
		return
	end
	panel = found :: Frame
	panel.Visible = false
	panel.ZIndex = PANEL_Z
	scrim = ensureScrim(panel.Parent :: Instance)
	fitBelowTopbar(panel :: Frame)

	local holderFrame = panel:FindFirstChild("Holder")
	local scroll = holderFrame and holderFrame:FindFirstChild("ScrollingFrame")
	if not (holderFrame and scroll and scroll:IsA("ScrollingFrame")) then
		warn("[InviteFriends] layout incomplete (Holder.ScrollingFrame); panel disabled")
		panel = nil
		return
	end
	local function cardSample(name: string): Frame?
		local found = scroll:FindFirstChild(name)
		return if found and found:IsA("Frame") and found:FindFirstChild("ButtonsHolder") then found else nil
	end
	local sample = cardSample("UserNormal")
	if not sample then
		warn("[InviteFriends] no UserNormal card to clone from; panel disabled")
		panel = nil
		return
	end
	templates.normal = sample
	-- Falls back to the full card rather than disabling the panel: every row it dresses hides Challenge
	-- for a friend who isn't here anyway, so the loss is the look, not the behaviour.
	local friendSample = cardSample("UserFriend")
	if not friendSample then
		warn("[InviteFriends] no UserFriend card; friends outside this server get the in-server look")
	end
	templates.friend = friendSample or sample
	grid = scroll :: ScrollingFrame
	-- The header pad has no counterpart at the foot, so the last row ends flush against the clipped
	-- edge. One write, never re-derived from a measurement: computing the canvas ourselves oscillated,
	-- because setting it toggles the scrollbar, which resizes the frame, which re-triggers the compute.
	local pad = scroll:FindFirstChildOfClass("UIPadding")
	if pad and pad.PaddingBottom == UDim.new() then
		pad.PaddingBottom = pad.PaddingTop
	end
	-- Both authored cards STAY in the tree as templates, hidden: cloning one and destroying the original
	-- leaves a second pass through Init with nothing to clone from.
	for _, template in templates do
		template.Visible = false
	end
	local sampleTitle = sample.ButtonsHolder.Invite:FindFirstChild("Title")
	if sampleTitle and sampleTitle:IsA("TextLabel") and sampleTitle.Text ~= "" then
		inviteLabel = sampleTitle.Text
	end
	-- Padding* are authored spacers, not sample cards: taking the tail one clipped the last row.
	for _, extra in scroll:GetChildren() do
		if extra:IsA("Frame") and extra ~= templates.normal and extra ~= templates.friend
			and extra.Name:sub(1, 7) ~= "Padding" then
			extra:Destroy() -- the design ships a dozen filled samples; the roster decides the count
		end
	end

	for _, tab in TABS do
		local holder = tabHolder(panel :: Frame, tab.name)
		if not holder then
			warn(`[InviteFriends] Header.ButtonsHolder.{tab.name} missing — the {tab.label} tab can't be picked`)
			continue
		end
		local label = holder:FindFirstChild("Label")
		if label and label:IsA("TextLabel") then
			label.Text = tab.label
		end
		local button = holder:FindFirstChild("Button")
		if button and button:IsA("GuiButton") then
			-- The motion goes on the HOLDER, not the ImageButton inside it: the caption and the shadow are
			-- the holder's other children, and ButtonsHolder's list lays the HOLDERS out — a UIScale on one
			-- of them widens it and pushes its neighbours along, which is what the gap between the three
			-- tabs is for. Scaling the inner button grew the art out from under its own label instead.
			UIAnim.bindButton(button, { target = holder })
			button.Activated:Connect(function()
				if activeSource ~= tab.source then
					UiSound.play(UiSound.TICK, 0.35, 1.3)
					selectTab(tab.source)
				end
			end)
		end
	end

	searchBox = holderFrame.Header.SearchBox:FindFirstChild("TextBox") :: TextBox?
	if searchBox then
		(searchBox :: TextBox):GetPropertyChangedSignal("Text"):Connect(function()
			query = (searchBox :: TextBox).Text:lower()
			requestFill()
		end)
	end

	local yourParty = holderFrame:FindFirstChild("YourParty")
	if yourParty then
		youSlot = yourParty:FindFirstChild("You") :: Frame?
		for _, slot in yourParty:GetChildren() do
			if slot:IsA("Frame") and slot ~= youSlot and slot.Name:sub(1, 7) ~= "Padding" then
				table.insert(partySlots, slot)
				bindSeat(slot)
			end
		end
		-- Seats are read in authored order, not child order: the grid sorts by LayoutOrder, so a roster
		-- assigned by child order would fill the seats in a different order than they are drawn.
		table.sort(partySlots, function(a, b)
			return a.LayoutOrder < b.LayoutOrder
		end)
		readSeatBg(youSlot, partySlots)
		ensureEmptyCaption(partySlots)
		if youSlot then
			ensureLeaveButton(youSlot, partySlots[1])
		end
	else
		warn("[InviteFriends] Holder.YourParty missing — the party rail won't paint")
	end

	-- Recursive: the art hangs the X off Holder, not off the panel root, and a non-recursive lookup left
	-- the corner X inert with the scrim swallowing every click aimed past it — no way out of the panel.
	local exit = panel:FindFirstChild("ExitButton", true)
	if exit and exit:IsA("GuiButton") then
		UIAnim.bindButton(exit)
		exit.Activated:Connect(function()
			UiSound.play(UiSound.TICK, 0.4)
			MenuManager.close(MENU_ID)
		end)
	else
		warn("[InviteFriends] no ExitButton found — the panel can only be closed by opening another")
	end

	-- "panel" group: this takes the screen, it doesn't stack on it. It used to be ungrouped so it could
	-- layer over the Play picker, but that also put it outside the group's exclusivity — opening the
	-- garage over it left it up over an unrelated screen still holding the shared modal blur. The
	-- picker round trip is `returnToPlay` above instead.
	MenuManager.register(MENU_ID, {
		group = "panel",
		roots = { panel :: Instance, scrim :: Instance },
		modal = true,
		freeze = false,
		label = "Invite Friends",
		setOpen = setOpen,
	})
	Log.printf(
		"[InviteFriends] init ok — %d party slots, friendCard=%s, search=%s, exit=%s",
		#partySlots, tostring(templates.friend ~= templates.normal), tostring(searchBox ~= nil), tostring(exit ~= nil)
	)
end

function InviteFriendsController:Start()
	if not panel then
		return
	end
	PartyController.observe(function()
		paintParty()
		if MenuManager.isOpen(MENU_ID) then
			requestFill() -- a member who just joined leaves the invitable list
		end
	end)

	local function repaint()
		if MenuManager.isOpen(MENU_ID) then
			requestFill()
		end
	end
	-- Each client reports its device on ITS OWN Start, so the attribute routinely lands after we have
	-- already drawn them — without this the icon is missing for whoever booted after us. Zone is the
	-- same story for a different reason: it changes while the panel is open, and it decides whether a
	-- row reads Invite or Busy.
	local function watch(p: Player)
		for _, attr in { "DeviceType", Zones.ATTR } do
			Conns.player(p, p:GetAttributeChangedSignal(attr):Connect(function()
				repaint()
				paintParty()
			end))
		end
	end
	for _, p in Players:GetPlayers() do
		watch(p)
	end
	Players.PlayerAdded:Connect(function(p)
		watch(p)
		repaint()
	end)
	Players.PlayerRemoving:Connect(repaint)

	Network.onClient("DuelChallengeResult", function(payload)
		if type(payload) == "table" and payload.state == "declined" and MenuManager.isOpen(MENU_ID) then
			Notice.fail(NoticeConfig.fill(NoticeConfig.Say.DuelDeclined, { who = payload.name or "They" }), { icon = IconConfig.FLAG })
		end
	end)
end

return InviteFriendsController
