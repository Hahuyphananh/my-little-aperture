--!strict
-- PlayerService -- player lifecycle.
--
-- Joins and leaves funnel through here so exactly one place decides what happens
-- when a profile cannot be loaded, and exactly one place accrues play time.
--
-- Behaviour on failure:
--   * load error (network/permissions) -> kick, because playing without a profile
--     means every action would be silently discarded
--   * duplicate session (another server owns the key) -> kick with a clear message
--     rather than risk writing over live progress

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Types = require(Shared:WaitForChild("Types"))

local Validation = require(script.Parent.Parent:WaitForChild("Infrastructure"):WaitForChild("Validation"))
local DataService = require(script.Parent:WaitForChild("DataService"))

local PlayerService = {}
PlayerService.Name = "PlayerService"
PlayerService.Dependencies = { "DataService" }

type ReadyCallback = (player: Player, profile: Types.Profile) -> ()
type ReleasedCallback = (player: Player) -> ()

local readyCallbacks: { ReadyCallback } = {}
local releasedCallbacks: { ReleasedCallback } = {}
local sessionStartedAt: { [Player]: number } = {}
local logger: any = nil
local started = false

function PlayerService.Init(registry: any)
	logger = registry:GetLogger():Child("PlayerService")
end

-- Registered during Init by services that need profile notifications, so a
-- callback exists before the first player can be processed.
function PlayerService.OnProfileReady(callback: ReadyCallback)
	table.insert(readyCallbacks, callback)
end

function PlayerService.OnProfileReleased(callback: ReleasedCallback)
	table.insert(releasedCallbacks, callback)
end

local function fireReady(player: Player, profile: Types.Profile)
	for _, callback in ipairs(readyCallbacks) do
		local ok, err = pcall(callback, player, profile)
		if not ok then
			logger:Error("ready callback failed for %s: %s", player.Name, tostring(err))
		end
	end
end

local function fireReleased(player: Player)
	for _, callback in ipairs(releasedCallbacks) do
		local ok, err = pcall(callback, player)
		if not ok then
			logger:Error("released callback failed for %s: %s", player.Name, tostring(err))
		end
	end
end

local function onPlayerAdded(player: Player)
	if not started then
		return
	end

	local ok, code, profile = DataService.LoadPlayer(player)

	if not ok or profile == nil then
		if code == Validation.Codes.Unauthorised then
			player:Kick("Your Blessed Land is already open in another server. Please rejoin in a moment.")
		else
			player:Kick("Your Blessed Land could not be opened. Please rejoin — your data is safe.")
		end
		logger:Warn("rejected %s (%d): %s", player.Name, player.UserId, tostring(code))
		return
	end

	sessionStartedAt[player] = os.clock()

	-- Keep the join cheap: nothing here blocks replication.
	fireReady(player, profile)
	logger:Info("ready: %s (%d) rank=%s", player.Name, player.UserId, profile.Aperture.Rank)
end

local function onPlayerRemoving(player: Player)
	local profile = DataService.GetProfile(player)

	-- Everything that must be read from the Player is read BEFORE the first yield:
	-- the server destroys the Player shortly after this handler runs.
	local playedFor = 0
	if sessionStartedAt[player] ~= nil then
		playedFor = math.max(0, os.clock() - sessionStartedAt[player])
	end

	if profile ~= nil and playedFor > 0 then
		profile.Statistics.PlayTimeSeconds += math.floor(playedFor)
		profile.Player.LastSeenAt = os.time()
		DataService.MarkDirty(player)
	end

	fireReleased(player)
	sessionStartedAt[player] = nil

	DataService.ReleasePlayer(player)
	logger:Info("left: %s (%d)", player.Name, player.UserId)
end

function PlayerService.Start()
	started = true
	-- Loading yields, so each join gets its own thread; otherwise a second player
	-- joining mid-load would wait behind the first one's DataStore call.
	Players.PlayerAdded:Connect(function(player: Player)
		task.spawn(onPlayerAdded, player)
	end)
	Players.PlayerRemoving:Connect(onPlayerRemoving)

	-- A player may have joined before this service connected. Defer so every other
	-- service has finished Start before the first profile is pushed anywhere.
	task.defer(function()
		for _, player in ipairs(Players:GetPlayers()) do
			task.spawn(onPlayerAdded, player)
		end
	end)
end

function PlayerService.Stop()
	started = false
end

function PlayerService.GetPlayTime(player: Player): number
	local startedAt = sessionStartedAt[player]
	if startedAt == nil then
		return 0
	end
	return math.max(0, os.clock() - startedAt)
end

return PlayerService
