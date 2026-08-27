--!strict
--@title: AdminPageForce
--[[@description:
	The Force block: hand EVERY player on EVERY live server a kart and/or an ability for a few
	minutes, then give them back what they really had (AdminForceLoadout).

	A typed row and three cards, not thirty cards. This used to be one `Force <kart> 5m` card per kart
	on the Kart tab and one per ability on Chaos -- a wall to read rather than a thing to pick from,
	with the duration nailed to five minutes and no way to ask for both halves at once.

	  pick row: type a kart or ability to jump straight to it · CLEAR puts both back to none
	  time row: what is running + m:ss left · minutes, typed · START / STOP
	  cards:    Kart · Ability -- each opens the full searchable list (AdminScreenPicker)

	Two ways in on purpose: type when you know the name, browse when you do not. The cards used to
	CYCLE, which is fine for six things and useless for twenty -- the one you wanted was on average ten
	clicks away and you could not see what was coming.

	Reach is not here: it is the one switch at the top of the tab (AdminScope), which every block on
	the page obeys.

	Nothing here remembers what was last clicked: the row's readout is the event's own replicated
	attributes, so an event armed by another admin on another server shows its real clock.
]]

local AdminKit = require(script.Parent.AdminKit)
local AdminForcePick = require(script.Parent.AdminForcePick)
local AdminTimedRow = require(script.Parent.AdminTimedRow)
local AdminScope = require(script.Parent.AdminScope)
local AdminScreenPicker = require(script.Parent.AdminScreenPicker)

local AdminPageForce = {}

-- Written by AdminForceLoadout onto Workspace; there is no remote for the running event, and a label
-- driven from the server's own deadline can't drift out of agreement with it.
local WHAT_ATTR = "ForceLoadout"
local ENDS_ATTR = "ForceLoadoutEnds"
local BY_ATTR = "ForceLoadoutBy"
local DEFAULT_MINUTES = 5
local MAX_MINUTES = 120

function AdminPageForce.build(section: Frame, row: Frame?, pickRow: Frame?, ctx: AdminKit.Ctx)
	local grid = section:FindFirstChildOfClass("UIGridLayout")
	local template = AdminKit.template(section, "Action")
	if not (grid and template) then
		warn("[AdminPageForce] Force section missing Action / UIGridLayout; page disabled")
		return
	end
	local fit = AdminKit.rowFitter(section, grid)

	local order = 0
	local titles: { [string]: TextLabel } = {}
	local function card(key: string, onClick: () -> ())
		order += 1
		local node = AdminKit.clone(template, section, "Force_" .. key, order)
		ctx.track(node)
		local title = AdminKit.title(node)
		if title then
			-- Every card sized its own text, so a two-word label filled the card and a four-word one
			-- wrapped to two small lines. Capped, they all read as one menu.
			AdminKit.capText(title)
			titles[key] = title
		end
		local btn = AdminKit.clicker(node)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(onClick))
	end

	local function payloadFor(minutes: number, here: boolean): { [string]: any }
		return {
			action = "forceLoadout",
			kartId = AdminForcePick.kart().id,
			abilityId = AdminForcePick.ability().id,
			minutes = minutes,
			here = here,
		}
	end

	-- The typed picker. Applies on focus-lost (Enter counts), so there is no third button to press,
	-- and the box empties itself once it has landed -- the CARDS are where the selection is shown, and
	-- a box still holding "tank" next to a card saying "Kart: Tank" is the same fact written twice.
	local pickHeading: TextLabel? = nil
	if pickRow then
		local holder = pickRow:FindFirstChild("TextBox")
		local box = holder and holder:FindFirstChildWhichIsA("TextBox")
		pickHeading = AdminKit.title(pickRow)
		local icon = pickHeading and pickHeading:FindFirstChild("AbilityIcon")
		if icon and icon:IsA("GuiObject") then
			icon.Visible = false
		end
		AdminKit.capText(pickHeading, 18)
		local clear = pickRow:FindFirstChild("Apply") :: GuiObject?
		local clearLabel = clear and AdminKit.title(clear)
		AdminKit.capText(clearLabel, 18)
		if clearLabel then
			clearLabel.Text = "CLEAR"
		end
		if clear then
			local btn = AdminKit.clicker(clear)
			ctx.motion(btn)
			ctx.bind(btn.Activated:Connect(function()
				AdminForcePick.clear()
				if box then
					box.Text = ""
				end
			end))
		end
		if box then
			box.Text = ""
			box.PlaceholderText = "type a kart or ability"
			ctx.bind(box.FocusLost:Connect(function()
				local typed = box.Text
				if #typed == 0 then
					return
				end
				local found = AdminForcePick.setByWord(typed)
				box.Text = ""
				if found then
					ctx.status(string.format("Picked %s", found.label))
				else
					ctx.status(string.format("No kart or ability called %q", typed), false)
				end
			end))
		end
	end

	local handle: AdminTimedRow.Handle? = nil
	if row then
		handle = AdminTimedRow.build(row, ctx, {
			name = "Force everyone",
			whatAttr = WHAT_ATTR,
			endsAttr = ENDS_ATTR,
			defaultMinutes = DEFAULT_MINUTES,
			maxMinutes = MAX_MINUTES,
			descAttr = WHAT_ATTR, -- holds "Tank + Rocket"
			byAttr = BY_ATTR,
			stopLabel = "GIVE BACK",
			-- Nothing picked is not an event: the server refuses it, so the row says so rather than
			-- arming a two-click confirm that ends in a refusal.
			-- Says the whole promise, because the promise is the point of the feature: everyone gets
			-- this, for this long, and then they get their own back. An admin should not have to
			-- remember that the last part happens.
			idle = function()
				return if AdminForcePick.valid()
					then string.format("%s, then back", AdminForcePick.describe())
					else "Pick a kart or ability"
			end,
			start = function(minutes)
				return payloadFor(minutes, not AdminScope.isGlobal()),
					string.format("give %s %s for %dm",
						AdminScope.reach(), AdminForcePick.describe(), minutes)
			end,
			stop = function()
				return { action = "forceLoadout", mode = "stop" },
					"hand everyone back their own kart"
			end,
		})
	end

	local function label(key: string, text: string)
		local title = titles[key]
		if title then
			title.Text = text
		end
	end

	-- Both pickers and the row repaint together: the row's readout names the current selection, and
	-- repainting only the card that was clicked is how a confirm line ends up naming the previous one.
	local function repaint()
		label("Kart", "Kart: " .. AdminForcePick.kart().label)
		-- Names the slot, because the ability is ADDED rather than substituted: players keep the two
		-- they chose. "Ability: Rocket" on its own reads as a loadout being replaced, which is what
		-- this used to do and what people will assume it still does.
		local ability = AdminForcePick.ability()
		label("Ability", if ability.id
			then string.format("Ability: %s (last slot)", ability.label)
			else "Ability: none")
		if pickHeading then
			pickHeading.Text = if AdminForcePick.valid()
				then "Picked: " .. AdminForcePick.describe()
				else "Pick what everyone gets"
		end
		if handle then
			handle.repaint()
		end
	end

	-- The cards OPEN the list rather than stepping through it. Cycling is fine for six things and
	-- useless for twenty: the ability you want was on average ten clicks away, and you could not see
	-- what was coming. The picker is searchable and shows them all at once.
	card("Kart", function()
		AdminScreenPicker.open({
			kinds = { "Karts" },
			onPick = function(id)
				AdminForcePick.setByWord(id)
			end,
		})
	end)
	card("Ability", function()
		AdminScreenPicker.open({
			kinds = { "Abilities" },
			onPick = function(id)
				AdminForcePick.setByWord(id)
			end,
		})
	end)
	AdminForcePick.onChange("panel", repaint)
	AdminScope.onChange("force", repaint)
	repaint()
	fit(order)
end

return AdminPageForce
