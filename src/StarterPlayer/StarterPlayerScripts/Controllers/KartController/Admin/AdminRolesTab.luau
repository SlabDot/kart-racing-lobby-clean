--!strict
--@title: AdminRolesTab
--[[@description:
	The admin panel's Roles page — the tag manager. Pick a target in the panel's target column, then
	a role card here; it sends { action = "role", roleId } on the panel's one remote and RoleService
	decides whether it lands (rank rules live there, not here). The roster below lists everyone in
	the server who currently holds a tag, live off the replicated `Role` attribute.

	Visuals are authored at StarterGui.DebugUI.AdminPanel.Window.Body.RightCol.Content.Roles; this
	clones RoleCardTemplate / RosterRowTemplate and paints them from RoleConfig. The chips are still
	built in code — the card badge IS the overhead plate (RoleTag), so both come off one builder.
]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RoleConfig = Import("Config/RoleConfig")
local RoleTag = Import("RoleTag")

local AdminRolesTab = {}

export type Ctx = {
	page: Frame,
	send: ({ [string]: any }) -> (),
	setStatus: (msg: string, good: boolean?) -> (),
	targetLabel: () -> string,
	target: () -> (number | string),
	onTargetChange: (() -> ()) -> (),
	track: (Instance) -> (),
	bind: (RBXScriptConnection) -> (),
	motion: (GuiButton) -> (),
	palette: { card: Color3, cardSel: Color3, stroke: Color3, subtle: Color3, accent: Color3, good: Color3, warn: Color3 },
}

function AdminRolesTab.build(ctx: Ctx)
	local scroll = ctx.page:FindFirstChild("Scroll") :: ScrollingFrame?
	if not scroll then return end

	local targetHdr = scroll:FindFirstChild("TargetHdr") :: TextLabel?
	local currentRow = scroll:FindFirstChild("CurrentRow") :: Frame?
	local currentHolder = currentRow and currentRow:FindFirstChild("ChipHolder") :: Frame?
	local noneLbl = currentRow and currentRow:FindFirstChild("NoneLbl") :: TextLabel?
	local roleGrid = scroll:FindFirstChild("RoleGrid") :: Frame?
	local cardTemplate = scroll:FindFirstChild("RoleCardTemplate") :: TextButton?
	local clearBtn = scroll:FindFirstChild("ClearTag") :: TextButton?
	local hideBtn = scroll:FindFirstChild("HideTag") :: TextButton?
	local roster = scroll:FindFirstChild("Roster") :: Frame?
	local rowTemplate = scroll:FindFirstChild("RosterRowTemplate") :: Frame?
	local emptyLbl = roster and roster:FindFirstChild("EmptyLbl") :: TextLabel?
	if not (targetHdr and currentHolder and noneLbl and roleGrid and cardTemplate and clearBtn
		and hideBtn and roster and rowTemplate and emptyLbl) then
		warn("[AdminRolesTab] Roles page missing expected structure; tab disabled")
		return
	end

	local function chipIn(holder: Instance, height: number, textSize: number): TextLabel
		local chip = RoleTag.chip(holder)
		chip.Size = UDim2.fromOffset(0, height)
		chip.AutomaticSize = Enum.AutomaticSize.X
		chip.TextScaled = false
		chip.TextSize = textSize
		ctx.track(chip)
		return chip
	end

	local currentChip = chipIn(currentHolder, 26, 15)

	local function needsOnePlayer(): boolean
		if type(ctx.target()) == "number" then return true end
		ctx.setStatus("Pick ONE player in the target column first", false)
		return false
	end

	local function roleCard(roleId: string, order: number)
		local role = RoleConfig.get(roleId)
		if not role then return end

		local card = cardTemplate:Clone()
		card.Name = "Role_" .. roleId
		card.Visible = true
		card.LayoutOrder = order
		card.Parent = roleGrid
		ctx.track(card)

		local bar = card:FindFirstChild("Bar") :: Frame?
		if bar then bar.BackgroundColor3 = role.color end
		local stroke = card:FindFirstChildOfClass("UIStroke")
		if stroke then stroke.Color = role.color end
		local name = card:FindFirstChild("RoleName") :: TextLabel?
		if name then name.Text = string.format("%s  ·  rank %d", role.label, role.order) end
		local holder = card:FindFirstChild("ChipHolder") :: Frame?
		if holder then RoleTag.paint(chipIn(holder, 28, 16), roleId) end

		ctx.motion(card)
		ctx.bind(card.Activated:Connect(function()
			if not needsOnePlayer() then return end
			ctx.send({ action = "role", roleId = roleId })
			ctx.setStatus(string.format("🏷 %s → %s", role.label, ctx.targetLabel()))
		end))
	end

	for i, roleId in RoleConfig.ordered() do
		roleCard(roleId, i)
	end

	ctx.motion(clearBtn)
	ctx.bind(clearBtn.Activated:Connect(function()
		if not needsOnePlayer() then return end
		ctx.send({ action = "role" })
		ctx.setStatus(string.format("🏷 cleared → %s", ctx.targetLabel()))
	end))

	ctx.motion(hideBtn)

	local rosterClones: { Instance } = {}
	local roleConns: { [Player]: { RBXScriptConnection } } = {}

	local function selectedPlayer(): Player?
		local uid = ctx.target()
		return if type(uid) == "number" then Players:GetPlayerByUserId(uid) else nil
	end

	local function selectedRole(): string?
		local p = selectedPlayer()
		local role = p and p:GetAttribute("Role")
		return if type(role) == "string" then role else nil
	end

	-- A hidden player's `Role` is nil to everyone, so "hidden" is the only thing the panel can say
	-- about them — it can't name the rank it isn't being told.
	local function selectedHidden(): boolean
		local p = selectedPlayer()
		return p ~= nil and p:GetAttribute("RoleHidden") == true
	end

	local refresh: () -> ()

	local function rosterRow(player: Player, roleId: string, order: number)
		local row = rowTemplate:Clone()
		row.Name = "Tagged_" .. player.Name
		row.Visible = true
		row.LayoutOrder = order
		row.Parent = roster
		table.insert(rosterClones, row)
		ctx.track(row)

		local who = row:FindFirstChild("NameLbl") :: TextLabel?
		if who then who.Text = player.DisplayName end
		local holder = row:FindFirstChild("ChipHolder") :: Frame?
		if holder then RoleTag.paint(chipIn(holder, 24, 14), roleId) end
	end

	local function watch(player: Player)
		if roleConns[player] then return end
		local conns = {
			player:GetAttributeChangedSignal("Role"):Connect(function() refresh() end),
			player:GetAttributeChangedSignal("RoleHidden"):Connect(function() refresh() end),
		}
		roleConns[player] = conns
		for _, c in conns do
			ctx.bind(c)
		end
	end

	ctx.bind(hideBtn.Activated:Connect(function()
		if not needsOnePlayer() then return end
		local hide = not selectedHidden()
		ctx.send({ action = "roleHide", hidden = hide })
		ctx.setStatus(string.format("%s %s → %s", if hide then "🙈" else "👁",
			if hide then "hide tag" else "show tag", ctx.targetLabel()))
	end))

	local noneText = noneLbl.Text

	refresh = function()
		targetHdr.Text = "Target: " .. ctx.targetLabel()
		local current = selectedRole()
		local hidden = selectedHidden()
		RoleTag.paint(currentChip, current)
		noneLbl.Visible = current == nil
		noneLbl.Text = if hidden then "🙈  tag hidden" else noneText
		hideBtn.Text = if hidden then "👁  Show tag" else "🙈  Hide tag"

		for _, inst in rosterClones do
			if inst.Parent then inst:Destroy() end
		end
		rosterClones = {}
		local order = 1
		for _, p in Players:GetPlayers() do
			local role = p:GetAttribute("Role")
			if type(role) == "string" and RoleConfig.get(role) then
				rosterRow(p, role, order)
				order += 1
			end
		end
		emptyLbl.Visible = order == 1
	end

	for _, p in Players:GetPlayers() do
		watch(p)
	end
	ctx.bind(Players.PlayerAdded:Connect(function(p)
		watch(p)
		refresh()
	end))
	ctx.bind(Players.PlayerRemoving:Connect(function(p)
		roleConns[p] = nil
		task.defer(refresh)
	end))
	ctx.onTargetChange(refresh)
	refresh()
end

return AdminRolesTab
