-- pog_core_rng: seeded random numbers, so a chase can be replayed from its seed.
--
--   local rng = pog_core_rng.new(12345)
--   rng:next()            --> float in [0, 1)
--   rng:int(1, 6)         --> whole number in [1, 6]
--   rng:range(2.0, 5.0)   --> float in [2, 5)
--   rng:chance(0.25)      --> true about a quarter of the time
--   rng:pick({ "a", "b" })
--   rng:fork("radio")     --> independent stream derived from this one's seed
--
-- Algorithm: xorshift32 (Marsaglia), using LuaJIT's bit library. The same seed
-- gives the same sequence on every machine. Not for cryptography.
-- No BeamNG dependencies; unit-tested outside the game.

local bit = require("bit")
local band, bxor, lshift, rshift, tobit = bit.band, bit.bxor, bit.lshift, bit.rshift, bit.tobit

local M = {}

local Rng = {}
Rng.__index = Rng

local TWO32 = 4294967296

-- 32-bit multiply modulo 2^32, exact in doubles (each partial product stays below 2^53).
local function mul32(a, b)
  local lo = band(a, 0xFFFF)
  local hi = rshift(a, 16)
  return tobit(((hi * b) % 65536) * 65536 + lo * b)
end

-- Hash any seed (number or string) to a non-zero 32-bit state (FNV-1a).
local function seedState(seed)
  local h = tobit(2166136261) -- FNV-1a offset basis
  local text = tostring(seed)
  for i = 1, #text do
    h = bxor(h, text:byte(i))
    h = mul32(h, 16777619)
  end
  if h == 0 then
    h = tobit(0x9E3779B9)
  end
  return h
end

function M.new(seed)
  local self = setmetatable({}, Rng)
  self.seed = seed == nil and 1 or seed
  self.state = seedState(self.seed)
  -- Discard the first few outputs; xorshift starts weak from similar seeds.
  for _ = 1, 8 do
    self:nextUint()
  end
  return self
end

-- Next raw 32-bit value as a non-negative Lua number in [0, 2^32).
function Rng:nextUint()
  local x = self.state
  x = bxor(x, lshift(x, 13))
  x = bxor(x, rshift(x, 17))
  x = bxor(x, lshift(x, 5))
  self.state = x
  return x % TWO32
end

function Rng:next()
  return self:nextUint() / TWO32
end

function Rng:range(lo, hi)
  return lo + (hi - lo) * self:next()
end

function Rng:int(lo, hi)
  assert(hi >= lo, "rng:int: hi must be >= lo")
  return lo + math.floor(self:next() * (hi - lo + 1))
end

function Rng:chance(p)
  return self:next() < p
end

function Rng:pick(list)
  local n = #list
  if n == 0 then
    return nil
  end
  return list[self:int(1, n)]
end

-- Pick from { {value, weight}, ... } with weights >= 0.
function Rng:weighted(entries)
  local total = 0
  for _, e in ipairs(entries) do
    total = total + math.max(0, e[2])
  end
  if total <= 0 then
    return nil
  end
  local r = self:next() * total
  for _, e in ipairs(entries) do
    r = r - math.max(0, e[2])
    if r < 0 then
      return e[1]
    end
  end
  return entries[#entries][1]
end

-- Normally distributed value (Box-Muller).
function Rng:gauss(mean, sd)
  local u1 = math.max(self:next(), 1e-12)
  local u2 = self:next()
  return (mean or 0) + (sd or 1) * math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2)
end

-- An independent stream whose seed is derived from this stream's seed and a label.
function Rng:fork(label)
  return M.new(tostring(self.seed) .. "/" .. tostring(label))
end

-- Exposed for tests.
M._seedState = seedState

return M
