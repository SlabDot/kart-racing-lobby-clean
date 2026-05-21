--!nonstrict
-- Infra/Analytics: sink-agnostic typed event emitter. Game wires the sink
-- (PlayFab, GameAnalytics, AnalyticsService, a Discord webhook, whatever).
--
-- Analytics.addSink(function(player, event, props) ... end)
-- Analytics.emit(player, "purchase", { sku = "Gem100", revenue = 99 })
-- Analytics.funnel("tutorial", 3, player)   -- step 3 of tutorial funnel

local Players = game:GetService("Players")

local Analytics = {}
local sinks = {}

function Analytics.addSink(fn) table.insert(sinks, fn) end

function Analytics.emit(player: Player?, event: string, props)
	props = props or {}
	for _, sink in ipairs(sinks) do
		task.spawn(function()
			local ok, err = pcall(sink, player, event, props)
			if not ok then warn("[Analytics] sink threw: " .. tostring(err)) end
		end)
	end
end

function Analytics.funnel(name: string, step: number, player: Player?)
	Analytics.emit(player, "funnel:" .. name, { step = step })
end

function Analytics.session(player: Player, kind: "join"|"leave")
	Analytics.emit(player, "session:" .. kind, {
		userId = player.UserId, joinTime = os.time(), country = player.LocaleId,
	})
end

function Analytics.start()
	Players.PlayerAdded:Connect(function(p) Analytics.session(p, "join") end)
	Players.PlayerRemoving:Connect(function(p) Analytics.session(p, "leave") end)
end

return Analytics
