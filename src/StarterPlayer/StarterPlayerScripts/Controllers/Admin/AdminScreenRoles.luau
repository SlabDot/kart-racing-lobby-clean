--!strict
--@title: AdminScreenRoles
--[[@description:
	The Roles screen -- the tag manager. Pick a target in the rail, then a role row; it sends
	{ action = "role", roleId } and RoleService decides whether it lands (rank rules live there).
	The row the target currently holds wears the art's Selected gradient, read live off the
	replicated `Role` attribute.

	Clear and Hide are both authored as "Back" inside Buttons, so they are bound by their label.
]]

local Players = game:GetService("Players")

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local StateArt = require(Controllers.Shared.StateArt)
local RoleConfig = Import("Config/RoleConfig")
local AdminKit = require(script.Parent.AdminKit)

local AdminScreenRoles = {}

local function labelled(parent: Instance, text: string): GuiObject?
	for _, child in parent:GetChildren() do
		if child:IsA("GuiObject") then
			local title = AdminKit.title(child)
			if title and title.Text == text then
				return child
			end
		end
	end
	return nil
end

function AdminScreenRoles.build(screen: Frame, ctx: AdminKit.Ctx)
	local list = screen:FindFirstChild("Main") :: ScrollingFrame?
	local template = list and AdminKit.template(list, "Frame")
	if not (list and template) then
		warn("[AdminScreenRoles] Roles screen missing Main / Frame; screen disabled")
		return
	end

	AdminKit.scrollSlack(list)

	local selectedLbl = list:FindFirstChild("PlayerSelected") :: GuiObject?
	local buttons = list:FindFirstChild("Buttons") :: GuiObject?
	local padding = list:FindFirstChild("PADDING") :: GuiObject?
	if selectedLbl then
		selectedLbl.LayoutOrder = 0
	end
	if buttons then
		buttons.LayoutOrder = 1
	end
	if padding then
		padding.LayoutOrder = 999
	end

	local rows: { [string]: GuiObject } = {}
	local refresh: () -> ()

	local function onePlayer(): Player?
		local uid = ctx.target()
		local p = if type(uid) == "number" then Players:GetPlayerByUserId(uid) else nil
		if not p then
			ctx.status("Pick ONE player in the rail first", false)
		end
		return p
	end

	for i, roleId in RoleConfig.ordered() do
		local role = RoleConfig.get(roleId)
		if not role then
			continue
		end
		local row = AdminKit.clone(template, list, "Role_" .. roleId, i + 1)
		ctx.track(row)
		rows[roleId] = row

		local name = AdminKit.title(row)
		if name then
			name.Text = role.label
		end
		local rank = AdminKit.title(row, "Rank")
		if rank then
			rank.Text = string.format("Rank %d", role.order)
		end

		local btn = AdminKit.clicker(row)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			if not onePlayer() then
				return
			end
			ctx.send({ action = "role", roleId = roleId })
			ctx.status(string.format("%s → %s", role.label, ctx.targetLabel()))
		end))
	end

	local clearBtn = buttons and labelled(buttons, "Clear")
	if clearBtn then
		local btn = AdminKit.clicker(clearBtn)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			if not onePlayer() then
				return
			end
			ctx.send({ action = "role" })
			ctx.status("tag cleared → " .. ctx.targetLabel())
		end))
	end

	local hideBtn = buttons and labelled(buttons, "Hide")
	local hideTitle = hideBtn and AdminKit.title(hideBtn)
	if hideBtn then
		local btn = AdminKit.clicker(hideBtn)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			local p = onePlayer()
			if not p then
				return
			end
			ctx.send({ action = "roleHide", hidden = p:GetAttribute("RoleHidden") ~= true })
		end))
	end

	refresh = function()
		local uid = ctx.target()
		local p = if type(uid) == "number" then Players:GetPlayerByUserId(uid) else nil
		-- A hidden player's Role reads nil to everyone, so the panel can only say "hidden" -- it
		-- cannot name a rank it is not being told.
		local current = p and p:GetAttribute("Role")
		for roleId, row in rows do
			StateArt.toggle(row, current == roleId, "Selected", "Unselected")
		end
		if selectedLbl then
			local title = AdminKit.title(selectedLbl)
			if title then
				title.Text = "Player selected: " .. ctx.targetLabel()
			end
		end
		if hideTitle then
			hideTitle.Text = if p and p:GetAttribute("RoleHidden") == true then "Show" else "Hide"
		end
	end

	local watched: { [Player]: true } = {}
	local function watch(p: Player)
		if watched[p] then
			return
		end
		watched[p] = true
		ctx.bind(p:GetAttributeChangedSignal("Role"):Connect(refresh))
		ctx.bind(p:GetAttributeChangedSignal("RoleHidden"):Connect(refresh))
	end
	for _, p in Players:GetPlayers() do
		watch(p)
	end
	ctx.bind(Players.PlayerAdded:Connect(function(p)
		watch(p)
		refresh()
	end))
	ctx.bind(Players.PlayerRemoving:Connect(function(p)
		watched[p] = nil
		task.defer(refresh)
	end))
	ctx.onTargetChange(refresh)
	refresh()
end

return AdminScreenRoles
