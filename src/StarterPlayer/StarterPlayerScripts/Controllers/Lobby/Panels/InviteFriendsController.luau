--@title: InviteFriendsController
--[[@description:
	The authored StarterGui.ModalUI["Invite Friends"] panel — what the party (+) opens. Three tabs
	(All / Friends / In Lobby) over one card grid, a search box, and the live party roster down the
	side. A card for someone in THIS server invites over PartyInviteRequest and can challenge them to
	a 1v1; a friend who is elsewhere has no Player to point at, so their Invite goes out through
	Roblox's native prompt aimed AT THEM (ExperienceInviteOptions.InviteUser), carrying the same
	"party=<leaderId>" LaunchData PartyController used to send. Party state is PartyController's —
	this only paints it.

	Rows rank by how reachable someone is: in this server, then online elsewhere
	(GetFriendsOnlineAsync), then a few offline (one page of GetFriendsAsync). Capped at MAX_ROWS —
	the search box filters the full set, so the cap costs reach, not access.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SocialService = game:GetService("SocialService")

local Network = require(ReplicatedStorage.Scripts.Network)
local DisplayName = require(ReplicatedStorage.Scripts.DisplayName)
local PlayerCard = require(ReplicatedStorage.Scripts.PlayerCard)
local Log = require(ReplicatedStorage.Scripts.Log)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UI = require(SharedUI:WaitForChild("UI"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local PartyController = require(script.Parent:WaitForChild("PartyController"))

local InviteFriendsController = {}

local MENU_ID = "InviteFriends"
local PANEL_NAME = "Invite Friends"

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
-- Only the rows on screen get the entrance. Past this the stagger is running behind the scroll and
-- every one of them is a tween per descendant, which is pure cost for something nobody sees.
local FADE_ROWS = 12
-- Friends are a web call, so the list is cached and only refetched when an open finds it this stale.
local FRIENDS_TTL = 60
-- Who can actually be reached comes first, so that is what we spend the request on. Offline friends
-- are padding: one page of the friend list, not the whole 200 paged in one card at a time.
local ONLINE_LIMIT = 50 -- GetFriendsOnlineAsync caps at 200; a screenful or two is all the grid shows
local OFFLINE_ROWS = 20
-- Hard ceiling on rows drawn, applied AFTER the tier sort so what survives is the reachable end of
-- the list. Anyone cut off is still findable by typing — the search filters the full set, not this.
local MAX_ROWS = 40

-- The tabs, in the order the art lays them out. `label` is written from here because the design ships
-- all three reading "All" — the widths differ, which is what fixes each label to a button.
local TABS = {
	{ name = "Button1", label = "All", source = "all" },
	{ name = "Button2", label = "Friends", source = "friends" },
	{ name = "Button3", label = "In Lobby", source = "lobby" },
}

local player = Players.LocalPlayer

local panel: Frame?
local scrim: TextButton?
local grid: ScrollingFrame?
local cardTemplate: Frame?
local searchBox: TextBox?
local partySlots: { Frame } = {}

local cards: { Frame } = {} -- live rows, index-aligned with the last fill
local activeSource = "all"
local query = ""
-- Keyed by cloned buttons, which every refill destroys — weak, or a search that retypes a few
-- characters leaves a row of dead entries behind for the session.
local restText: { [Instance]: string } = setmetatable({}, { __mode = "k" }) :: any
local receiptToken: { [Instance]: number } = setmetatable({}, { __mode = "k" }) :: any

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

local function ensurePfp(holder: Frame, userId: number)
	local img = holder:FindFirstChild("Headshot") :: ImageLabel?
	if not img then
		img = Instance.new("ImageLabel")
		img.Name = "Headshot"
		img.BackgroundTransparency = 1
		img.Size = UDim2.fromScale(1, 1)
		img.ScaleType = Enum.ScaleType.Crop
		img.ZIndex = holder.ZIndex + 1
		-- Rounds ITSELF: the holder's ClipsDescendants only clips to the rectangle, so leaning on it
		-- leaves a square avatar sitting over the round disc.
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = img
		img.Parent = holder
	end
	-- Guarded: a pooled row usually keeps the same occupant across a refill, and rewriting the same
	-- thumbnail url still counts as a property write on every card, every keystroke.
	local url = `rbxthumb://type=AvatarHeadShot&id={userId}&w=150&h=150`
	if img.Image ~= url then
		img.Image = url
	end
end

-- What they're playing on. Only knowable for someone in this server: DeviceService stamps the
-- attribute off that client's own report, so a friend in another server has no answer and shows none.
local function setDevice(infoHolder: Frame, userId: number)
	local icon = infoHolder:FindFirstChild("Device") :: ImageLabel?
	if not icon then
		return
	end
	local other = Players:GetPlayerByUserId(userId)
	local art = if other then PlayerCard.DEVICE_ICON[tostring(other:GetAttribute("DeviceType"))] else nil
	if icon.Image ~= (art or "") then
		icon.Image = art or ""
	end
	icon.Visible = art ~= nil
end

-- The button's own label IS the receipt: a party invite is never acked, so without it a press looks
-- like nothing happened.
local function receipt(button: GuiButton, text: string)
	local shadow = button:FindFirstChild("Txt[Shadow]")
	if not shadow then
		return
	end
	restText[button] = restText[button] or (shadow :: TextLabel).Text
	ShadowText.set(shadow, text)
	UIAnim.punch(button, 1.08)
	local token = (receiptToken[button] or 0) + 1
	receiptToken[button] = token
	task.delay(RECEIPT_TIME, function()
		if receiptToken[button] == token then
			ShadowText.set(shadow, restText[button])
		end
	end)
end

-- Out-of-server invite. `targetUserId` names ONE friend via ExperienceInviteOptions.InviteUser, so
-- pressing Invite on a row confirms that person rather than reopening Roblox's own friend picker on
-- top of the picker the player just used. Omit it (the bare (+)) to get the picker deliberately.
-- LaunchData rides along either way — PartyService reads it on the joiner to drop them in our party.
-- Yields on the permission check, so this always runs on its own thread.
local function promptNativeInvite(targetUserId: number?, name: string?)
	local leaderId = PartyController.getState().leaderId
	task.spawn(function()
		if targetUserId then
			-- Roblox refuses some recipients outright (privacy settings, already in this server,
			-- platform limits). Asking first turns a prompt that silently never appears into an answer.
			local okCan, can = pcall(function()
				return SocialService:CanSendGameInviteAsync(player, targetUserId)
			end)
			if okCan and can == false then
				Log.printf("[InviteFriends] CanSendGameInviteAsync said no for %d", targetUserId)
				Notice.fail(`Can't invite {name or "them"} right now`)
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
			-- Worst case fall back to the plain picker: an invite the player can still complete beats
			-- a button that did nothing because one option failed to apply.
			pcall(function()
				SocialService:PromptGameInvite(player)
			end)
		end
	end)
end

-- Handlers are connected ONCE per pooled card and read the row's current occupant from here, so a
-- refill never has to rebind anything.
local cardEntry: { [Frame]: Entry } = {}

local function bindCard(card: Frame)
	local buttons = card.ButtonsHolder
	local invite = buttons.InviteButton :: ImageButton
	local duel = buttons["1v1Button"] :: ImageButton

	UIAnim.bindButton(invite)
	invite.Activated:Connect(function()
		local entry = cardEntry[card]
		if not entry then
			return
		end
		UiSound.play(UiSound.TICK, 0.4)
		if entry.present then
			Network:FireServer("PartyInviteRequest", { targetUserId = entry.userId })
			receipt(invite, "Sent!")
		else
			promptNativeInvite(entry.userId, entry.displayName)
			receipt(invite, "Invited")
		end
	end)

	UIAnim.bindButton(duel)
	duel.Activated:Connect(function()
		local entry = cardEntry[card]
		if not (entry and entry.present) then
			return
		end
		UiSound.play(UiSound.TICK, 0.4)
		Network:FireServer("DuelChallengeRequest", { targetUserId = entry.userId })
		receipt(duel, "Sent!")
	end)
end

local function dressCard(card: Frame, entry: Entry)
	cardEntry[card] = entry
	local names = card.InfoHolder.NamesHolder
	;(names.DisplayName :: TextLabel).Text = DisplayName.clip(entry.displayName)
	;(names.Username :: TextLabel).Text = DisplayName.clipUser(entry.username)
	ensurePfp(card.InfoHolder.PFPHolder, entry.userId)
	setDevice(card.InfoHolder, entry.userId)

	-- A duel drops both players into a match here and now, so it needs a Player in this server. A
	-- friend elsewhere gets the invite alone rather than a button that can only ever fail.
	-- Hiding it is the WHOLE change: ButtonsHolder centres its row, so the lone Invite keeps its
	-- authored width and just re-centres. Stretching it to fill the gap made it read as a banner.
	;(card.ButtonsHolder["1v1Button"] :: ImageButton).Visible = entry.present
end

-- Rows are POOLED, never destroyed: a refill runs on every keystroke in the search box, and
-- re-cloning + rebinding a few hundred cards per character is what made this crawl. The pool only
-- ever grows to the largest list shown, and surplus rows hide (both layouts skip invisible children).
local function cardAt(index: number): Frame?
	local existing = cards[index]
	if existing then
		return existing
	end
	local list, template = grid, cardTemplate
	if not (list and template) then
		return nil
	end
	local card = template:Clone()
	card.Name = "User"
	card.Visible = false
	card.Parent = list
	bindCard(card)
	cards[index] = card
	return card
end

local function fillGrid(animate: boolean?)
	if not (grid and cardTemplate) then
		return
	end
	local entries = roster()
	Log.printf("[InviteFriends] fill tab=%s query=%q -> %d rows (friendsCached=%d, pool=%d)",
		activeSource, query, #entries, #friends, #cards)

	for i, entry in entries do
		local card = cardAt(i)
		if not card then
			break
		end
		card.LayoutOrder = i
		dressCard(card, entry)
		card.Visible = true
		if i <= 3 then
			Log.printf("  [InviteFriends] row %d: %s (@%s) present=%s", i, entry.displayName, entry.username, tostring(entry.present))
		end
		-- The entrance is for the OPEN only, and only for the rows you can actually see: fading a few
		-- hundred trees is a tween per descendant, and doing it again per keystroke was most of the lag.
		if animate and i <= FADE_ROWS then
			UIAnim.fadeTree(card, 1, 0)
			task.delay(CARD_STAGGER * (i - 1), function()
				if card.Parent then
					UIAnim.fadeTree(card, 0, 0.16)
				end
			end)
		end
	end
	for i = #entries + 1, #cards do
		cards[i].Visible = false
		cardEntry[cards[i]] = nil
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

local function selectTab(source: string)
	activeSource = source
	local root = panel
	if not root then
		Log.print("[InviteFriends] selectTab with no panel")
		return
	end
	Log.printf("[InviteFriends] tab -> %s", source)
	for _, tab in TABS do
		local holder = root.Header.ButtonsHolder:FindFirstChild(tab.name)
		if holder then
			local on = tab.source == source
			;(holder.ButtonON :: GuiObject).Visible = on
			;(holder.ButtonOFF :: GuiObject).Visible = not on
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
	fillGrid(true) -- a tab switch is a new screenful, so it gets the entrance (capped at FADE_ROWS)
end

-- PARTY RAIL ----------------------------------------------------------------

-- One slot per party seat: the authored pair is a filled member (UserAvailable) or an empty seat
-- (UserNotAvailable), so painting is picking a half — nothing here builds a look.
local function paintParty()
	local state = PartyController.getState()
	for i, slot in partySlots do
		local userId = state.members[i]
		local filled = userId ~= nil
		;(slot.UserAvailable :: GuiObject).Visible = filled
		;(slot.UserNotAvailable :: GuiObject).Visible = not filled
		slot.Visible = i <= state.max
		if filled then
			local card = slot.UserAvailable
			local other = Players:GetPlayerByUserId(userId)
			local names = card.InfoHolder.NamesHolder
			;(names.DisplayName :: TextLabel).Text = DisplayName.clip(if other then other.DisplayName else "Player")
			;(names.Username :: TextLabel).Text = if other then DisplayName.clipUser(other.Name) else ""
			ensurePfp(card.InfoHolder.PFPHolder, userId)
			setDevice(card.InfoHolder, userId)
		end
	end
end

-- OPEN / CLOSE --------------------------------------------------------------

local function ensureScrim(under: Instance): TextButton
	local existing = under:FindFirstChild("InviteScrim")
	if existing and existing:IsA("TextButton") then
		return existing
	end
	-- A button so it SWALLOWS presses aimed at the picker behind it. It deliberately does NOT close:
	-- this panel is a list you read and type in, and a stray click landing between two cards must not
	-- throw it away. The corner X is the way out.
	local f = Instance.new("TextButton")
	f.Name = "InviteScrim"
	f.Size = UDim2.fromScale(1, 1)
	f.BackgroundColor3 = SCRIM_COLOR
	f.BackgroundTransparency = SCRIM_ALPHA
	f.BorderSizePixel = 0
	f.Text = ""
	f.AutoButtonColor = false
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
		promptNativeInvite()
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

function InviteFriendsController:Init()
	local found = UI.wait(PANEL_NAME, 10)
	if not (found and found:IsA("Frame")) then
		warn(`[InviteFriends] ModalUI["{PANEL_NAME}"] missing; the party (+) falls back to the native prompt`)
		return
	end
	panel = found :: Frame
	panel.Visible = false
	panel.ZIndex = PANEL_Z
	scrim = ensureScrim(panel.Parent :: Instance)

	local scroll = panel.UsersHolder:FindFirstChild("ScrollingFrame")
	local sample = scroll and scroll:FindFirstChild("User")
	if not (scroll and scroll:IsA("ScrollingFrame") and sample and sample:IsA("Frame")) then
		warn("[InviteFriends] layout incomplete (UsersHolder.ScrollingFrame.User); panel disabled")
		panel = nil
		return
	end
	grid = scroll :: ScrollingFrame
	-- The authored card STAYS in the tree as the template, hidden: cloning it and destroying the
	-- original leaves a second pass through Init with nothing to clone from.
	cardTemplate = sample :: Frame
	cardTemplate.Visible = false
	for _, extra in scroll:GetChildren() do
		if extra:IsA("Frame") and extra ~= cardTemplate then
			extra:Destroy() -- the design ships a dozen filled samples; the roster decides the count
		end
	end

	for _, tab in TABS do
		local holder = panel.Header.ButtonsHolder:FindFirstChild(tab.name)
		if not holder then
			warn(`[InviteFriends] Header.ButtonsHolder.{tab.name} missing — the {tab.label} tab can't be picked`)
		end
		if holder then
			ShadowText.set(holder:FindFirstChild("Txt[Shadow]"), tab.label)
			for _, half in { holder:FindFirstChild("ButtonON"), holder:FindFirstChild("ButtonOFF") } do
				if half and half:IsA("GuiButton") then
					UIAnim.bindButton(half)
					half.Activated:Connect(function()
						if activeSource ~= tab.source then
							UiSound.play(UiSound.TICK, 0.35, 1.3)
							selectTab(tab.source)
						end
					end)
				end
			end
		end
	end

	searchBox = panel.Header.SearchBox:FindFirstChild("TextBox") :: TextBox?
	if searchBox then
		(searchBox :: TextBox):GetPropertyChangedSignal("Text"):Connect(function()
			query = (searchBox :: TextBox).Text:lower()
			requestFill()
		end)
	end

	for _, slot in panel.YourParty.SlotsHolder:GetChildren() do
		if slot:IsA("Frame") then
			table.insert(partySlots, slot)
		end
	end

	local exit = panel:FindFirstChild("ExitButton")
	if exit and exit:IsA("GuiButton") then
		UIAnim.bindButton(exit)
		exit.Activated:Connect(function()
			MenuManager.close(MENU_ID)
		end)
	end

	-- "panel" group: this takes the screen, it doesn't stack on it. It used to be ungrouped so it could
	-- layer over the Play picker, but that also put it outside the group's exclusivity — opening the
	-- garage over it left it up over an unrelated screen still holding the shared modal blur. The
	-- picker round trip is `returnToPlay` above instead.
	MenuManager.register(MENU_ID, {
		group = "panel",
		roots = { panel :: GuiObject, scrim :: GuiObject },
		modal = true,
		freeze = false,
		label = "Invite Friends",
		setOpen = setOpen,
	})
	Log.printf(
		"[InviteFriends] init ok — %d party slots, template=%s, search=%s, exit=%s",
		#partySlots, tostring(cardTemplate ~= nil), tostring(searchBox ~= nil), tostring(exit ~= nil)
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
	-- already drawn them — without this the icon is missing for whoever booted after us.
	local function watch(p: Player)
		p:GetAttributeChangedSignal("DeviceType"):Connect(function()
			repaint()
			paintParty()
		end)
	end
	for _, p in Players:GetPlayers() do
		watch(p)
	end
	Players.PlayerAdded:Connect(function(p)
		watch(p)
		repaint()
	end)
	Players.PlayerRemoving:Connect(repaint)

	Network.OnClientEvent("DuelChallengeResult"):Connect(function(payload)
		if type(payload) == "table" and payload.state == "declined" and MenuManager.isOpen(MENU_ID) then
			Notice.fail(`{payload.name or "They"} declined your 1v1`)
		end
	end)
end

return InviteFriendsController
