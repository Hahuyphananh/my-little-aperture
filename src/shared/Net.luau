--!strict
-- The remote contract.
--
-- Both sides import this module so a remote can never be renamed on one side
-- only. Only remotes that a *current* feature needs are defined here; unused
-- remotes are attack surface with no benefit.
--
-- Direction and policy for each entry:
--
--   ClientReady    client -> server, RemoteEvent
--                  "my client is alive and can receive profile pushes".
--                  Needed because the server may finish loading a profile
--                  before the client's handlers are connected.
--
--   GetProfile     client -> server, RemoteFunction
--                  bounded query returning the client-safe ProfileView.
--
--   ProfileUpdated server -> client, RemoteEvent
--                  push after a server-side profile change.
--
-- Nothing here lets a client send currency, capacity, grade, rank or ownership.

local Net = {}

Net.FolderName = "Remotes"

export type RemoteDefinition = {
	Name: string,
	ClassName: string,
}

local REMOTES: { [string]: RemoteDefinition } = {
	ClientReady = table.freeze({ Name = "ClientReady", ClassName = "RemoteEvent" }),
	GetProfile = table.freeze({ Name = "GetProfile", ClassName = "RemoteFunction" }),
	ProfileUpdated = table.freeze({ Name = "ProfileUpdated", ClassName = "RemoteEvent" }),
}

Net.Remotes = table.freeze(REMOTES)

-- Resolves the remotes folder on the client, waiting for replication.
function Net.getClientFolder(timeoutSeconds: number?): Folder?
	local ReplicatedStorage = game:GetService("ReplicatedStorage")
	return ReplicatedStorage:WaitForChild(Net.FolderName, timeoutSeconds or 20) :: Folder?
end

function Net.getClientRemote(name: string, timeoutSeconds: number?): Instance?
	local folder = Net.getClientFolder(timeoutSeconds)
	if not folder then
		return nil
	end
	return folder:WaitForChild(name, timeoutSeconds or 20)
end

return table.freeze(Net)
