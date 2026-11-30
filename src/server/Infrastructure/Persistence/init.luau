--!strict
-- Persistence factory.
--
-- Chooses the adapter once, at startup, and reports the choice loudly so nobody
-- has to guess whether a session is writing to real player data.
--
-- The store name is scoped per environment. Even if `UseMockInStudio` is turned
-- off, a Studio session writes to "<name>_studio" and can never touch live keys.

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))

local DataStoreAdapter = require(script:WaitForChild("DataStoreAdapter"))
local MockAdapter = require(script:WaitForChild("MockAdapter"))

local Persistence = {}

-- Returns the adapter plus metadata about the choice.
function Persistence.create(logger: any, overrides: { useMock: boolean?, seed: { [string]: any }? }?)
	local isStudio = RunService:IsStudio()

	local useMock = if overrides and overrides.useMock ~= nil
		then overrides.useMock :: boolean
		else (isStudio and Config.Persistence.UseMockInStudio)

	local environment = if isStudio then "studio" else "live"

	if useMock then
		logger:Warn("persistence: MOCK adapter (in-memory). No player data will be written.")
		return {
			adapter = MockAdapter.new(logger, overrides and overrides.seed),
			mode = "mock",
			environment = environment,
			storeName = nil,
		}
	end

	local storeName = string.format("%s_%s", Config.Persistence.StoreName, environment)
	logger:Info("persistence: DataStore adapter, store=%s", storeName)

	return {
		adapter = DataStoreAdapter.new(logger, storeName),
		mode = "datastore",
		environment = environment,
		storeName = storeName,
	}
end

Persistence.MockAdapter = MockAdapter
Persistence.DataStoreAdapter = DataStoreAdapter

return Persistence
