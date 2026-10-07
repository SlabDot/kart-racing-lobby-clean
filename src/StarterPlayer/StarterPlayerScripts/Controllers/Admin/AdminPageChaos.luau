--!strict
--@title: AdminPageChaos
--[[@description:
	The Chaos page: the server-wide toys, gathered. Everything here was reachable only by typing a
	chat command, or was scattered across three tabs that each aim at ONE player -- so an admin
	looking for "make it a disco" or "force an ability on everyone" concluded the panel had neither.

	  row:   the disco party -- what is running + m:ss left, minutes typed, START / STOP
	  cards: everyone faster / normal speed

	Reach is the one switch at the top of the tab (AdminScope), which this block obeys like every
	other. The speed cards hit the whole SERVER rather than the target rail -- that is the thing being
	reached for here, and picking EVERYONE on the rail first is the step that gets forgotten.

	The back-seat rider used to live here and now has its own block (AdminPageGunner): it is aimed at
	ONE player off the rail, and three cards that looked like their neighbours but obeyed a different
	control was a trap.

	Free-for-all moved to its own block (AdminPageFfa) -- it grew a map and a bot count.

	Forcing a kart/ability on everyone is the block directly above this one (AdminPageForce); it has
	its own section because choosing WHAT to force needs pickers, not one card per catalogue entry.

	Cards are the authored Action art cloned into this section's grid, exactly as AdminPageActions
	does -- this page owns no look of its own.
]]

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local DiscoPartyConfig = Import("Config/DiscoPartyConfig")
local AdminKit = require(script.Parent.AdminKit)
local AdminTimedRow = require(script.Parent.AdminTimedRow)
local AdminScope = require(script.Parent.AdminScope)

local AdminPageChaos = {}


function AdminPageChaos.build(section: Frame, row: Frame?, ctx: AdminKit.Ctx)
	local grid = section:FindFirstChildOfClass("UIGridLayout")
	local template = AdminKit.template(section, "Action")
	if not (grid and template) then
		warn("[AdminPageChaos] Chaos section missing Action / UIGridLayout; page disabled")
		return
	end
	local fit = AdminKit.rowFitter(section, grid)

	local order = 0
	local function card(label: string, onClick: () -> ()): GuiObject
		order += 1
		local node = AdminKit.clone(template, section, "Chaos_" .. label, order)
		ctx.track(node)
		local title = AdminKit.title(node)
		if title then
			title.Text = label
			-- Uncapped, every card sized its text to its own string: "Disco 5m" filled the card while
			-- "Speed Off: Everyone" wrapped to two small lines.
			AdminKit.capText(title)
		end
		local btn = AdminKit.clicker(node)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(onClick))
		return node
	end

	local handle: AdminTimedRow.Handle? = nil
	if row then
		handle = AdminTimedRow.build(row, ctx, {
			name = "Disco Party",
			whatAttr = DiscoPartyConfig.Attr,
			endsAttr = DiscoPartyConfig.EndsAttr,
			defaultMinutes = DiscoPartyConfig.DefaultMinutes,
			maxMinutes = DiscoPartyConfig.MaxMinutes,
			-- No descAttr: the party is always "Disco Party". Its presence attribute holds the admin's
			-- name, which is the BY line, not a description of the event.
			byAttr = DiscoPartyConfig.Attr,
			stopLabel = "END PARTY",
			start = function(minutes)
				return { action = "disco", minutes = minutes, here = not AdminScope.isGlobal() },
					string.format("DISCO PARTY for %s, %dm", AdminScope.reach(), minutes)
			end,
			stop = function()
				return { action = "disco", op = "stop", here = not AdminScope.isGlobal() },
					string.format("end the disco party for %s", AdminScope.reach())
			end,
		})
	end

	-- Not "Speed: Everyone": with a reach switch on the same screen, "everyone" was being read as the
	-- reach. These say what happens, and the card above says to whom.
	local function speed(label: string, on: boolean?)
		card(label, function()
			ctx.send({ action = "speed", on = on, target = "all", scope = AdminScope.field() },
				string.format("%s for %s", label, AdminScope.reach()))
		end)
	end
	speed("Everyone faster", nil)
	speed("Normal speed", false)

	-- The hard-map events, for EVERY race on this server. The chat commands aim at the one race the
	-- admin is standing in; this is the switch that speaks for all of them.
	local function raceEvent(label: string, event: string, on: boolean)
		card(label, function()
			ctx.send({ action = "raceEvent", event = event, on = on },
				string.format("%s for every race", label))
		end)
	end
	raceEvent("OZN Invasion on", "ozn", true)
	raceEvent("OZN Invasion off", "ozn", false)
	raceEvent("Boulder Run on", "boulder", true)
	raceEvent("Boulder Run off", "boulder", false)

	fit(order)
end

return AdminPageChaos
