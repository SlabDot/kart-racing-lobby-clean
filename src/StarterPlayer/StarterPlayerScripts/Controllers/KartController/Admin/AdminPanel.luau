--!strict
--@title: AdminPanel
--[[@description:
	Shell for the authored admin panel at StarterGui.DebugUI.Admin: the left category rail, the
	right-hand target rail (AdminTargets), the GlobalMode toggle and the header. The pages themselves
	live one file each (AdminPage* / AdminScreen*) and are handed an AdminKit.Ctx.

	Everything funnels to one remote, AdminActionRequest(payload); the server re-checks admin
	authority and owns all tuning, so this UI is a dumb sender. Opens targeting YOU. Anything
	irreversible, and anything aimed at EVERYONE, costs two clicks -- this design has no confirm
	dialog, so the status line is the whole safety net. Toggle with P or the left-aligned topbar icon
	(both admin-gated); missing structure disables the panel gracefully.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Icon = require(ReplicatedStorage.Scripts.Utilities.ClientModuleUtils._Icon) -- TopbarPlus v3
local IconConfig = require(ReplicatedStorage.Config.IconConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local StateArt = require(Controllers.Shared.StateArt)
local MenuManager = require(Controllers.Shared:WaitForChild("MenuManager"))
local UIAnim = require(Controllers.Shared:WaitForChild("UIAnim"))
local Notice = require(Controllers.Shared:WaitForChild("Notice"))
local AdminKit = require(script.Parent.AdminKit)
local AdminTargets = require(script.Parent.AdminTargets)
local AdminPageActions = require(script.Parent.AdminPageActions)
local AdminPageAbilities = require(script.Parent.AdminPageAbilities)
local AdminPageStats = require(script.Parent.AdminPageStats)
local AdminPageVolts = require(script.Parent.AdminPageVolts)
local AdminPageFootball = require(script.Parent.AdminPageFootball)
local AdminPageGlobal = require(script.Parent.AdminPageGlobal)
local AdminPagePolls = require(script.Parent.AdminPagePolls)
local AdminPageChaos = require(script.Parent.AdminPageChaos)
local AdminPageForce = require(script.Parent.AdminPageForce)
local AdminPageFfa = require(script.Parent.AdminPageFfa)
local AdminPageGunner = require(script.Parent.AdminPageGunner)
local AdminPageDrift = require(script.Parent.AdminPageDrift)
local AdminScope = require(script.Parent.AdminScope)
local AdminScreenGift = require(script.Parent.AdminScreenGift)
local AdminScreenPicker = require(script.Parent.AdminScreenPicker)
local AdminScreenRoles = require(script.Parent.AdminScreenRoles)

local AdminPanel = {}

export type Handle = { detach: () -> () }

local TOGGLE_KEY = Enum.KeyCode.P

-- Mirrors the settings gear (SettingsController), on the other side of the topbar: same widget size
-- and the same image scale, so the two topbar buttons read as a pair.
local ICON_IMAGE = "rbxassetid://13275855991"
local ICON_IMAGE_SCALE = 0.7
local ICON_SIZE = 44
local ICON_ORDER = 1
local EVERYONE = "all" -- sentinel target meaning "every player in the server"
local STATUS_HOLD = 5

-- Category rail button -> the header label and body frame it reveals inside Main. `extra` lists frames
-- shown between the two, for a page the art draws as widgets plus a card grid.
-- The four action groups are one page module each: 45 cards on a single tab was a wall to read.
-- `header` and `body` are optional: the Server tab's page is laid out by hand (see paintMain), so it
-- names neither. Annotated rather than inferred, or the first row's shape becomes the type and a row
-- without those two fields stops compiling.
type Category = { id: string, header: string?, body: string?, extra: { string }? }

local CATEGORIES: { Category } = {
	{ id = "Player", header = "PlayerText", body = "Player" },
	-- The Drift bench sits ABOVE the Kart cards (extras take LayoutOrder 2.., the body 9) and only
	-- exists in Studio -- a missing extra is skipped, so the entry costs a live panel nothing.
	{ id = "Kart", header = "KartText", body = "Kart", extra = { "DriftText", "Drift" } },
	{ id = "Round", header = "RoundText", body = "Round" },
	{ id = "Mod", header = "ModText", body = "Mod", extra = { "ModReason", "ModUnban" } },
	{ id = "Abilities", header = "AbilitiesText", body = "Abilities" },
	{ id = "Volts", header = "VoltsText", body = "Volts", extra = { "VoltsAmount" } },
	{ id = "Stats", header = "StatsText", body = "Stats" },
	{ id = "Football", header = "FootballText", body = "Football" },
	-- No header/body: this one's page is a dozen sections in a fixed order, which the header/body/extra
	-- scheme above cannot express (it pins body to LayoutOrder 9, in the middle of them). paintMain
	-- lays it out explicitly instead; the entry is here so the tab lights and unlights like the rest.
	{ id = "Server" },
}

-- The rail button for the Server tab is CLONED from this one: the design predates the tab, and an
-- authored button carries the rail's own art, its Selected pair and its hover.
local RAIL_TEMPLATE = "Round"

-- Actions that mean the same thing whoever is selected, so pointing at EVERYONE is not a wider blast
-- and does not need confirming.
local SAFE_ON_ALL = { announce = true, lighting = true, football = true, round = true, spectate = true }

local function findRemote(name: string): RemoteEvent?
	local events = ReplicatedStorage:FindFirstChild("Events")
	local r = events and events:FindFirstChild(name)
	return if r and r:IsA("RemoteEvent") then r else nil
end

function AdminPanel.attach(): Handle
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui") :: PlayerGui
	local conns: { RBXScriptConnection } = {}
	local clones: { Instance } = {}
	local unbinds: { () -> () } = {}

	local debugUi = playerGui:WaitForChild("DebugUI", 10)
	local gui = debugUi and debugUi:FindFirstChild("Admin") :: Frame?

	-- The previous code-built panel is still authored here and still ships Visible; nothing drives
	-- it any more, so it would just sit over the screen.
	local legacy = debugUi and debugUi:FindFirstChild("AdminPanel") :: GuiObject?
	if legacy then
		legacy.Visible = false
		table.insert(conns, legacy:GetPropertyChangedSignal("Visible"):Connect(function()
			legacy.Visible = false
		end))
	end

	-- Replaced by the topbar icon below; the authored button is still in DebugUI and still ships
	-- Visible, so it would sit in the corner doing nothing.
	local toggleBtn = debugUi and debugUi:FindFirstChild("ToggleBtn") :: GuiObject?
	if toggleBtn then
		toggleBtn.Visible = false
	end

	-- DELIVERED, NOT SHIPPED. The panel is 1105 instances and only staff can open it, so it no longer
	-- rides StarterGui into everyone's PlayerGui — AdminAuth clones it in for admins alone. Its absence
	-- is therefore the correct and silent case for almost every player, and for an admin it only means
	-- the clone has not landed yet. Re-attach off a signal rather than hold the boot thread waiting:
	-- this runs on KartController's Init. Everything above still had to run — the dead legacy frame
	-- ships Visible and this is what puts it away.
	if not gui then
		local handle: Handle = { detach = function()
			for _, c in conns do
				c:Disconnect()
			end
			conns = {}
		end }
		if debugUi then
			local conn: RBXScriptConnection
			conn = debugUi.ChildAdded:Connect(function(child)
				if child.Name == "Admin" then
					conn:Disconnect()
					handle = AdminPanel.attach()
				end
			end)
			table.insert(conns, conn)
		end
		return { detach = function()
			handle.detach()
		end }
	end

	local header = gui and gui:FindFirstChild("Header") :: Frame?
	local closeBtn = header and header:FindFirstChild("Close") :: GuiObject?
	local rail = gui and gui:FindFirstChild("Categories") :: Frame?
	local targetRail = gui and gui:FindFirstChild("Players") :: ScrollingFrame?
	local main = gui and gui:FindFirstChild("Main") :: ScrollingFrame?
	local globalSection = main and main:FindFirstChild("Global") :: Frame?
	local pollsSection = main and main:FindFirstChild("Polls") :: Frame?
	local globalToggle = main and main:FindFirstChild("GlobalMode") :: GuiObject?
	if not (gui and header and closeBtn and rail and targetRail and main) then
		warn("[AdminPanel] DebugUI.Admin missing expected structure; panel disabled")
		if gui then
			gui.Visible = false
		end
		return { detach = function() end }
	end

	-- AdminKit.clicker hands back whatever the art made clickable, and half the time that is a
	-- transparent surface OVER the widget (the header Close is an ImageLabel with a bare TextButton
	-- inside it; ability cards get a synthesised one). Scaling a transparent node shows nothing, which
	-- is why those buttons looked dead — so the reaction goes on the widget the surface covers.
	local function motion(button: GuiButton, opts: any?)
		local o: any = opts or {}
		if not o.target then
			local drawn = button.BackgroundTransparency < 1
				or (button:IsA("ImageButton") and (button :: ImageButton).Image ~= "")
			local parent = button.Parent
			if not drawn and parent and parent:IsA("GuiObject") then
				o.target = parent
			end
		end
		table.insert(unbinds, UIAnim.bindButton(button, o))
	end
	local function track(inst: Instance)
		table.insert(clones, inst)
	end
	local function bind(c: RBXScriptConnection)
		table.insert(conns, c)
	end

	local selectedTarget: (number | string) = player.UserId
	local intensity = 2 -- Wild
	local targetListeners: { () -> () } = {}

	-- The design ships no status label and the header title is a 186px TextScaled box, which turns a
	-- sentence into an unreadable smear -- so build one, wearing a section header's authored styling
	-- rather than a colour invented here. It only shows while a message is live, so it costs the
	-- layout nothing at rest. Feedback and the two-click confirms both land here; without it the
	-- panel cannot tell an admin that a click armed rather than fired.
	local statusLbl: TextLabel? = nil
	do
		local style = main:FindFirstChild("PlayerText")
		if style and style:IsA("TextLabel") then
			local lbl = style:Clone()
			lbl.Name = "StatusLine"
			lbl.Text = ""
			lbl.Visible = false
			lbl.TextWrapped = false
			lbl.TextTruncate = Enum.TextTruncate.AtEnd
			lbl.AnchorPoint = Vector2.new(0.5, 0)
			lbl.Position = UDim2.fromScale(0.5, 0.130)
			lbl.Size = UDim2.fromScale(0.92, 0.030)
			lbl.ZIndex = 50
			lbl.Parent = gui
			track(lbl)
			statusLbl = lbl
		end
	end

	-- The target ECHO keeps the label. It is not feedback: it fires on every rail click while an admin
	-- scrolls the player list, and four stacked toasts is not what "I picked someone" should look like.
	-- `token` is what stops an older message's timer from clearing a newer one.
	local statusToken = 0
	local function echoTarget(msg: string)
		local lbl = statusLbl
		if not lbl then
			return
		end
		lbl.Text = msg
		lbl.Visible = true
		statusToken += 1
		local mine = statusToken
		task.delay(STATUS_HOLD, function()
			if statusToken == mine and lbl.Parent then
				lbl.Visible = false
			end
		end)
	end

	-- Pass/fail feedback is a toast. `good == false` is the only thing that reads as a failure: five
	-- call sites pass no flag at all and are confirmations of an action that fired, so the default has
	-- to be green. This flag used to be accepted and DISCARDED (the parameter was literally named
	-- `_good`), which is why "Type a message first" arrived looking exactly like "+500 Volts → Bob".
	--
	-- The message IS the toast, with no "Admin" verdict in front of it. Every message here is already a
	-- whole sentence, and a toast is one line of about forty characters — a title that spends a sixth of
	-- it saying where the press came from is a sixth the panel on screen has already said.
	local function setStatus(msg: string, good: boolean?)
		if good == false then
			Notice.fail(msg, { icon = IconConfig.GEAR })
		else
			Notice.ok(msg, { icon = IconConfig.CHECK })
		end
	end

	local function targetLabel(): string
		if selectedTarget == EVERYONE then
			return "EVERYONE"
		end
		local p = Players:GetPlayerByUserId(selectedTarget :: number)
		return if p then p.DisplayName else tostring(selectedTarget)
	end

	local function describe(payload: { [string]: any }): string
		local detail = payload.abilityId or payload.kartId or payload.roleId or payload.op
			or payload.kind or payload.mode
		return if detail
			then string.format("%s (%s)", tostring(payload.action), tostring(detail))
			else tostring(payload.action)
	end

	local armedKey: string? = nil
	local armedAt = 0

	local function fire(payload: { [string]: any })
		local remote = findRemote("AdminActionRequest")
		if not remote then
			setStatus("AdminActionRequest remote not ready yet", false)
			return
		end
		-- A card that named its own target MEANS it: the Chaos page's "Speed: Everyone" is server-wide
		-- whatever the rail has picked, and overwriting it here made it quietly aim at one player.
		payload.target = payload.target or selectedTarget
		payload.intensity = intensity
		remote:FireServer(payload)
	end

	local function send(payload: { [string]: any }, confirm: string?)
		local why = confirm
		if not why and selectedTarget == EVERYONE and not SAFE_ON_ALL[payload.action] then
			why = string.format("%s on EVERYONE", describe(payload))
		end
		if not why then
			fire(payload)
			return
		end
		local key = why
		if armedKey == key and os.clock() - armedAt < AdminKit.ARM_WINDOW then
			armedKey = nil
			fire(payload)
			return
		end
		armedKey, armedAt = key, os.clock()
		setStatus("Click again to confirm: " .. why, false)
	end

	-- "Which kart?" as a screen. Cloned from Gift because that screen already IS this shape -- a
	-- category row, a search box, a grid of cards and a Back button -- so the picker needs nothing
	-- authored and the two look alike for free.
	local picker: GuiObject? = nil
	do
		local source = gui:FindFirstChild("Gift")
		if source and source:IsA("Frame") and not gui:FindFirstChild("Picker") then
			local copy = source:Clone()
			copy.Name = "Picker"
			copy.Visible = false
			copy.Parent = gui
			track(copy)
			picker = copy
		end
	end

	local screens = {
		Main = main,
		Gift = gui:FindFirstChild("Gift") :: GuiObject?,
		Roles = gui:FindFirstChild("Roles") :: GuiObject?,
		Picker = picker,
	}
	local function show(name: string)
		for id, frame in screens do
			if frame then
				frame.Visible = id == name
			end
		end
	end

	local ctx: AdminKit.Ctx = {
		send = send,
		status = setStatus,
		targetLabel = targetLabel,
		target = function()
			return selectedTarget
		end,
		onTargetChange = function(cb)
			table.insert(targetListeners, cb)
		end,
		track = track,
		bind = bind,
		motion = motion,
		show = show,
	}

	-- Categories reveal one header/body pair inside Main; GlobalMode swaps the whole of Main for the
	-- server-wide page and is the only child that stays visible across both.
	local currentCategory = CATEGORIES[1].id
	-- The Server tab IS the old global mode; nothing else toggles it any more.
	local function serverTab(): boolean
		return currentCategory == "Server"
	end
	-- Declared here, filled in below: paintMain closes over them, and a local declared after it would
	-- be a global lookup from inside it -- nil, silently, for the whole session.
	local chaosSection: Frame? = nil
	local chaosHeader: GuiObject? = nil
	local gunnerSection: Frame? = nil
	local gunnerHeader: GuiObject? = nil
	local forceSection: Frame? = nil
	local forceHeader: GuiObject? = nil
	local stockRow: Frame? = nil
	local stockPickRow: Frame? = nil
	local wheelRows: { Frame? } = {}
	local voltPlaceRow: Frame? = nil
	local voltMinutesRow: Frame? = nil
	local pollRow: Frame? = nil
	local forceRow: Frame? = nil
	local forcePickRow: Frame? = nil
	local chaosRow: Frame? = nil
	local ffaSection: Frame? = nil
	local ffaHeader: GuiObject? = nil
	local ffaRow: Frame? = nil
	local driftSection: Frame? = nil
	local railBtns: { [string]: GuiObject } = {}

	local function paintMain()
		for _, cat in CATEGORIES do
			local on = cat.id == currentCategory
			-- nil for the Server tab, and FindFirstChild(nil) THROWS rather than returning nil.
			local head = if cat.header then main:FindFirstChild(cat.header) :: GuiObject? else nil
			local body = if cat.body then main:FindFirstChild(cat.body) :: GuiObject? else nil
			if head then
				head.Visible = on
				head.LayoutOrder = 1
			end
			if body then
				body.Visible = on
				body.LayoutOrder = 9
			end
			for i, name in cat.extra or {} do
				local extra = main:FindFirstChild(name) :: GuiObject?
				if extra then
					extra.Visible = on
					extra.LayoutOrder = 1 + i
				end
			end
			local btn = railBtns[cat.id]
			if btn then
				StateArt.toggle(btn, on, "Selected", "UIGradient")
			end
		end
		-- The Server tab, in reading order: say something, ask something, then the timed events. Laid
		-- out by hand because these are a dozen separate authored and borrowed widgets, and the
		-- header/body/extra scheme every other category uses cannot order that many.
		--
		-- Any entry can be nil: each is either authored (a design may not ship it) or a clone of one.
		local onServer = serverTab()
		local serverRows: { GuiObject? } = {
			-- The Volt event's two typed rows follow the section, whose last widget is the Events button
			-- that reads them; the stock pair follows those. The section itself holds the announcement
			-- and that Events card -- AdminPageGlobal.regroup lifts the stock half out of the middle of
			-- it, which is what lets these four sit in two blocks instead of interleaving.
			globalSection, voltPlaceRow, voltMinutesRow, stockPickRow, stockRow,
			wheelRows[1], wheelRows[2],
			pollsSection, pollRow,
			forceHeader, forcePickRow, forceRow, forceSection,
			ffaHeader, ffaRow, ffaSection,
			chaosHeader, chaosRow, chaosSection,
			gunnerHeader, gunnerSection,
		}
		for i, node in serverRows do
			if node then
				node.Visible = onServer
				node.LayoutOrder = i
			end
		end
		-- The authored "global on/off at the top", repurposed. It used to switch PAGES, which the rail
		-- tab does now; it is the REACH switch, and it governs every block below it. First thing on the
		-- page and nowhere else, so there is one of it and it is above what it decides.
		if globalToggle then
			globalToggle.Visible = onServer
			globalToggle.LayoutOrder = 0
			StateArt.toggle(globalToggle, AdminScope.isGlobal(), "On", "Off")
			local label = AdminKit.title(globalToggle)
			if label then
				label.Text = AdminScope.label()
			end
		end
		main.CanvasPosition = Vector2.zero
	end

	-- Before the loop below, which binds whatever the rail holds: the tab has to exist to be bound.
	-- Everything server-wide used to hide behind the `Global: ON` toggle, which is a MODE and reads as
	-- one -- you had to know it was there, and while it was on the rail still showed a category as
	-- selected. A tab is what the rest of the panel already is.
	do
		local source = rail:FindFirstChild(RAIL_TEMPLATE)
		if source and source:IsA("GuiObject") and not rail:FindFirstChild("Server") then
			local copy = source:Clone()
			copy.Name = "Server"
			copy.LayoutOrder = 99 -- last in the rail; it is the odd one out and reads better at the end
			copy.Parent = rail
			track(copy)
			local label = AdminKit.title(copy)
			if label then
				label.Text = "Server"
			end
		end
	end

	for _, cat in CATEGORIES do
		local btn = rail:FindFirstChild(cat.id) :: GuiObject?
		if not btn then
			continue
		end
		railBtns[cat.id] = btn
		local clicker = AdminKit.clicker(btn)
		motion(clicker)
		bind(clicker.Activated:Connect(function()
			currentCategory = cat.id
			show("Main")
			paintMain()
		end))
	end

	if globalToggle then
		local clicker = AdminKit.clicker(globalToggle)
		motion(clicker)
		bind(clicker.Activated:Connect(function()
			-- No repaint here: the listener below is what redraws, so the switch cannot end up drawn
			-- from the click path and from the module in two slightly different ways.
			AdminScope.toggle()
		end))
	end
	-- Repainted from the module too, so the switch still tells the truth if anything else ever moves it.
	AdminScope.onChange("panel", paintMain)

	local function backFrom(screen: GuiObject?)
		local back = screen and screen:FindFirstChild("Back") :: GuiObject?
		if not back then
			return
		end
		local clicker = AdminKit.clicker(back)
		motion(clicker)
		bind(clicker.Activated:Connect(function()
			-- Leaving without choosing has to drop the pending request, or the next thing to open the
			-- picker would answer whoever opened it last.
			AdminScreenPicker.cancel()
			show("Main")
		end))
	end
	backFrom(screens.Gift)
	backFrom(screens.Roles)
	backFrom(screens.Picker)

	local targets = AdminTargets.attach({
		rail = targetRail,
		everyone = EVERYONE,
		select = function(value)
			selectedTarget = value
			echoTarget("Target: " .. targetLabel())
			for _, listener in targetListeners do
				listener()
			end
		end,
		selected = function()
			return selectedTarget
		end,
		track = track,
		bind = bind,
		motion = motion,
	})

	-- The Mod tab is a card grid with nowhere to type: an unban target is never in the server to be
	-- picked off the target rail, and kick/ban carry a typed reason — so both borrow the authored
	-- Volts amount row as a text field.
	local function borrowRow(name: string): Frame?
		local source = main:FindFirstChild("VoltsAmount")
		if not (source and source:IsA("Frame")) then
			return nil
		end
		local row = source:Clone()
		row.Name = name
		row.Visible = false
		row.Parent = main
		track(row)
		return row
	end
	local reasonRow = borrowRow("ModReason")
	local unbanRow = borrowRow("ModUnban")

	-- Neither the Chaos block nor the Force block has an authored section: the design predates every
	-- command on them. Borrowed the same way the Mod rows are -- a copy of an existing grid section,
	-- which brings the Action card template, the UIGridLayout and the section's own proportions with
	-- it, so neither page needs a look of its own. Cloned BEFORE the Round page is built:
	-- AdminKit.template destroys the spare Action cards it finds, and a copy taken afterwards would
	-- have no template left to clone from.
	local function borrowSection(name: string, heading: string): (Frame?, GuiObject?)
		local body: Frame? = nil
		local head: GuiObject? = nil
		local source = main:FindFirstChild("Round")
		if source and source:IsA("Frame") then
			local copy = source:Clone()
			copy.Name = name
			copy.Visible = false
			copy.Parent = main
			track(copy)
			body = copy
		end
		-- An empty heading means the block has no header of its own (the poll's reach switch sits under
		-- the Polls section's own title), and a blank label in the list is worse than none.
		local sourceHead = if #heading > 0 then main:FindFirstChild("RoundText") else nil
		if sourceHead and sourceHead:IsA("GuiObject") then
			local copy = sourceHead:Clone()
			copy.Name = name .. "Text"
			copy.Visible = false
			copy.Parent = main
			track(copy)
			local label = if copy:IsA("TextLabel") then copy else AdminKit.title(copy)
			if label then
				label.Text = heading
			end
			head = copy
		end
		return body, head
	end
	forceSection, forceHeader = borrowSection("Force", "~ Force everyone ~")
	chaosSection, chaosHeader = borrowSection("Chaos", "~ Chaos ~")
	-- Last, and its header says who it aims at: it is the only block on this tab that answers the
	-- player rail rather than the reach switch.
	gunnerSection, gunnerHeader = borrowSection("Gunner", "~ Gunner (selected player) ~")
	if RunService:IsStudio() then
		driftSection = borrowSection("Drift", "~ Drift bench (Studio, you only) ~")
	end
	-- The typed duration + countdown each of those two blocks needs. The Action grid has nowhere to
	-- type, and a card per duration is a menu of guesses rather than an answer -- so both borrow the
	-- authored Volts amount row, which already ships a box, a button and a heading.
	ffaSection, ffaHeader = borrowSection("Ffa", "~ Free-for-all ~")
	voltMinutesRow = borrowRow("VoltMinutes")
	stockRow = borrowRow("StockTime")
	stockPickRow = borrowRow("StockPick")
	wheelRows = { borrowRow("WheelBasic"), borrowRow("WheelGold") }
	voltPlaceRow = borrowRow("VoltPlace")
	pollRow = borrowRow("PollScope")
	forcePickRow = borrowRow("ForcePick")
	forceRow = borrowRow("ForceMinutes")
	chaosRow = borrowRow("DiscoMinutes")
	ffaRow = borrowRow("FfaFill")

	for _, group in { "Player", "Kart", "Round", "Mod" } do
		local section = main:FindFirstChild(group) :: Frame?
		if section then
			AdminPageActions.build(section, ctx, group, function(lvl)
				intensity = lvl
			end, function()
				return intensity
			end, if group == "Mod" then { reason = reasonRow, unban = unbanRow } else nil)
		end
	end
	local voltsSection = main:FindFirstChild("Volts") :: Frame?
	if voltsSection then
		AdminPageVolts.build(voltsSection, main:FindFirstChild("VoltsAmount") :: Frame?, ctx)
	end
	local abilitiesSection = main:FindFirstChild("Abilities") :: Frame?
	if abilitiesSection then
		AdminPageAbilities.build(abilitiesSection, ctx)
	end
	local statsSection = main:FindFirstChild("Stats") :: Frame?
	if statsSection then
		AdminPageStats.build(statsSection, ctx)
	end
	local footballSection = main:FindFirstChild("Football") :: Frame?
	if footballSection then
		AdminPageFootball.build(footballSection, ctx)
	end
	if globalSection then
		AdminPageGlobal.build(globalSection, voltPlaceRow, stockRow, voltMinutesRow, stockPickRow,
			wheelRows, ctx)
	end
	if pollsSection then
		AdminPagePolls.build(pollsSection, pollRow, ctx)
	end
	if forceSection then
		AdminPageForce.build(forceSection, forceRow, forcePickRow, ctx)
	end
	if ffaSection then
		AdminPageFfa.build(ffaSection, ffaRow, ctx)
	end
	if chaosSection then
		AdminPageChaos.build(chaosSection, chaosRow, ctx)
	end
	if gunnerSection then
		AdminPageGunner.build(gunnerSection, ctx)
	end
	if driftSection then
		AdminPageDrift.build(driftSection, ctx)
	end
	if screens.Gift then
		AdminScreenGift.build(screens.Gift :: Frame, ctx)
	end
	if screens.Roles then
		AdminScreenRoles.build(screens.Roles :: Frame, ctx)
	end
	if picker then
		AdminScreenPicker.build(picker :: Frame, ctx)
	end

	show("Main")
	paintMain()

	local function setOpen(open: boolean)
		gui.Visible = open
		if open then
			show("Main")
			targets.refresh()
			echoTarget("Target: " .. targetLabel())
		end
	end
	-- Authored Visible so the design can be edited in Studio, and MenuManager records open=false on
	-- register without ever calling setOpen -- so close it here or an admin spawns open with the
	-- manager disagreeing.
	setOpen(false)

	local closeClicker = AdminKit.clicker(closeBtn)
	-- Wider than the shared hover and a tilt on press: the X is the one control that has to read as
	-- hit from the corner of your eye, since it is what you reach for while looking at something else.
	motion(closeClicker, { hover = 1.14, press = 0.88, wobble = 10 })
	bind(closeClicker.Activated:Connect(function()
		MenuManager.close("AdminPanel")
	end))

	-- Left side of the topbar, opposite the settings gear. oneClick = momentary, so each press is a
	-- plain toggle rather than a selected/deselected state the panel would have to stay in sync with.
	local adminIcon = Icon.new()
	adminIcon:setImage(ICON_IMAGE)
	adminIcon:setImageScale(ICON_IMAGE_SCALE)
	adminIcon:modifyTheme({
		{ "Widget", "MinimumWidth", ICON_SIZE },
		{ "Widget", "MinimumHeight", ICON_SIZE },
		{ "Widget", "DesiredWidth", ICON_SIZE },
	})
	adminIcon:setCaption("Admin")
	adminIcon:setCaptionHint(TOGGLE_KEY)
	adminIcon:align("Left")
	adminIcon:setOrder(ICON_ORDER)
	adminIcon:oneClick(true)
	adminIcon:setEnabled(false)
	adminIcon.selected:Connect(function()
		MenuManager.toggle("AdminPanel")
	end)
	do
		local click = adminIcon:getInstance("ClickRegion") :: GuiButton?
		local spot = adminIcon:getInstance("IconSpot") :: GuiObject?
		if click and spot then
			table.insert(unbinds, UIAnim.bindButton(click, { hover = 1, press = 0.9, target = spot }))
		end
	end

	-- Server feedback: AdminActions relays a one-line summary of each request.
	local function bindResult(): boolean
		local r = findRemote("AdminActionResult")
		if not r then
			return false
		end
		bind(r.OnClientEvent:Connect(function(msg, good)
			if type(msg) == "string" then
				setStatus(msg, good == true)
			end
		end))
		return true
	end
	if not bindResult() then
		local events = ReplicatedStorage:FindFirstChild("Events")
		if events then
			local addConn: RBXScriptConnection
			addConn = events.ChildAdded:Connect(function(child)
				if child:IsA("RemoteEvent") and child.Name == "AdminActionResult" then
					addConn:Disconnect()
					bindResult()
				end
			end)
			bind(addConn)
		end
	end

	local function applyAdminState()
		local isAdmin = player:GetAttribute("IsAdmin") == true
		adminIcon:setEnabled(isAdmin)
		if isAdmin then
			-- freeze = false: the panel is a tool you keep open while driving/walking around to see what an
			-- action did, not somewhere you go.
			MenuManager.register("AdminPanel", { key = TOGGLE_KEY, group = "panel", freeze = false,
				roots = { gui :: Instance }, setOpen = setOpen })
		else
			setOpen(false)
			MenuManager.unregister("AdminPanel")
		end
	end
	applyAdminState()
	bind(player:GetAttributeChangedSignal("IsAdmin"):Connect(applyAdminState))

	return {
		detach = function()
			MenuManager.unregister("AdminPanel")
			for _, c in conns do
				c:Disconnect()
			end
			conns = {}
			for _, u in unbinds do
				u()
			end
			unbinds = {}
			for _, inst in clones do
				if inst and inst.Parent then
					inst:Destroy()
				end
			end
			clones = {}
			gui.Visible = false
			adminIcon:destroy()
		end,
	}
end

return AdminPanel
