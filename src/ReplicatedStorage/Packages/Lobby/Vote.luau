--!nonstrict
-- Lobby/Vote: map/mode/anything voting with a countdown + tie-aware resolve.
-- One vote per player, last-cast wins (overwrites). State is server-authoritative
-- but the module is safe to require on either side — clients can read tallies.
--
-- Vote.start({ choices = { { id, label, image }, ... }, durationSecs = 15 })
-- Vote.cast(player, choiceId)
-- Vote.result()           -> winningId            (after Resolved fires)
-- Vote.tally()            -> { [choiceId] = count }
-- Vote.Tallied:Connect(function(tally) end)               -- live updates
-- Vote.Resolved:Connect(function(winnerId, tie) end)
-- Vote.openUI(playerGui, { choices = ..., durationSecs = ..., onPick = fn })

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Theme    = require(Packages.UI.Theme)
local UI       = require(Packages.UI.Core)
local Layout   = require(Packages.UI.Layout)
local Modal    = require(Packages.UI.Surface.Modal)
local Signal   = require(Packages.Signal)

local Vote = {}

Vote.Tallied  = Signal.new()  -- (tally)
Vote.Resolved = Signal.new()  -- (winnerId, tie)

local state = {
	choices    = nil,
	votes      = {},     -- [userId] = choiceId
	endsAt     = 0,
	resolvedTo = nil,
	tieFlag    = false,
	running    = false,
	thread     = nil,
}

local function blankTally()
	local t = {}
	for _, c in ipairs(state.choices or {}) do t[c.id] = 0 end
	return t
end

function Vote.tally()
	local t = blankTally()
	for _, choiceId in pairs(state.votes) do
		t[choiceId] = (t[choiceId] or 0) + 1
	end
	return t
end

local function resolveNow()
	local t = Vote.tally()
	local best, bestCount, tie = nil, -1, false
	for id, n in pairs(t) do
		if n > bestCount then best, bestCount, tie = id, n, false
		elseif n == bestCount then tie = true end
	end
	-- Fallback to first choice if nobody voted
	if best == nil and state.choices and state.choices[1] then
		best = state.choices[1].id
	end
	state.resolvedTo = best
	state.tieFlag = tie
	state.running = false
	Vote.Resolved:Fire(best, tie)
end

function Vote.start(cfg)
	assert(cfg and cfg.choices and #cfg.choices > 0, "[Vote] choices required")
	state.choices    = cfg.choices
	state.votes      = {}
	state.endsAt     = os.clock() + (cfg.durationSecs or 15)
	state.resolvedTo = nil
	state.tieFlag    = false
	state.running    = true

	if state.thread then pcall(task.cancel, state.thread) end
	state.thread = task.spawn(function()
		while state.running and os.clock() < state.endsAt do
			task.wait(0.25)
		end
		if state.running then resolveNow() end
	end)
end

function Vote.cast(player: Player, choiceId: string)
	if not state.running then return false end
	local valid = false
	for _, c in ipairs(state.choices or {}) do
		if c.id == choiceId then valid = true; break end
	end
	if not valid then return false end
	state.votes[player.UserId] = choiceId
	Vote.Tallied:Fire(Vote.tally())
	return true
end

function Vote.result() return state.resolvedTo end

function Vote.secondsLeft() return math.max(0, state.endsAt - os.clock()) end

function Vote.stop()
	if state.running then
		state.running = false
		resolveNow()
	end
end

-- Optional bundled UI ----------------------------------------------------------

function Vote.openUI(parent: Instance, cfg)
	cfg = cfg or {}
	local choices = cfg.choices or state.choices or {}
	local cells = {}

	local handle
	handle = Modal.push{
		parent = parent,
		closable = false,
		build = function(root)
			local panel = UI.Frame{
				Size = UDim2.fromOffset(640, 360),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				BackgroundColor3 = Theme.color("panel"),
				UI.Corner(12),
				UI.Stroke(1, Theme.color("stroke")),
				UI.Padding(16),
			}
			panel.Parent = root

			local titleRow = UI.Frame{
				Size = UDim2.new(1, 0, 0, 30),
				BackgroundTransparency = 1,
			}
			titleRow.Parent = panel
			UI.Text{
				Text = "Vote",
				Size = UDim2.new(0.7, 0, 1, 0),
				Font = Theme.font("display"),
				TextSize = Theme.size("title"),
				TextColor3 = Theme.color("text"),
			}.Parent = titleRow
			local countdown = UI.Text{
				Text = "",
				Size = UDim2.new(0.3, 0, 1, 0),
				Position = UDim2.fromScale(0.7, 0),
				Font = Theme.font("mono"),
				TextSize = 20,
				TextColor3 = Theme.color("warning"),
				TextXAlignment = Enum.TextXAlignment.Right,
			}; countdown.Parent = titleRow

			local row = UI.Frame{
				Size = UDim2.new(1, 0, 1, -40),
				Position = UDim2.fromOffset(0, 40),
				BackgroundTransparency = 1,
			}
			Layout.List{ direction = "Horizontal", spacing = 10, hAlign = "Center", vAlign = "Center" }.Parent = row
			row.Parent = panel

			for _, choice in ipairs(choices) do
				local card = UI.ImageButton{
					Size = UDim2.fromOffset(160, 220),
					BackgroundColor3 = Theme.color("panelAlt"),
					AutoButtonColor = false,
					UI.Corner(10),
					UI.Stroke(1, Theme.color("stroke")),
				}
				UI.Image{
					Image = choice.image or "",
					Size = UDim2.fromOffset(140, 110),
					AnchorPoint = Vector2.new(0.5, 0),
					Position = UDim2.new(0.5, 0, 0, 10),
				}.Parent = card
				UI.Text{
					Text = choice.label or choice.id,
					Size = UDim2.new(1, 0, 0, 24),
					Position = UDim2.fromOffset(0, 130),
					TextColor3 = Theme.color("text"),
					Font = Theme.font("display"),
					TextSize = 16,
					TextXAlignment = Enum.TextXAlignment.Center,
				}.Parent = card
				local countLabel = UI.Text{
					Text = "0 votes",
					Size = UDim2.new(1, 0, 0, 16),
					Position = UDim2.fromOffset(0, 158),
					TextColor3 = Theme.color("muted"),
					Font = Theme.font("body"),
					TextSize = 12,
					TextXAlignment = Enum.TextXAlignment.Center,
				}; countLabel.Parent = card
				cells[choice.id] = countLabel
				card.Parent = row
				card.Activated:Connect(function()
					if cfg.onPick then cfg.onPick(choice.id) end
				end)
			end

			local conn1 = Vote.Tallied:Connect(function(t)
				for id, label in pairs(cells) do
					label.Text = tostring(t[id] or 0) .. " votes"
				end
			end)
			local conn2 = Vote.Resolved:Connect(function() handle:close() end)

			local tickConn
			tickConn = RunService.Heartbeat:Connect(function()
				countdown.Text = string.format("%ds", math.ceil(Vote.secondsLeft()))
			end)

			handle._holder.AncestryChanged:Connect(function(_, p)
				if not p then
					conn1:Disconnect(); conn2:Disconnect(); tickConn:Disconnect()
				end
			end)
		end,
	}
	return handle
end

return Vote
