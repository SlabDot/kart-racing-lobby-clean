--!strict
--@title: AdminPageActions
--[[@description:
	Every direct effect the panel can fire, one authored Action card each, cloned into a section's
	grid. Cards carry no state of their own beyond the intensity trio, which uses the card art's own
	Selected/Unselected pair.

	One module, four tabs: build() is called once per group ("Player" / "Kart" / "Round" / "Mod"),
	each with its own authored section. They were a single 45-card grid, which is a wall rather than
	a menu.

	Moderation (kick/ban) and anything aimed at EVERYONE go through the two-click confirm, since this
	design has no confirm dialog to put them behind.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local StateArt = require(Controllers.Shared.StateArt)
local KartConfigs = Import("Scripts/Kart/Config/KartConfigs")
local Network = Import("Scripts/Network")
local HitLog = Import("Scripts/Kart/Util/HitLog")
local AdminKit = require(script.Parent.AdminKit)

local AdminPageActions = {}

local INTENSITY_NAMES = { "Mild", "Wild", "Insane" }
-- The onboarding roster's remote (Services/Round/Tutorial/LobbyGuideService), which re-checks admin
-- server-side, and how often the Round page asks for it while it is on screen.
local ROSTER_REMOTE = "OnboardingRoster"
local ROSTER_REFRESH = 2
local SIZE_STEP = 1.4 -- one Bigger/Smaller click; ~4 clicks spans the server's 0.15..6 clamp

-- Kart ids with a spawnable model, in catalogue order. Mirrors AdminVehicleSwap's own hasTemplate
-- gate, so a card is only offered for a swap the server will accept.
local function kartTemplateIds(): { string }
	local base = ReplicatedStorage:FindFirstChild("KartTemplates")
	base = base and base:FindFirstChild("Base")
	if not base then
		return {}
	end
	local ids: { string } = {}
	for _, id in KartConfigs.allKartIds() do
		if base:FindFirstChild(id) then
			table.insert(ids, id)
		end
	end
	return ids
end

export type ModRows = { reason: Frame?, unban: Frame? }

-- The reason kick/ban sends the player, straight into the Roblox kick/ban message. Free text rather
-- than a preset list: it has to be able to say what actually happened. Blank falls back to the
-- server's own wording.
local function buildReason(row: Frame, ctx: AdminKit.Ctx): () -> string
	local holder = row:FindFirstChild("TextBox")
	local box = holder and holder:FindFirstChildWhichIsA("TextBox")
	if not box then
		warn("[AdminPageActions] reason row missing TextBox; kick/ban will send no reason")
		return function()
			return ""
		end
	end

	local heading = AdminKit.title(row)
	if heading then
		heading.Text = "Reason"
	end
	box.Text = ""
	box.PlaceholderText = "shown to the player"

	local apply = row:FindFirstChild("Apply") :: GuiObject?
	if apply then
		local applyLabel = AdminKit.title(apply)
		if applyLabel then
			applyLabel.Text = "Clear"
		end
		local btn = AdminKit.clicker(apply)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			box.Text = ""
		end))
	end

	return function()
		return (string.gsub(box.Text, "^%s*(.-)%s*$", "%1"))
	end
end

-- The Mod tab's typed row (AdminPanel clones it from the authored Volts amount row): a ban target is
-- never in the server to be picked off the target rail, so lifting one takes a name instead.
local function buildUnban(row: Frame, ctx: AdminKit.Ctx)
	local holder = row:FindFirstChild("TextBox")
	local box = holder and holder:FindFirstChildWhichIsA("TextBox")
	local apply = row:FindFirstChild("Apply") :: GuiObject?
	if not (box and apply) then
		warn("[AdminPageActions] unban row missing TextBox / Apply; unbanning disabled")
		return
	end

	local heading = AdminKit.title(row)
	if heading then
		heading.Text = "Unban"
	end
	local applyLabel = AdminKit.title(apply)
	if applyLabel then
		applyLabel.Text = "Unban"
	end
	box.Text = ""
	box.PlaceholderText = "username or UserId"

	local btn = AdminKit.clicker(apply)
	ctx.motion(btn)
	ctx.bind(btn.Activated:Connect(function()
		local who = (string.gsub(box.Text, "%s", ""))
		if #who == 0 then
			ctx.status("Type a username or UserId first", false)
			return
		end
		-- Two clicks like the ban cards: the same mistyped name that bans a stranger unbans one.
		ctx.send({ action = "unban", text = who }, "unban " .. who)
	end))
end

function AdminPageActions.build(section: Frame, ctx: AdminKit.Ctx, group: string, setIntensity: (number) -> (), intensity: () -> number, modRows: ModRows?)
	local grid = section:FindFirstChildOfClass("UIGridLayout")
	local template = AdminKit.template(section, "Action")
	if not (grid and template) then
		warn("[AdminPageActions] Actions section missing Action / UIGridLayout; page disabled")
		return
	end
	local fit = AdminKit.rowFitter(section, grid)

	local order = 0
	local intensityCards: { [number]: GuiObject } = {}

	local function card(label: string, onClick: () -> ()): GuiObject
		order += 1
		local node = AdminKit.clone(template, section, "Action_" .. label, order)
		ctx.track(node)
		local title = AdminKit.title(node)
		if title then
			title.Text = label
		end
		local btn = AdminKit.clicker(node)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(onClick))
		return node
	end

	-- One card per action, label straight onto the art. `fire` is what the card sends; the status
	-- line is written from the label so a new card never needs a second string.
	local function act(label: string, payload: { [string]: any })
		card(label, function()
			ctx.send(payload)
			ctx.status(string.format("%s → %s", label, ctx.targetLabel()))
		end)
	end

	-- Costs two clicks: you can't take these back.
	local function danger(label: string, payload: { [string]: any })
		card(label, function()
			ctx.send(payload, string.format("%s on %s", label, ctx.targetLabel()))
		end)
	end

	local function paintIntensity()
		for lvl, node in intensityCards do
			StateArt.toggle(node, lvl == intensity(), "Selected", "Unselected")
		end
	end

	if group == "Player" then
		-- The trio lives here because everything it scales -- speed, fling, bomb -- is on this tab.
		for lvl, name in INTENSITY_NAMES do
			intensityCards[lvl] = card(name, function()
				setIntensity(lvl)
				paintIntensity()
				ctx.status(name .. " intensity")
			end)
		end

		act("Bring", { action = "bringToMe" })
		act("Go To", { action = "goTo" })
		act("Swap", { action = "swap" })
		act("Shuffle", { action = "shuffle" })
		act("Fling", { action = "launch" })
		act("TP Spam", { action = "scramble" })
		act("Bomb", { action = "bomb" })
		act("Rockets", { action = "rocketRain" })
		act("Mothership", { action = "mothership" })

		act("Speed", { action = "speed" })
		act("Speed Off", { action = "speed", on = false })
		act("Slow", { action = "slow" })
		act("Freeze", { action = "freeze" })
		act("No Cooldown", { action = "cooldown" })
		act("Reset", { action = "reset" })

		act("God On", { action = "god", on = true })
		act("God Off", { action = "god", on = false })

		act("Bigger", { action = "size", step = SIZE_STEP })
		act("Smaller", { action = "size", step = 1 / SIZE_STEP })
		act("Giant", { action = "ability", abilityId = "GiantMode" })
		act("Tiny", { action = "ability", abilityId = "MiniMode" })
		act("Fly", { action = "fly" })
	elseif group == "Kart" then
		act("No Wheels", { action = "removeWheels" })
		act("Add Wheels", { action = "addWheels" })
		act("Delete Car", { action = "deleteCar" })
		act("Restore Car", { action = "restoreCar" })
		act("More Slots", { action = "slots" })

		-- Written on THIS client only, never sent to the server: the attribute arms a console print
		-- plus a world outline, and setting it server-side would do that in everyone's console. The
		-- admin's own client is also the only one running the sim for their kart, so it is the only
		-- one that can answer "what did I just hit" anyway.
		local function localToggle(label: string, attr: string, onStatus: string)
			local node: GuiObject? = nil
			local function paint()
				if node then
					StateArt.toggle(node, Workspace:GetAttribute(attr) == true, "Selected", "Unselected")
				end
			end
			node = card(label, function()
				local on = Workspace:GetAttribute(attr) ~= true
				Workspace:SetAttribute(attr, on)
				paint()
				ctx.status(if on then onStatus else label .. " OFF")
			end)
			paint()
		end
		localToggle("Collision Debug", HitLog.FLAG_ATTR, "Collision debug ON: console + red outline")
		localToggle("Contact Debug", "Kart_ContactDebug", "Contact debug ON: green drawn, yellow we collide, red server, blue you")

		for _, id in kartTemplateIds() do
			local cfg = KartConfigs.descriptorOf(id)
			act("Give " .. ((cfg and cfg.Name) or id), { action = "changeCar", kartId = id })
		end

		-- The timed global event used to be one card PER kart here, at a fixed five minutes. That is a
		-- wall to read rather than a thing to pick from, and it could not express "a kart AND an ability"
		-- or any other duration. It lives on the Global page's Force block now (AdminPageForce), as three
		-- cards that cycle the selection.
	elseif group == "Round" then
		-- The target picker means "who wins" here; EVERYONE falls back to no forced winner server-side.
		danger("Fast Win", { action = "round", op = "fastwin", forceWinner = true })
		danger("End Race", { action = "round", op = "endrace", forceWinner = true })
		act("Skip Phase", { action = "round", op = "skip" })
		danger("End Match", { action = "round", op = "endmatch" })
		-- Ends every live match on the way in, so it costs two clicks like the rest of the teardowns.
		danger("FFA: Everyone", { action = "round", op = "ffa" })

		act("Reroll Dailies", { action = "quest", op = "roll" })
		act("Clear Dailies", { action = "quest", op = "reset" })

		-- Server-wide by nature, so these ignore the selected target.
		act("Lobby Day", { action = "lighting", mode = "day" })
		act("Lobby Night", { action = "lighting", mode = "night" })
		act("Lobby Auto", { action = "lighting", mode = "auto" })

		-- WATCHING. Not `act`, because these do nothing TO the selected player: the status line is
		-- written from the server's reply (which match it found) rather than "-> Everyone".
		local function watchCard(label: string, op: string)
			card(label, function()
				ctx.send({ action = "spectate", op = op })
			end)
		end
		watchCard("Watch Tutorials", "tutorial")
		watchCard("Watch Any Race", "any")
		watchCard("Stop Watching", "stop")

		-- WHO IS ONBOARDING RIGHT NOW, a row each, and clicking one watches THAT person. This panel is
		-- where someone goes to ask what is happening in their server, and the answer for a first-timer
		-- used to be a console line you had to be looking at when it printed.
		--
		-- Only people onboarding are listed: a server full of veterans shows nothing here rather than
		-- forty rows saying "onboarded".
		local rosterRows: { GuiObject } = {}
		local fixedCards = order
		local rosterKey = ""

		local function paintRoster(rows: { [string]: any })
			local list: { { id: number, row: any } } = {}
			for id, row in rows do
				if type(row) == "table" and (row.lessonShort or row.stage ~= "onboarded") then
					table.insert(list, { id = tonumber(id) or 0, row = row })
				end
			end
			-- Mid-first-race first, then by name: the top of the list is the one you can still do
			-- something about while they are still here.
			table.sort(list, function(a, b)
				local ar, br = a.row.lessonShort ~= nil, b.row.lessonShort ~= nil
				if ar ~= br then
					return ar
				end
				return tostring(a.row.name) < tostring(b.row.name)
			end)

			-- Rebuild only on a CHANGE. The refresh is a 2s poll and every rebuild clones a card the
			-- shell then holds for cleanup, so a quiet server would grow that list forever.
			local parts: { string } = {}
			for _, entry in list do
				table.insert(parts, string.format("%d:%s", entry.id,
					tostring(entry.row.lessonShort or entry.row.stage)))
			end
			local key = table.concat(parts, "|")
			if key == rosterKey then
				return
			end
			rosterKey = key

			for _, node in rosterRows do
				node:Destroy()
			end
			rosterRows = {}
			order = fixedCards
			for _, entry in list do
				local row = entry.row
				local node = card(tostring(row.name), function()
					-- `userId`, not `target`: the shell stamps the rail's selection onto every payload,
					-- and a row means the person printed on it.
					ctx.send({ action = "spectate", op = "player", userId = entry.id })
				end)
				local title = AdminKit.title(node)
				if title then
					title.TextWrapped = true -- two lines: who, then where they are
					title.Text = string.format("%s\n%s", tostring(row.name),
						tostring(row.lessonShort or (if row.racing then "racing" else row.stage)))
				end
				-- The card art's own two-state pair, so being mid-first-race is drawn rather than tinted.
				StateArt.toggle(node, row.lessonShort ~= nil, "Selected", "Unselected")
				table.insert(rosterRows, node)
			end
			fit(order)
		end

		-- Polled only while this page is the one on screen (a category reveals its body frame), so the
		-- panel sitting open on another tab costs nothing.
		local acc, pending = ROSTER_REFRESH, false
		ctx.bind(RunService.Heartbeat:Connect(function(dt)
			if not section.Visible or pending then
				return
			end
			acc += dt
			if acc < ROSTER_REFRESH then
				return
			end
			acc = 0
			pending = true
			task.spawn(function()
				local ok, rows = Network.invoke(ROSTER_REMOTE)
				pending = false
				if ok and type(rows) == "table" then
					paintRoster(rows)
				end
			end)
		end))
	elseif group == "Mod" then
		local reasonRow = modRows and modRows.reason
		local reason = if reasonRow then buildReason(reasonRow, ctx) else nil

		-- Read at click time, not at build time, and re-read on the confirming click — so a reason
		-- typed after arming the card still travels with it.
		local function moderate(label: string, payload: { [string]: any })
			card(label, function()
				local why = if reason then reason() else ""
				payload.text = if #why > 0 then why else nil
				ctx.send(payload, string.format("%s on %s", label, ctx.targetLabel()))
			end)
		end

		-- WATCH THE PERSON YOU ARE ABOUT TO ACT ON. The Round tab can already watch a tutorial, the
		-- first live race it finds, or a named first-timer off the onboarding roster -- none of which
		-- is "the player this report is about", who is the one already selected on the rail here.
		--
		-- `card`, not `moderate`: watching costs the watched player nothing, so it does not spend the
		-- two-click confirm the kick/ban cards do. It also names the userId rather than leaning on the
		-- rail stamp, because the server reads spectate off `userId` alone (see AdminActions).
		card("Watch Player", function()
			local target = ctx.target()
			if type(target) ~= "number" then
				ctx.status("pick ONE player to watch", false)
				return
			end
			ctx.send({ action = "spectate", op = "player", userId = target })
		end)
		-- Its pair, or watching from here would have to be stopped from the Round tab.
		card("Stop Watching", function()
			ctx.send({ action = "spectate", op = "stop" })
		end)

		moderate("Kick", { action = "kick" })
		moderate("Ban 1 Day", { action = "ban", amount = 1 })
		moderate("Ban Forever", { action = "ban" })
		local unbanRow = modRows and modRows.unban
		if unbanRow then
			buildUnban(unbanRow, ctx)
		end
	else
		warn(string.format("[AdminPageActions] unknown group %q; page left empty", group))
	end

	fit(order)
	paintIntensity()
end

return AdminPageActions
