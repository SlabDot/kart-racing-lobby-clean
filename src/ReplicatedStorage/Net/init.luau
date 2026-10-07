--@title: Net
--@description: Entry point for the Blink kart networking; returns the server or client API for this side.
-- The Blink* children are generated from network/kart.blink by scripts/build-net.sh: never hand-edit them.

local RunService = game:GetService("RunService")

if RunService:IsServer() then
	return require(script:WaitForChild("BlinkServer"))
else
	return require(script:WaitForChild("BlinkClient"))
end
