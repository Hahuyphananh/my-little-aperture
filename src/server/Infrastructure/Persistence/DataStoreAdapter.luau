--!strict
-- DataStore-backed persistence.
--
-- Record shape at each key is the `StoredRecord` envelope:
--   { data = <Profile>, lock = { owner = <sessionId>, at = <unix> } }
--
-- The lock and the data live in the SAME key so a single `UpdateAsync` can check
-- ownership and write atomically. That is the only way to stop a stale server
-- from overwriting newer progress after a rejoin race or teleport.
--
-- Every network call is wrapped in pcall. A failed *load* is not "new player";
-- the caller must refuse to save in that case, otherwise defaults overwrite real
-- data.

local DataStoreService = game:GetService("DataStoreService")
local RunService = game:GetService("RunService")

local ProfileSchema = require(script.Parent:WaitForChild("ProfileSchema"))

local DataStoreAdapter = {}
DataStoreAdapter.__index = DataStoreAdapter

export type Adapter = {
	LoadWithLock: (
		self: Adapter,
		key: string,
		sessionId: string,
		leaseSeconds: number
	) -> (boolean, boolean, any?, string?),
	SaveWithLock: (
		self: Adapter,
		key: string,
		profile: any,
		sessionId: string,
		leaseSeconds: number,
		release: boolean
	) -> (boolean, boolean, string?),
	ReadUncached: (self: Adapter, key: string) -> (boolean, any?, string?),
	Describe: (self: Adapter) -> string,
}

-- Exponential backoff with jitter, so a throttled fleet does not retry in lockstep.
local function backoff(attempt: number, base: number)
	local delay = base * (2 ^ (attempt - 1))
	return delay + math.random() * 0.5
end

function DataStoreAdapter.new(logger: any, storeName: string)
	local ok, storeOrError = pcall(function()
		return DataStoreService:GetDataStore(storeName)
	end)

	local self = setmetatable({
		_logger = logger,
		_storeName = storeName,
		_store = if ok then storeOrError else nil,
		_unavailableReason = if ok then nil else tostring(storeOrError),
	}, DataStoreAdapter)

	if not ok then
		logger:Error("DataStore %q unavailable: %s", storeName, tostring(storeOrError))
	end

	return self :: any
end

function DataStoreAdapter:Describe(): string
	if self._store == nil then
		return string.format("DataStore(%s, UNAVAILABLE: %s)", self._storeName, tostring(self._unavailableReason))
	end
	local access = if RunService:IsStudio() then "studio" else "live"
	return string.format("DataStore(%s, %s)", self._storeName, access)
end

-- Claims the key for this session and returns the stored profile.
--
-- Returns (ok, claimed, profile, err):
--   ok       -- the request completed (network succeeded)
--   claimed  -- this session now owns the lock
--   profile  -- the stored profile, or nil for a genuinely new player
--   err      -- failure detail when ok is false
function DataStoreAdapter:LoadWithLock(
	key: string,
	sessionId: string,
	leaseSeconds: number
): (boolean, boolean, any?, string?)
	local store = self._store
	if store == nil then
		return false, false, nil, self._unavailableReason or "DataStore unavailable"
	end

	local claimed = false
	local loaded: any = nil
	local claimedByOther = false
	local lastError: string? = nil

	local ok = pcall(function()
		store:UpdateAsync(key, function(record: any, _keyInfo: any): any
			record = record or {}

			local lock = record.lock
			local now = os.time()

			-- `claimed` resets because the callback may run more than once when
			-- another server wins the race.
			claimed = false

			if lock ~= nil and type(lock) == "table" and lock.owner ~= sessionId then
				local age = now - (tonumber(lock.at) or 0)
				if age < leaseSeconds then
					claimedByOther = true
					return nil -- cancel the write: someone else is live
				end
			end

			record.lock = { owner = sessionId, at = now }
			claimed = true
			claimedByOther = false
			loaded = record.data

			return record
		end)
	end)

	if not ok then
		lastError = "UpdateAsync failed during claim"
		return false, false, nil, lastError
	end

	if not claimed then
		return true, false, nil, if claimedByOther then "locked by another session" else "claim cancelled"
	end

	return true, true, loaded, nil
end

-- Writes the profile only while this session still owns the key.
-- `release = true` clears the lock in the same write as the final save.
function DataStoreAdapter:SaveWithLock(
	key: string,
	profile: any,
	sessionId: string,
	leaseSeconds: number,
	release: boolean
): (boolean, boolean, string?)
	local store = self._store
	if store == nil then
		return false, false, self._unavailableReason or "DataStore unavailable"
	end

	local writable, reason = ProfileSchema.isWritable(profile)
	if not writable then
		-- Never write something we already know is broken.
		return false, true, string.format("refusing to persist: %s", tostring(reason))
	end

	local owned = false
	local ok, err = pcall(function()
		store:UpdateAsync(key, function(record: any): any
			if record == nil or type(record.lock) ~= "table" or record.lock.owner ~= sessionId then
				owned = false
				return nil -- lost ownership: do not write a stale snapshot
			end

			owned = true
			record.data = profile
			record.lock = if release then nil else { owner = sessionId, at = os.time() }
			return record
		end)
	end)

	if not ok then
		return false, owned, tostring(err)
	end

	if not owned then
		return false, false, "session no longer owns the key"
	end

	return true, true, nil
end

-- Uncached read, used by tests and the debug service to confirm what actually
-- reached the store (GetAsync caches for ~4 s, which hides write bugs).
function DataStoreAdapter:ReadUncached(key: string): (boolean, any?, string?)
	local store = self._store
	if store == nil then
		return false, nil, self._unavailableReason or "DataStore unavailable"
	end

	local options = Instance.new("DataStoreGetOptions")
	options.UseCache = false

	local ok, result = pcall(function()
		return store:GetAsync(key, options)
	end)

	if not ok then
		return false, nil, tostring(result)
	end

	return true, result, nil
end

-- Retrying wrapper for the load path. Safe to repeat: a claim either succeeds or
-- tells us it is held by someone else, so a duplicate attempt cannot corrupt data.
function DataStoreAdapter:LoadWithRetry(
	key: string,
	sessionId: string,
	leaseSeconds: number,
	maxAttempts: number,
	baseDelay: number
): (boolean, boolean, any?, string?)
	local lastError: string? = nil

	for attempt = 1, maxAttempts do
		local ok, claimed, profile, err = self:LoadWithLock(key, sessionId, leaseSeconds)

		if ok and claimed then
			return true, true, profile, nil
		end

		-- Holding the lock elsewhere is not a network problem: retry, because a
		-- previous server may be shutting down and about to release it.
		lastError = err

		if attempt < maxAttempts then
			task.wait(backoff(attempt, baseDelay))
		end
	end

	return false, false, nil, lastError
end

DataStoreAdapter.backoff = backoff

return DataStoreAdapter
