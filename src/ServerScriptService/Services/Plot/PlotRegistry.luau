-- Tracks which player owns which plot Model. Exposes a replayable Assigned signal
-- so services that boot later still see the assignment.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Signal = require(ReplicatedStorage.Shared.Util.Signal)

local PlotRegistry = {}

local plotOwners = {}
local claimedPlots = {}
local plotsFolder

-- replay=true so PlotStands (which connects later) replays for already-assigned plots
PlotRegistry.Assigned = Signal.new(false)
PlotRegistry.Released = Signal.new(false)

-- A queue we replay manually per-player so each subscriber sees every assignment exactly once
local pendingAssignments = {}

function PlotRegistry.Init(folder: Folder)
	plotsFolder = folder
end

function PlotRegistry.GetPlot(userId: number): Model?
	return plotOwners[userId]
end

function PlotRegistry.GetOwnerUserId(plot: Model): number?
	for uid, p in pairs(plotOwners) do
		if p == plot then return uid end
	end
	return nil
end

function PlotRegistry.IsClaimed(plot: Model): boolean
	return claimedPlots[plot] == true
end

function PlotRegistry.GetAvailable(): Model?
	if not plotsFolder then return nil end
	local best, bestNum
	for _, plot in ipairs(plotsFolder:GetChildren()) do
		if plot:IsA("Model") and not claimedPlots[plot] then
			local num = tonumber(plot.Name:match("%d+"))
			if num and (not bestNum or num < bestNum) then
				best, bestNum = plot, num
			end
		end
	end
	return best
end

function PlotRegistry.Assign(player: Player): Model?
	if plotOwners[player.UserId] then return plotOwners[player.UserId] end
	local plot = PlotRegistry.GetAvailable()
	if not plot then
		warn("[PlotRegistry] No available plot for " .. player.Name)
		return nil
	end
	claimedPlots[plot] = true
	plotOwners[player.UserId] = plot
	PlotRegistry.Assigned:Fire(player, plot)
	return plot
end

function PlotRegistry.Release(player: Player)
	local plot = plotOwners[player.UserId]
	if not plot then return end
	plotOwners[player.UserId] = nil
	claimedPlots[plot] = nil
	PlotRegistry.Released:Fire(player, plot)
end

return PlotRegistry
