-- _NetDebugServer (temporary): lets the client net-debug panel flip server-read recv gates.
local RS = game:GetService("ReplicatedStorage")
local remote = RS:FindFirstChild("NetDebugGate")
if not remote then
	remote = Instance.new("RemoteEvent")
	remote.Name = "NetDebugGate"
	remote.Parent = RS
end
-- Whitelist: only these workspace attributes may be flipped. Gate semantics: ~= false means ON,
-- so ON = true, OFF = false.
local ALLOWED = {
	Kart_ServerWriteBody = true,
	Kart_ReplicateAttrs = true,
	Kart_PoseBroadcast = true,
	Kart_CollisionLog = true,
}
remote.OnServerEvent:Connect(function(_plr, name, enabled)
	if type(name) ~= "string" or not ALLOWED[name] then return end
	workspace:SetAttribute(name, enabled == true)
end)
