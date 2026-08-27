--!strict
--@title: AdminPageGunner
--[[@description:
	The back-seat rider, both ends of it. Put the selected player on YOUR kart, or climb onto THEIRS,
	and end whichever ride you are in.

	Its own block because it is the one thing on this tab aimed at ONE PERSON. Everything else here
	obeys the reach switch at the top and lands on a room; these three obey the target rail on the
	left, and three cards that looked like their neighbours but answered a different control was a
	trap -- so they carry the selected player's NAME and sit under their own header.

	There is no reach switch here and there should not be: a ride is two players welded together on
	one server, and "every server" is not a thing it could mean.

	The third card is the live state as well as the button. It reads the ride off the two replicated
	attributes GunnerService keeps on the players themselves, so it is right even when the ride was
	started from chat (`/gunner`) or by a duo match rather than from this panel.
]]

local Players = game:GetService("Players")

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local StateArt = require(Controllers.Shared.StateArt)
local GunnerConfig = Import("Config/GunnerConfig")
local AdminKit = require(script.Parent.AdminKit)

local AdminPageGunner = {}

local player = Players.LocalPlayer

-- Whoever is on MY back seat, or nil.
local function myRider(): Player?
	local id = player:GetAttribute(GunnerConfig.DriverAttr)
	return if typeof(id) == "number" then Players:GetPlayerByUserId(id) else nil
end

-- Whose kart I am riding, or nil.
local function myDriver(): Player?
	local id = player:GetAttribute(GunnerConfig.RiderAttr)
	return if typeof(id) == "number" then Players:GetPlayerByUserId(id) else nil
end

function AdminPageGunner.build(section: Frame, ctx: AdminKit.Ctx)
	local grid = section:FindFirstChildOfClass("UIGridLayout")
	local template = AdminKit.template(section, "Action")
	if not (grid and template) then
		warn("[AdminPageGunner] Gunner section missing Action / UIGridLayout; page disabled")
		return
	end
	local fit = AdminKit.rowFitter(section, grid)

	local order = 0
	local function card(key: string, onClick: () -> ()): GuiObject
		order += 1
		local node = AdminKit.clone(template, section, "Gunner_" .. key, order)
		ctx.track(node)
		AdminKit.capText(AdminKit.title(node))
		local btn = AdminKit.clicker(node)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(onClick))
		return node
	end

	local grabCard = card("Grab", function()
		ctx.send({ action = "gunner", op = "mount" })
		ctx.status(string.format("Gunner: %s", ctx.targetLabel()))
	end)
	local rideCard = card("Ride", function()
		ctx.send({ action = "gunner", op = "ride" })
		ctx.status(string.format("Riding %s", ctx.targetLabel()))
	end)
	local endCard = card("End", function()
		ctx.send({ action = "gunner", op = "off" })
	end)

	local function repaint()
		local who = ctx.targetLabel()
		local grab, ride = AdminKit.title(grabCard), AdminKit.title(rideCard)
		if grab then
			grab.Text = string.format("%s rides me", who)
		end
		if ride then
			ride.Text = string.format("I ride %s", who)
		end

		-- Both ends, because you can be at either: the rider is not the only one in a ride, and a
		-- driver looking for the way out of one would otherwise find a card saying "no ride".
		local rider, driver = myRider(), myDriver()
		local label = AdminKit.title(endCard)
		if label then
			label.Text = if rider then string.format("End: %s on you", rider.DisplayName)
				elseif driver then string.format("End: you on %s", driver.DisplayName)
				else "No ride"
		end
		-- Lit only while there IS one, so "am I in a ride" is answerable without reading.
		StateArt.toggle(endCard, rider ~= nil or driver ~= nil, "Selected", "Unselected")
	end

	ctx.onTargetChange(repaint)
	-- The ride can start or end without this panel touching it (chat, a duo match, the driver leaving),
	-- so the card follows the attributes rather than what it last sent.
	ctx.bind(player:GetAttributeChangedSignal(GunnerConfig.DriverAttr):Connect(repaint))
	ctx.bind(player:GetAttributeChangedSignal(GunnerConfig.RiderAttr):Connect(repaint))
	repaint()

	fit(order)
end

return AdminPageGunner
