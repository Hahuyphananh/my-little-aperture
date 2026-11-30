--!strict
-- DataService -- persistence and the authoritative per-player profile.
--
-- Responsibilities
--   * claim / release a session lock per player
--   * load and migrate a profile
--   * autosave dirty profiles, save on leave, save everyone on shutdown
--   * refuse to write when the load failed or ownership was lost
--
-- Does NOT: create the Blessed Land, grant currency, validate remotes, or know
-- anything about the UI. Higher services call `MarkDirty` after they mutate a
-- profile; they never talk to DataStore directly.
--
-- Safety rules encoded here:
--   * a failed load marks the session `loadFailed` and blocks saving, so a
--     default profile can never overwrite real progress
--   * every write checks the session lock inside UpdateAsync, so a stale server
--     cannot overwrite a newer one
--   * saves are coalesced and skipped when nothing changed

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))
local Utilities = require(Shared:WaitForChild("Utilities"))

local Infrastructure = script.Parent.Parent:WaitForChild("Infrastructure")
local PersistenceFolder = Infrastructure:WaitForChild("Persistence")
local Persistence = require(PersistenceFolder)
local ProfileSchema = require(PersistenceFolder:WaitForChild("ProfileSchema"))
local Validation = require(Infrastructure:WaitForChild("Validation"))

export type Session = {
	UserId: number,
	SessionId: string,
	Profile: Types.Profile?,
	Loaded: boolean,
	LoadFailed: boolean,
	IsNew: boolean,
	Dirty: boolean,
	DirtySince: number?,
	LastSaveAt: number,
	ConsecutiveFailures: number,
	SaveQueued: boolean,
	JoinedAt: number,
}

local DataService = {}
DataService.Name = "DataService"
DataService.Dependencies = {}

-- The lock owner for this server. game.JobId is empty in Studio, so a GUID is the
-- only value that is unique per server *and* per Studio session.
local SESSION_ID = HttpService:GenerateGUID(false)

local sessions: { [Player]: Session } = {}
local logger: any = nil
local adapter: any = nil
local persistenceInfo: any = nil
local running = false
local autosaveThread: thread? = nil

local SAVE_DEBOUNCE_SECONDS = 5

local function keyFor(userId: number): string
	return string.format("Player_%d", userId)
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function DataService.Init(registry: any)
	logger = registry:GetLogger():Child("DataService")

	local overrides = registry.__persistenceOverrides
	persistenceInfo = Persistence.create(logger, overrides)
	adapter = persistenceInfo.adapter

	logger:Info("session %s ready (%s)", SESSION_ID, adapter:Describe())
end

function DataService.Start()
	running = true

	autosaveThread = task.spawn(function()
		while running do
			task.wait(Config.Persistence.AutosaveIntervalSeconds)
			if not running then
				break
			end
			DataService.AutosaveAll()
		end
	end)

	-- BindToClose gets 30 s in total. Players may already be gone by the time it
	-- runs, so we save every session still held in memory.
	game:BindToClose(function()
		running = false
		local held = {}
		for player in pairs(sessions) do
			held[#held + 1] = player
		end

		if #held == 0 then
			return
		end

		logger:Info("shutdown: saving %d session(s)", #held)

		local remaining = #held
		for _, player in ipairs(held) do
			task.spawn(function()
				DataService.SavePlayer(player, { release = true, reason = "BindToClose" })
				remaining -= 1
			end)
		end

		local deadline = os.clock() + 25
		while remaining > 0 and os.clock() < deadline do
			task.wait(0.1)
		end
	end)
end

function DataService.Stop()
	running = false
	if autosaveThread then
		task.cancel(autosaveThread)
		autosaveThread = nil
	end
end

-- ---------------------------------------------------------------------------
-- Load
-- ---------------------------------------------------------------------------

-- Loads (or creates) a profile and claims the session lock.
-- Returns (ok, code, profile, isNew).
function DataService.LoadPlayer(player: Player): (boolean, string, Types.Profile?, boolean)
	if sessions[player] ~= nil then
		-- Already loaded in this server. Idempotent: a duplicate PlayerAdded must
		-- not create a second profile and a second lock.
		local existing = sessions[player]
		return existing.Loaded,
			if existing.Loaded then Validation.Codes.OK else Validation.Codes.NotLoaded,
			existing.Profile,
			existing.IsNew
	end

	local session: Session = {
		UserId = player.UserId,
		SessionId = SESSION_ID,
		Profile = nil,
		Loaded = false,
		LoadFailed = false,
		IsNew = false,
		Dirty = false,
		DirtySince = nil,
		LastSaveAt = 0,
		ConsecutiveFailures = 0,
		SaveQueued = false,
		JoinedAt = os.time(),
	}
	sessions[player] = session

	local key = keyFor(player.UserId)
	local ok, claimed, storedData, err = adapter:LoadWithRetry(
		key,
		SESSION_ID,
		Config.Persistence.LeaseSeconds,
		Config.Persistence.MaxLoadAttempts,
		Config.Persistence.RetryBaseDelaySeconds
	)

	if not ok then
		-- Network/permission failure. NOT a new player: block saves.
		session.LoadFailed = true
		logger:Error("load failed for %s (%d): %s", player.Name, player.UserId, tostring(err))
		return false, Validation.Codes.InternalError, nil, false
	end

	if not claimed then
		-- Another live server owns the key. Refuse rather than risk a rollback.
		session.LoadFailed = true
		logger:Warn("duplicate session for %s (%d): %s", player.Name, player.UserId, tostring(err))
		return false, Validation.Codes.Unauthorised, nil, false
	end

	local profile: Types.Profile
	local isNew = false

	if storedData == nil then
		isNew = true
		profile = ProfileSchema.createDefault(player.UserId, player.Name, os.time())
	else
		local applied: { number } = {}
		profile, applied = ProfileSchema.migrate(storedData)
		if #applied > 0 then
			logger:Info("migrated %s from v%s", player.Name, table.concat(applied, ","))
			session.Dirty = true
		end
	end

	-- Identity fields are server-owned and refreshed on every load.
	profile.Player.UserId = player.UserId
	profile.Player.DisplayName = player.Name
	profile.Player.LastSeenAt = os.time()
	profile.Player.SessionCount += 1
	profile.Statistics.SessionCount = profile.Player.SessionCount

	session.Profile = profile
	session.Loaded = true
	session.IsNew = isNew
	session.LastSaveAt = os.clock()

	if isNew then
		session.Dirty = true -- persist the new profile promptly
		logger:Info("new profile for %s (%d)", player.Name, player.UserId)
	else
		logger:Info("loaded %s (%d) v%d", player.Name, player.UserId, profile.DataVersion)
	end

	return true, Validation.Codes.OK, profile, isNew
end

-- ---------------------------------------------------------------------------
-- Access
-- ---------------------------------------------------------------------------

function DataService.GetProfile(player: Player): Types.Profile?
	local session = sessions[player]
	if session == nil or not session.Loaded then
		return nil
	end
	return session.Profile
end

function DataService.IsLoaded(player: Player): boolean
	local session = sessions[player]
	return session ~= nil and session.Loaded
end

function DataService.GetSession(player: Player): Session?
	return sessions[player]
end

function DataService.GetSessionId(): string
	return SESSION_ID
end

function DataService.GetPersistenceInfo(): any
	return persistenceInfo
end

function DataService.GetAdapter(): any
	return adapter
end

-- Marks the profile for the next autosave. Cheap: no DataStore call.
function DataService.MarkDirty(player: Player)
	local session = sessions[player]
	if session == nil or not session.Loaded then
		return
	end
	if not session.Dirty then
		session.Dirty = true
		session.DirtySince = os.time()
	end
end

-- ---------------------------------------------------------------------------
-- Save
-- ---------------------------------------------------------------------------

-- Saves one profile. `release` clears the session lock (used on leave/shutdown).
function DataService.SavePlayer(player: Player, options: { release: boolean?, reason: string? }?): (boolean, string?)
	local opts = options or {}
	local session = sessions[player]

	if session == nil then
		return false, "no session"
	end

	if session.LoadFailed then
		-- Deliberately refuse: writing defaults here is how real data gets wiped.
		logger:Warn("refusing to save %s: load had failed", player.Name)
		return false, "load failed"
	end

	if not session.Loaded or session.Profile == nil then
		return false, "not loaded"
	end

	-- Skip a write when nothing changed, unless we must release the lock.
	if not session.Dirty and opts.release ~= true then
		return true, nil
	end

	local profile = session.Profile
	local key = keyFor(session.UserId)

	-- Snapshot identity before any yield; after PlayerRemoving the Player may be
	-- destroyed while we wait on the network.
	local userId = session.UserId
	local release = opts.release == true

	local ok, owned, err = adapter:SaveWithLock(key, profile, SESSION_ID, Config.Persistence.LeaseSeconds, release)

	if ok then
		session.Dirty = false
		session.DirtySince = nil
		session.ConsecutiveFailures = 0
		session.LastSaveAt = os.clock()
		if release then
			session.Loaded = false
		end
		return true, nil
	end

	session.ConsecutiveFailures += 1
	logger:Error(
		"save failed for %d (%s), attempt %d: %s",
		userId,
		tostring(opts.reason or "auto"),
		session.ConsecutiveFailures,
		tostring(err)
	)

	if not owned then
		-- We no longer own the key; retrying would be pointless and risky.
		session.LoadFailed = true
	end

	if session.ConsecutiveFailures >= Config.Persistence.MaxConsecutiveSaveFailures then
		logger:Error("save failures exceeded threshold for %d; manual investigation needed", userId)
	end

	return false, tostring(err)
end

-- Saves now but coalesces bursts: at most one queued save per player at a time.
function DataService.RequestSave(player: Player)
	local session = sessions[player]
	if session == nil or not session.Loaded then
		return
	end
	if session.SaveQueued then
		return
	end
	session.SaveQueued = true

	task.delay(SAVE_DEBOUNCE_SECONDS, function()
		session.SaveQueued = false
		if sessions[player] ~= nil then
			DataService.SavePlayer(player, { reason = "debounced" })
		end
	end)
end

function DataService.AutosaveAll()
	local saved, failed = 0, 0
	for player, session in pairs(sessions) do
		if session.Loaded and session.Dirty then
			local ok = DataService.SavePlayer(player, { reason = "autosave" })
			if ok then
				saved += 1
			else
				failed += 1
			end
		end
	end
	if saved > 0 or failed > 0 then
		logger:Debug("autosave: %d saved, %d failed", saved, failed)
	end
end

-- Final save + lock release. The session leaves memory only after this returns.
function DataService.ReleasePlayer(player: Player): (boolean, string?)
	local session = sessions[player]
	if session == nil then
		return true, nil
	end

	local ok, err = DataService.SavePlayer(player, { release = true, reason = "PlayerRemoving" })
	sessions[player] = nil
	return ok, err
end

-- ---------------------------------------------------------------------------
-- Diagnostics (development only)
-- ---------------------------------------------------------------------------

function DataService.GetStatus(): { playerCount: number, loadedCount: number, dirtyCount: number, mode: string }
	local loaded, dirty = 0, 0
	for _, session in pairs(sessions) do
		if session.Loaded then
			loaded += 1
		end
		if session.Dirty then
			dirty += 1
		end
	end
	return {
		playerCount = DataService.SessionCount(),
		loadedCount = loaded,
		dirtyCount = dirty,
		mode = if persistenceInfo then persistenceInfo.mode else "uninitialised",
	}
end

function DataService.SessionCount(): number
	local count = 0
	for _ in pairs(sessions) do
		count += 1
	end
	return count
end

-- Exposed so the test suite can drive the exact same code with a seeded adapter.
DataService._internal = {
	keyFor = keyFor,
	setAdapter = function(newAdapter: any, info: any?)
		adapter = newAdapter
		if info then
			persistenceInfo = info
		end
	end,
	clearSessions = function()
		table.clear(sessions)
	end,
	getSessions = function(): { [Player]: Session }
		return sessions
	end,
}

return DataService
