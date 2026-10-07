--!strict
--@title: AdminPageFfa
--[[@description:
	The Free-for-all block: gather everyone standing in the lobby into ONE race with you, every side a
	single player. A match already running is left alone — its racers are not swept in.

	It was a single `FFA: Everyone` card that took neither of the two things AdminActions.ffaOp has
	always accepted -- a MAP (which skips the vote) and a bot count to top the grid up with. So the
	only FFA the panel could ask for was "whatever the vote picks, however many of us there are".

	  row:   what it is about to start · bots to fill to, typed · START
	  cards: Map (cycles, "Vote" = leave it to the vote)

	Global here means every live server runs its OWN gather, which is what an FFA event across a game
	looks like -- not one impossible race spanning all of them.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MapConfig = require(ReplicatedStorage.Config.MapConfig)
local AdminKit = require(script.Parent.AdminKit)
local AdminScope = require(script.Parent.AdminScope)

local AdminPageFfa = {}

-- "Leave it to the vote" is the head of the list rather than a missing entry: it is the default the
-- op already had, and an admin has to be able to get back to it after picking a map.
local VOTE = "Vote"
local DEFAULT_FILL = 12

function AdminPageFfa.build(section: Frame, row: Frame?, ctx: AdminKit.Ctx)
	local grid = section:FindFirstChildOfClass("UIGridLayout")
	local template = AdminKit.template(section, "Action")
	if not (grid and template) then
		warn("[AdminPageFfa] FFA section missing Action / UIGridLayout; page disabled")
		return
	end
	local fit = AdminKit.rowFitter(section, grid)

	local maps: { string } = { VOTE }
	for _, name in MapConfig.GetAll() do
		table.insert(maps, name)
	end
	local mapIndex = 1
	local function mapName(): string?
		local picked = maps[mapIndex]
		return if picked == VOTE then nil else picked
	end

	local order = 0
	local titles: { [string]: TextLabel } = {}
	local function card(key: string, onClick: () -> ())
		order += 1
		local node = AdminKit.clone(template, section, "Ffa_" .. key, order)
		ctx.track(node)
		local title = AdminKit.title(node)
		if title then
			AdminKit.capText(title)
			titles[key] = title
		end
		local btn = AdminKit.clicker(node)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(onClick))
	end

	-- The typed field is a bot count, not a duration, so this block borrows the row rather than the
	-- shared AdminTimedRow: an FFA is a thing you start, not a window that runs down.
	local holder = row and row:FindFirstChild("TextBox")
	local box = holder and holder:FindFirstChildWhichIsA("TextBox")
	local heading = row and AdminKit.title(row)
	local apply = row and row:FindFirstChild("Apply") :: GuiObject?
	local applyLabel = apply and AdminKit.title(apply)
	local icon = heading and heading:FindFirstChild("AbilityIcon")
	if icon and icon:IsA("GuiObject") then
		icon.Visible = false
	end
	AdminKit.capText(heading, 18)
	AdminKit.capText(applyLabel, 18)
	if box then
		box.Text = ""
		box.PlaceholderText = string.format("fill with bots to (%d)", DEFAULT_FILL)
	end

	-- Blank means "don't add any": a gather of whoever is actually here is a real thing to want, and
	-- is what the card did before it could take a number at all.
	local function fill(): number?
		local typed = tonumber(box and box.Text or "")
		if not typed or typed <= 0 then
			return nil
		end
		return math.clamp(math.floor(typed), 2, 12)
	end

	local function describe(): string
		local where = mapName() or "the winning vote"
		local bots = fill()
		return if bots
			then string.format("FFA on %s, fill to %d", where, bots)
			else string.format("FFA on %s", where)
	end

	local function repaint()
		if titles.Map then
			titles.Map.Text = "Map: " .. maps[mapIndex]
		end
		if heading then
			heading.Text = describe()
		end
		if applyLabel then
			applyLabel.Text = "START"
		end
	end

	card("Map", function()
		mapIndex = mapIndex % #maps + 1
		repaint()
	end)

	if apply then
		local btn = AdminKit.clicker(apply)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			ctx.send({
				action = "ffa",
				mapName = mapName(),
				fill = fill(),
				scope = AdminScope.field(),
			}, string.format("%s — %s", describe(), AdminScope.reach()))
		end))
	else
		warn("[AdminPageFfa] FFA row has no Apply; it can't be started from here")
	end

	if box then
		ctx.bind(box:GetPropertyChangedSignal("Text"):Connect(repaint))
	end
	AdminScope.onChange("ffa", repaint)
	repaint()
	fit(order)
end

return AdminPageFfa
