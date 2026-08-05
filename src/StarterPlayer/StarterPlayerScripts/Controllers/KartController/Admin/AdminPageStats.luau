--!strict
--@title: AdminPageStats
--[[@description:
	The Stats category: the two doors to the full-screen Gift and Roles pages. Giving Volts used to
	live here too and is now the Volts tab (AdminPageVolts).
]]

local AdminKit = require(script.Parent.AdminKit)

local AdminPageStats = {}

function AdminPageStats.build(section: Frame, ctx: AdminKit.Ctx)
	local giftMenu = section:FindFirstChild("GiftMenu") :: GuiObject?
	local rolesMenu = section:FindFirstChild("RolesMenu") :: GuiObject?

	local function door(node: GuiObject?, screen: string)
		if not node then
			return
		end
		local btn = AdminKit.clicker(node)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			ctx.show(screen)
		end))
	end
	door(giftMenu, "Gift")
	door(rolesMenu, "Roles")
end

return AdminPageStats
