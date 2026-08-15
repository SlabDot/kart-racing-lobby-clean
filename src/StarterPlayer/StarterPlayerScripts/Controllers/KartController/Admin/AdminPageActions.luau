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

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local StateArt = require(Controllers.Shared.StateArt)
local KartConfigs = Import("Scripts/Kart/Config/KartConfigs")
local AdminKit = require(script.Parent.AdminKit)

local AdminPageActions = {}

local INTENSITY_NAMES = { "Mild", "Wild", "Insane" }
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

		for _, id in kartTemplateIds() do
			local cfg = KartConfigs.descriptorOf(id)
			act("Give " .. ((cfg and cfg.Name) or id), { action = "changeCar", kartId = id })
		end
	elseif group == "Round" then
		-- The target picker means "who wins" here; EVERYONE falls back to no forced winner server-side.
		danger("Fast Win", { action = "round", op = "fastwin", forceWinner = true })
		danger("End Race", { action = "round", op = "endrace", forceWinner = true })
		act("Skip Phase", { action = "round", op = "skip" })
		danger("End Match", { action = "round", op = "endmatch" })

		act("Reroll Dailies", { action = "quest", op = "roll" })
		act("Clear Dailies", { action = "quest", op = "reset" })

		-- Server-wide by nature, so these ignore the selected target.
		act("Lobby Day", { action = "lighting", mode = "day" })
		act("Lobby Night", { action = "lighting", mode = "night" })
		act("Lobby Auto", { action = "lighting", mode = "auto" })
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
