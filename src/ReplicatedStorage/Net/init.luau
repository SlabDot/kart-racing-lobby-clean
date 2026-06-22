--@title: Net
--[[@description: Single entry point for the Blink kart networking — returns the server or
	client API for the current context, so call sites are just `require(ReplicatedStorage.Net)`.
	The Blink* children are generated from network/kart.blink; rebuild with
	`bash scripts/build-net.sh`. Do not hand-edit the generated modules. ]]

local RunService = game:GetService("RunService")

if RunService:IsServer() then
	return require(script:WaitForChild("BlinkServer"))
else
	return require(script:WaitForChild("BlinkClient"))
end
