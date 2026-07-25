--@title: Telemetry
--[[@description:
	Reports UI-only funnel steps to the server, which is the only side allowed to send analytics.
	Lifecycle-free; require on demand.

	  Telemetry.step("Purchase", "ShopOpened")
	  Telemetry.step("Garage", "SkinPreviewed", { skinId = id })

	Only the steps allowlisted in Config/AnalyticsConfig.ClientSteps are accepted -- a step the
	server can observe itself is logged there instead. See docs/analytics.md.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Telemetry = {}

-- Resolved per call rather than cached-with-a-wait, and WITHOUT Network:FireServer, which is the
-- whole point of this indirection: on the client that helper resolves the remote with a bare
-- WaitForChild, so reporting a step before the server's Analytics:Init has replicated "Telemetry"
-- yields the CALLER. That stalled GarageNav.show halfway through a kart switch — the camera move,
-- the showroom reveal and the panel refresh after the report never ran, and the only symptom was an
-- "Infinite yield possible" warning that reads like a harmless log line.
-- A step is best-effort by design (docs/analytics.md: "a dropped step is survivable"), so a step that
-- arrives before analytics is up is dropped. Nothing in the UI may ever block on reporting one.
local function remote(): RemoteEvent?
	local events = ReplicatedStorage:FindFirstChild("Events")
	local r = events and events:FindFirstChild("Telemetry")
	return if r and r:IsA("RemoteEvent") then r :: RemoteEvent else nil
end

function Telemetry.step(funnelName: string, stepName: string, fields: { [string]: any }?)
	local r = remote()
	if r then
		r:FireServer(funnelName, stepName, fields)
	end
end

return Telemetry
