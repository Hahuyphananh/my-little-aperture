--!strict
-- In-memory persistence adapter used in Studio.
--
-- Two jobs:
--   1. A Studio Play session must never be able to overwrite a live player's
--      record. With this adapter there is no network call at all, so the worst
--      case is losing the test session's own changes.
--   2. It implements the *same* lock semantics as DataStoreAdapter, so the
--      duplicate-session, rejoin and migration tests exercise real code paths
--      rather than a simplified stub.
--
-- Failures and latency can be injected to test the error branches.

local ProfileSchema = require(script.Parent:WaitForChild("ProfileSchema"))

local MockAdapter = {}
MockAdapter.__index = MockAdapter

-- Seed records for tests, keyed by DataStore key.
function MockAdapter.new(logger: any, seed: { [string]: any }?)
	local self = setmetatable({
		_logger = logger,
		_records = {} :: { [string]: any },
		_failNextLoads = 0,
		_failNextSaves = 0,
		_writeCount = 0,
		_loadCount = 0,
	}, MockAdapter)

	if seed then
		for key, record in pairs(seed) do
			self._records[key] = record
		end
	end

	-- Deterministic key ordering helps tests that iterate.
	self._keysCache = nil

	return self :: any
end

function MockAdapter:Describe(): string
	return "MockAdapter(in-memory, Studio-safe)"
end

-- Test hooks ---------------------------------------------------------------

function MockAdapter:InjectLoadFailures(count: number)
	self._failNextLoads = count
end

function MockAdapter:InjectSaveFailures(count: number)
	self._failNextSaves = count
end

function MockAdapter:GetWriteCount(): number
	return self._writeCount
end

function MockAdapter:GetLoadCount(): number
	return self._loadCount
end

function MockAdapter:Peek(key: string): any
	return self._records[key]
end

function MockAdapter:Seed(key: string, record: any)
	self._records[key] = record
end

function MockAdapter:Reset()
	table.clear(self._records)
	self._writeCount = 0
	self._loadCount = 0
	self._failNextLoads = 0
	self._failNextSaves = 0
end

-- Adapter interface --------------------------------------------------------

function MockAdapter:LoadWithLock(
	key: string,
	sessionId: string,
	leaseSeconds: number
): (boolean, boolean, any?, string?)
	self._loadCount += 1

	if self._failNextLoads > 0 then
		self._failNextLoads -= 1
		return false, false, nil, "injected load failure"
	end

	local record = self._records[key]
	if record == nil then
		record = {}
		self._records[key] = record
	end

	local lock = record.lock
	local now = os.time()

	if lock ~= nil and type(lock) == "table" and lock.owner ~= sessionId then
		local age = now - (tonumber(lock.at) or 0)
		if age < leaseSeconds then
			return true, false, nil, "locked by another session"
		end
	end

	record.lock = { owner = sessionId, at = now }
	return true, true, record.data, nil
end

function MockAdapter:SaveWithLock(
	key: string,
	profile: any,
	sessionId: string,
	leaseSeconds: number,
	release: boolean
): (boolean, boolean, string?)
	-- Mirror the real adapter's contract so tests catch an unwritable profile
	-- here instead of only in production.
	local writable, reason = ProfileSchema.isWritable(profile)
	if not writable then
		return false, true, string.format("refusing to persist: %s", tostring(reason))
	end

	if self._failNextSaves > 0 then
		self._failNextSaves -= 1
		return false, true, "injected save failure"
	end

	local record = self._records[key]
	if record == nil or type(record.lock) ~= "table" or record.lock.owner ~= sessionId then
		return false, false, "session no longer owns the key"
	end

	self._writeCount += 1
	record.data = profile
	record.lock = if release then nil else { owner = sessionId, at = os.time() }
	return true, true, nil
end

function MockAdapter:ReadUncached(key: string): (boolean, any?, string?)
	local record = self._records[key]
	if record == nil then
		return true, nil, nil
	end
	return true, record, nil
end

return MockAdapter
