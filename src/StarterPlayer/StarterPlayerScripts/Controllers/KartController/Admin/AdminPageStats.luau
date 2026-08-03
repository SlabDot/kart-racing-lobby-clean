--!strict
--@title: AdminPageStats
--[[@description:
	The Stats category: hand the selected target Volts (negative takes them away), and the two doors
	to the full-screen Gift and Roles pages.
]]

local AdminKit = require(script.Parent.AdminKit)

local AdminPageStats = {}

function AdminPageStats.build(section: Frame, ctx: AdminKit.Ctx)
	local holder = section:FindFirstChild("TextBox")
	local amountBox = holder and holder:FindFirstChildWhichIsA("TextBox")
	local apply = section:FindFirstChild("Apply") :: GuiObject?
	local giftMenu = section:FindFirstChild("GiftMenu") :: GuiObject?
	local rolesMenu = section:FindFirstChild("RolesMenu") :: GuiObject?

	if amountBox and apply then
		local btn = AdminKit.clicker(apply)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			local n = tonumber(amountBox.Text)
			if not n or n == 0 then
				ctx.status("Type a Volts amount first", false)
				return
			end
			ctx.send({ action = "gift", kind = "Volts", qty = math.floor(n) })
			ctx.status(string.format("%+d Volts → %s", math.floor(n), ctx.targetLabel()), true)
		end))
	else
		warn("[AdminPageStats] Stats section missing TextBox / Apply; Volts disabled")
	end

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
