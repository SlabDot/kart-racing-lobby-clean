--!strict
--@title: AdminTargets
--[[@description:
	The admin panel's right-hand rail: who the next action lands on. Clones the authored PlayerSlot
	per player, keeps the persistent Everyone row, and uses the Username box as a live filter --
	Enter picks the only remaining match. Selection lives in the shell; this just renders it and
	reports clicks back.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local DisplayName = require(ReplicatedStorage.Scripts.DisplayName)
local StateArt = require(Controllers.Shared.StateArt)
local AdminKit = require(script.Parent.AdminKit)

local AdminTargets = {}

export type Opts = {
	rail: ScrollingFrame,
	everyone: string, -- the sentinel the shell uses for "all"
	select: (value: number | string) -> (),
	selected: () -> (number | string),
	track: (Instance) -> (),
	bind: (RBXScriptConnection) -> (),
	motion: (GuiButton) -> (),
}

local function matches(player: Player, needle: string): boolean
	if #needle == 0 then
		return true
	end
	return string.find(string.lower(player.Name), needle, 1, true) ~= nil
		or string.find(string.lower(player.DisplayName), needle, 1, true) ~= nil
end

function AdminTargets.attach(opts: Opts): { refresh: () -> () }
	local rail = opts.rail
	local everyoneRow = rail:FindFirstChild("Everyone") :: ImageButton?
	local slotTemplate = AdminKit.template(rail, "PlayerSlot") :: ImageButton?
	local usernameBox = rail:FindFirstChild("Username")
	local filterBox = usernameBox and usernameBox:FindFirstChildWhichIsA("TextBox")
	local padding = rail:FindFirstChild("Padding") :: GuiObject?
	if not (everyoneRow and slotTemplate) then
		warn("[AdminTargets] Players rail missing Everyone / PlayerSlot; targeting disabled")
		return { refresh = function() end }
	end

	if padding then
		padding.LayoutOrder = 999
	end
	if usernameBox and usernameBox:IsA("GuiObject") then
		usernameBox.LayoutOrder = 900
	end
	everyoneRow.LayoutOrder = 500

	local slots: { GuiObject } = {}
	local refresh: () -> ()

	local function paint(row: GuiObject, value: number | string)
		StateArt.toggle(row, value == opts.selected(), "Selected", "Unselected")
	end

	local function bindRow(row: GuiObject, value: number | string)
		paint(row, value)
		opts.bind(AdminKit.clicker(row).Activated:Connect(function()
			opts.select(value)
			refresh()
		end))
	end

	refresh = function()
		for _, slot in slots do
			slot:Destroy()
		end
		slots = {}
		paint(everyoneRow, opts.everyone)

		local needle = string.lower(if filterBox then filterBox.Text else "")
		local order = 1
		for _, p in Players:GetPlayers() do
			if not matches(p, needle) then
				continue
			end
			local slot = AdminKit.clone(slotTemplate, rail, "Target_" .. p.UserId, order)
			local avatar = slot:FindFirstChild("PlayerImage") :: ImageLabel?
			if avatar then
				avatar.Image = string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150", p.UserId)
			end
			local name = AdminKit.title(slot, "DisplayName")
			if name then
				DisplayName.fit(name)
				name.Text = p.DisplayName
			end
			opts.motion(AdminKit.clicker(slot))
			bindRow(slot, p.UserId)
			table.insert(slots, slot)
			order += 1
		end
	end

	-- Bound once: refresh rebuilds the click every pass, but a second hover binding on the same
	-- persistent instance would stack springs.
	opts.motion(AdminKit.clicker(everyoneRow))
	bindRow(everyoneRow, opts.everyone)

	if filterBox then
		opts.bind(filterBox:GetPropertyChangedSignal("Text"):Connect(refresh))
		opts.bind(filterBox.FocusLost:Connect(function(enterPressed)
			if not enterPressed then
				return
			end
			-- Enter commits only when the filter has narrowed to one player -- otherwise it would be
			-- guessing which of several the admin meant.
			if #slots == 1 then
				local only = slots[1]
				opts.select(tonumber(string.match(only.Name, "%d+")) or opts.everyone)
				refresh()
			end
		end))
	end

	opts.bind(Players.PlayerAdded:Connect(refresh))
	opts.bind(Players.PlayerRemoving:Connect(function()
		task.defer(refresh)
	end))
	refresh()

	return { refresh = refresh }
end

return AdminTargets
