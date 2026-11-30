--!strict
-- Per-player, per-remote token bucket rate limiting.
--
-- Budgets are assigned by server cost: a cheap read costs 1, anything that writes
-- profile data or touches a DataStore costs more. Rejection happens before any
-- expensive work, and buckets are released on PlayerRemoving so the table cannot
-- grow without bound.

local RateLimiter = {}

type Bucket = {
	tokens: number,
	updatedAt: number,
}

type Limiter = {
	_capacity: number,
	_refillPerSecond: number,
	_buckets: { [string]: Bucket },
	TryConsume: (self: Limiter, player: Player, key: string, cost: number?) -> boolean,
	Peek: (self: Limiter, player: Player, key: string) -> number,
	Release: (self: Limiter, player: Player) -> (),
	ReleaseAll: (self: Limiter) -> (),
	Stats: (self: Limiter) -> { keys: number },
}

local RateLimiterClass = {}
RateLimiterClass.__index = RateLimiterClass

local function bucketKey(player: Player, key: string): string
	return string.format("%d:%s", player.UserId, key)
end

function RateLimiter.new(capacity: number, refillPerSecond: number): Limiter
	local self = setmetatable({
		_capacity = math.max(1, capacity),
		_refillPerSecond = math.max(0, refillPerSecond),
		_buckets = {} :: { [string]: Bucket },
	}, RateLimiterClass)
	return self :: any
end

-- Consumes `cost` tokens if available. Returns false when the caller should be
-- rejected; never throws.
function RateLimiterClass:TryConsume(player: Player, key: string, cost: number?): boolean
	local spend = cost or 1
	if spend <= 0 then
		return true
	end

	local id = bucketKey(player, key)
	local now = os.clock()
	local bucket = self._buckets[id]

	if bucket == nil then
		bucket = { tokens = self._capacity, updatedAt = now }
		self._buckets[id] = bucket
	else
		-- Refill is capped at capacity so an idle player cannot bank unlimited
		-- requests, and a burst is bounded by the bucket size.
		local elapsed = math.max(0, now - bucket.updatedAt)
		bucket.tokens = math.min(self._capacity, bucket.tokens + elapsed * self._refillPerSecond)
		bucket.updatedAt = now
	end

	if bucket.tokens < spend then
		return false
	end

	bucket.tokens -= spend
	return true
end

function RateLimiterClass:Peek(player: Player, key: string): number
	local bucket = self._buckets[bucketKey(player, key)]
	if bucket == nil then
		return self._capacity
	end
	return bucket.tokens
end

function RateLimiterClass:Release(player: Player)
	local prefix = string.format("%d:", player.UserId)
	for id in pairs(self._buckets) do
		if string.sub(id, 1, #prefix) == prefix then
			self._buckets[id] = nil
		end
	end
end

function RateLimiterClass:ReleaseAll()
	table.clear(self._buckets)
end

function RateLimiterClass:Stats(): { keys: number }
	local count = 0
	for _ in pairs(self._buckets) do
		count += 1
	end
	return { keys = count }
end

RateLimiter.prototype = RateLimiterClass

return RateLimiter
