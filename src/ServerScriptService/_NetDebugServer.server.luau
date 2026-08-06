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
-- Admin-gated (passes in Studio) like every other dev remote: these gates are SERVER-WIDE, and the
-- panel that drives them is a client UI, which enforces nothing. Kart_PoseBroadcast=false alone
-- freezes every kart in every match for everyone until the server restarts.
local AdminAuth = require(script.Parent.Services.Admin.AdminAuth)

remote.OnServerEvent:Connect(function(plr, name, enabled)
	if not AdminAuth.isAdmin(plr) then return end
	if type(name) ~= "string" or not ALLOWED[name] then return end
	workspace:SetAttribute(name, enabled == true)
end)
