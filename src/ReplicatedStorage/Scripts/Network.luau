local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = {}

local remotesFolder = ReplicatedStorage:FindFirstChild("Events")
if not remotesFolder then
	remotesFolder = Instance.new("Folder")
	remotesFolder.Name = "Events"
	remotesFolder.Parent = ReplicatedStorage
end

-- Get the remote by name; on the server create it if absent, on the client wait for it.
local function getRemoteEvent(remoteName: string, remoteClassName: "RemoteEvent" | "RemoteFunction"?): RemoteEvent | RemoteFunction
	remoteClassName = remoteClassName or "RemoteEvent"
	
	local existing = remotesFolder:FindFirstChild(remoteName)
	if existing then
		return existing
	else
		if RunService:IsClient() then
			return remotesFolder:WaitForChild(remoteName)
		else
			local new = Instance.new(remoteClassName)
			new.Name = remoteName
			new.Parent = remotesFolder
			return new
		end
	end
end

function Network.getRemoteEvent(remoteName: string): RemoteEvent
	return getRemoteEvent(remoteName, "RemoteEvent")
end

function Network.getRemoteFunction(remoteName: string): RemoteFunction
	return getRemoteEvent(remoteName, "RemoteFunction")
end

function Network:FireServer(remoteName: string, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	remoteEvent:FireServer(...)
end

function Network:InvokeServer(remoteName: string, ...)
	local remoteFunction = getRemoteEvent(remoteName, "RemoteFunction")
	return remoteFunction:InvokeServer(...)
end

function Network:FireClient(remoteName: string, client: Player, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	remoteEvent:FireClient(client, ...)
end

function Network:FireAllClients(remoteName: string, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	remoteEvent:FireAllClients(...)
end

function Network:InvokeClient(remoteName: string, client: Player, ...)
	local remoteFunction = getRemoteEvent(remoteName, "RemoteFunction")
	return remoteFunction:InvokeClient(client, ...)
end

function Network.OnServerEvent(remoteName: string): RBXScriptSignal
	local remoteEvent = getRemoteEvent(remoteName)
	return remoteEvent.OnServerEvent
end

function Network.OnClientEvent(remoteName: string): RBXScriptSignal
	local remoteEvent = getRemoteEvent(remoteName)
	return remoteEvent.OnClientEvent
end

return Network
