--!strict
-- NetworkingService -- the single server-side boundary for client traffic.
--
-- Every handler follows the same order, cheapest first:
--   1. rate limit          (reject before doing any work)
--   2. payload validation  (type, shape, no Instances, bounded length)
--   3. session check       (is this player's profile actually loaded?)
--   4. build a *projection* and return it
--
-- Handlers never return raw profile tables. They return `ProfileView`, which has
-- no ownership decisions and no fields the client could feed back to gain
-- anything. Handlers never throw: a failure becomes a result envelope so the
-- client has one error path.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")

local Config = require(Shared:WaitForChild("Config"))
local Net = require(Shared:WaitForChild("Net"))
local Types = require(Shared:WaitForChild("Types"))

local Infrastructure = script.Parent.Parent:WaitForChild("Infrastructure")
local RateLimiter = require(Infrastructure:WaitForChild("RateLimiter"))
local Validation = require(Infrastructure:WaitForChild("Validation"))

local DataService = require(script.Parent:WaitForChild("DataService"))
local PlayerService = require(script.Parent:WaitForChild("PlayerService"))
local WorldService = require(script.Parent:WaitForChild("WorldService"))

local NetworkingService = {}
NetworkingService.Name = "NetworkingService"
NetworkingService.Dependencies = { "DataService", "PlayerService", "WorldService" }

local logger: any = nil
local limiter = RateLimiter.new(Config.Networking.BucketCapacity, Config.Networking.BucketRefillPerSecond)
local remotesFolder: Folder? = nil
local remotes: { [string]: Instance } = {}

-- Bumped when the projection shape changes, so a stale client can be detected.
local VIEW_VERSION = 1

-- ---------------------------------------------------------------------------
-- Projection
-- ---------------------------------------------------------------------------

-- The client-safe view. Deliberately excludes: inventory contents, quest ids,
-- achievement ids, elemental composition weights, world history, and anything
-- else a client could use to infer or influence server decisions.
local function buildProfileView(profile: Types.Profile): Types.ProfileView
	local world = WorldService.GetView(profile)

	return {
		ViewVersion = VIEW_VERSION,
		Player = {
			UserId = profile.Player.UserId,
			DisplayName = profile.Player.DisplayName,
		},
		Currency = {
			SpiritStones = profile.Currency.SpiritStones,
		},
		Progression = {
			Level = profile.Progression.Level,
			Experience = profile.Progression.Experience,
			TotalExperience = profile.Progression.TotalExperience,
			RankUpCount = profile.Progression.RankUpCount,
		},
		Aperture = {
			Rank = world.Rank,
			Grade = world.Grade,
			Capacity = world.Capacity,
			UsedCapacity = world.UsedCapacity,
			IsGenerated = world.IsGenerated,
			RegionCount = world.RegionCount,
			ResourcePointCount = world.ResourcePointCount,
			CreatureCount = world.CreatureCount,
			PopulationTotal = world.PopulationTotal,
		},
		Statistics = {
			PlayTimeSeconds = profile.Statistics.PlayTimeSeconds,
			SessionCount = profile.Statistics.SessionCount,
		},
	}
end

NetworkingService.BuildProfileView = buildProfileView

function NetworkingService.GetViewFor(player: Player): Types.ProfileView?
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return nil
	end
	return buildProfileView(profile)
end

-- ---------------------------------------------------------------------------
-- Remote plumbing
-- ---------------------------------------------------------------------------

local function ensureRemoteFolder(): Folder
	local existing = ReplicatedStorage:FindFirstChild(Net.FolderName)
	if existing ~= nil and existing:IsA("Folder") then
		return existing
	end
	if existing ~= nil then
		existing:Destroy() -- wrong class; recreate rather than fail obscurely
	end
	local folder = Instance.new("Folder")
	folder.Name = Net.FolderName
	folder.Parent = ReplicatedStorage
	return folder
end

local function ensureRemote(name: string, className: string): Instance
	local folder = remotesFolder or ensureRemoteFolder()
	local existing = folder:FindFirstChild(name)
	if existing ~= nil and existing.ClassName == className then
		return existing
	end
	if existing ~= nil then
		existing:Destroy()
	end
	local instance = Instance.new(className)
	instance.Name = name
	instance.Parent = folder -- parent last: one replication with final state
	return instance
end

function NetworkingService.Init(registry: any)
	logger = registry:GetLogger():Child("Networking")

	remotesFolder = ensureRemoteFolder()
	for key, definition in pairs(Net.Remotes) do
		remotes[key] = ensureRemote(definition.Name, definition.ClassName)
	end

	-- Subscribe before Start so no profile can be missed.
	PlayerService.OnProfileReleased(function(player: Player)
		limiter:Release(player)
	end)

	logger:Info(
		"remotes ready (%d)",
		(function()
			local count = 0
			for _ in pairs(remotes) do
				count += 1
			end
			return count
		end)()
	)
end

-- Pushes the current projection to one player. Private: never broadcast a
-- player's profile.
function NetworkingService.NotifyProfileChanged(player: Player)
	local view = NetworkingService.GetViewFor(player)
	if view == nil then
		return
	end
	local remote = remotes.ProfileUpdated
	if remote ~= nil and remote:IsA("RemoteEvent") then
		remote:FireClient(player, view)
	end
end

-- ---------------------------------------------------------------------------
-- Handlers
-- ---------------------------------------------------------------------------

local function handleGetProfile(player: Player): any
	-- Cheap reject first: a tight invoke loop never reaches the profile lookup.
	if not limiter:TryConsume(player, "GetProfile", 1) then
		return Validation.err(Validation.Codes.RateLimited, "Too many requests.")
	end

	local profile = DataService.GetProfile(player)
	if profile == nil then
		return Validation.err(Validation.Codes.NotLoaded, "Your profile is still loading.")
	end

	return Validation.ok(buildProfileView(profile))
end

local function handleClientReady(player: Player, payload: any): any
	if not limiter:TryConsume(player, "ClientReady", 1) then
		return
	end

	-- Validate shape before touching anything: an Instance or a function in the
	-- payload is always hostile or a bug.
	if payload ~= nil and not Validation.isPlainTable(payload) then
		logger:Warn("ClientReady from %s had a non-table payload", player.Name)
		return
	end
	if payload ~= nil and not Validation.hasNoInstances(payload) then
		logger:Warn("ClientReady from %s carried an Instance or function", player.Name)
		return
	end

	NetworkingService.NotifyProfileChanged(player)
end

function NetworkingService.Start()
	local getProfile = remotes.GetProfile
	if getProfile ~= nil and getProfile:IsA("RemoteFunction") then
		getProfile.OnServerInvoke = function(player: Player)
			-- A handler must never throw: an error here would propagate to the
			-- client as an opaque failure instead of a usable code.
			local ok, result = pcall(handleGetProfile, player)
			if not ok then
				logger:Error("GetProfile handler error: %s", tostring(result))
				return Validation.err(Validation.Codes.InternalError, "Unexpected server error.")
			end
			return result
		end
	end

	local clientReady = remotes.ClientReady
	if clientReady ~= nil and clientReady:IsA("RemoteEvent") then
		clientReady.OnServerEvent:Connect(function(player: Player, payload: any)
			local ok, err = pcall(handleClientReady, player, payload)
			if not ok then
				logger:Error("ClientReady handler error: %s", tostring(err))
			end
		end)
	end

	logger:Info("networking online")
end

function NetworkingService.GetRateLimiter(): any
	return limiter
end

NetworkingService._internal = {
	buildProfileView = buildProfileView,
	handleGetProfile = handleGetProfile,
	handleClientReady = handleClientReady,
	getRemote = function(name: string): any
		return remotes[name]
	end,
}

return NetworkingService
