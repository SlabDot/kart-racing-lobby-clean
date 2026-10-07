--!strict
--@title: AdminPageAbilities
--[[@description:
	The Abilities category: one authored Ability card per castable ability, player roster first then
	the admin-only ones. Clicking forces the cast on the selected target via
	{ action = "ability", abilityId }.
]]

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local AbilityConfigs = Import("Scripts/Abilities")
local AbilityCard = Import("AbilityCard")
local AdminKit = require(script.Parent.AdminKit)

local AdminPageAbilities = {}

function AdminPageAbilities.build(section: Frame, ctx: AdminKit.Ctx)
	local grid = section:FindFirstChildOfClass("UIGridLayout")
	local template = AdminKit.template(section, "Ability")
	if not (grid and template) then
		warn("[AdminPageAbilities] Abilities section missing Ability / UIGridLayout; page disabled")
		return
	end
	local fit = AdminKit.rowFitter(section, grid)

	local order = 0
	local function abilityCard(id: string)
		local cfg = AbilityConfigs.get(id)
		if not cfg then
			return
		end
		order += 1
		local node = AdminKit.clone(template, section, "Ability_" .. id, order)
		ctx.track(node)

		local name = AdminKit.title(node, "Ability")
		if name then
			name.Text = cfg.Name
		end
		AdminKit.icon(node, cfg.Image)
		-- The dev-only half of the list wears the Admin tier's green (body + rim + halo), the same art
		-- the garage gives it. It is also the divider: this page lists the player roster first and the
		-- admin one after it, with nothing but order to say where one ends and the other begins.
		if cfg.AdminOnly then
			AbilityCard.paint(node, "Admin")
		end

		local btn = AdminKit.clicker(node)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			ctx.send({ action = "ability", abilityId = id })
			ctx.status(string.format("%s → %s", cfg.Name, ctx.targetLabel()))
		end))
	end

	for _, id in AbilityConfigs.playerIds() do
		abilityCard(id)
	end
	for _, id in AbilityConfigs.adminIds() do
		abilityCard(id)
	end
	fit(order)
end

return AdminPageAbilities
