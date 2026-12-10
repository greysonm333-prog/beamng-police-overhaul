-- pog_lib/tracers: the glowing streak a round leaves (Greyson 2026-12-10: "MAKE tracers work for guns").
local T = require("pog_lib/tracers")

local ORIGIN = { x = 0, y = 0, z = 1 }
local DIR = { x = 0, y = 1, z = 0 }
local CAM = { x = 0, y = -1, z = 1.2 }   -- behind the muzzle, a little above: the shooter's eye

local function at(y) return { x = 0, y = y, z = 1 } end

local function recorder()
  local tris = {}
  return tris, function(a, b, c, rgba) tris[#tris + 1] = { a, b, c, rgba } end
end

describe("tracers: streak geometry", function()
  it("draws nothing within the first metres of the muzzle", function()
    expect(T.streak(ORIGIN, at(T.NEAR_M - 0.1), DIR, 360, 1 / 60)).toBeNil()
  end)

  it("runs back from the round by one frame of flight, never behind the muzzle cut", function()
    local tail, head = T.streak(ORIGIN, at(40), DIR, 360, 1 / 60)
    expect(head.y).toBe(40)
    expect(tail.y).toBeNear(40 - 6, 1e-9)
    tail = T.streak(ORIGIN, at(5), DIR, 360, 1 / 60)
    expect(tail.y).toBeNear(T.NEAR_M, 1e-9)
  end)

  it("is at least STREAK_S of flight long even at high frame rates", function()
    local tail = T.streak(ORIGIN, at(80), DIR, 400, 1 / 240)
    expect(80 - tail.y).toBeNear(400 * T.STREAK_S, 1e-9)
  end)

  it("fades in over the first metres and is full brightness after FULL_M", function()
    expect(T.brightness(T.NEAR_M)).toBe(0)
    expect(T.brightness(T.FULL_M)).toBe(1)
    expect(T.brightness(100)).toBe(1)
    local mid = T.brightness((T.NEAR_M + T.FULL_M) / 2)
    expect(mid > 0.3 and mid < 0.8).toBeTruthy()
  end)

  it("draws a camera-facing sliver: two triangles, one per side, pointed at the tail", function()
    local tris, tri = recorder()
    T.drawStreak(at(30), at(40), CAM, 1, tri)
    expect(#tris).toBe(2)
    for _, t in ipairs(tris) do
      expect(t[3].y).toBe(30)            -- the point is the tail
      expect(t[1].y).toBe(40)
      expect(math.abs(t[1].x - t[2].x) > 0).toBeTruthy() -- wide across the view
      expect(t[1].z).toBeNear(t[2].z, 0.01)               -- not up/down: the camera looks along it
      expect(t[4][4] > 0.5).toBeTruthy()
    end
  end)

  it("keeps the sliver a few pixels wide far away and thin up close", function()
    local near, far = {}, {}
    T.drawStreak(at(3), at(4), CAM, 1, function(a, b) near[#near + 1] = math.abs(a.x - b.x) end)
    T.drawStreak(at(290), at(300), CAM, 1, function(a, b) far[#far + 1] = math.abs(a.x - b.x) end)
    expect(near[1]).toBeNear(2 * T.MIN_HALF_M, 1e-9)
    expect(far[1] > near[1] * 10).toBeTruthy()
    expect(far[1] <= 2 * T.MAX_HALF_M).toBeTruthy()
  end)

  it("reuses a handful of colour tables (the adapter caches one packed colour per table)", function()
    local seen, n = {}, 0
    for i = 0, 100 do
      local c = T.colour(i / 100)
      if not seen[c] then seen[c], n = true, n + 1 end
    end
    expect(n <= T.ALPHA_STEPS + 1).toBeTruthy()
  end)
end)

describe("tracers: store", function()
  it("draws a live round each frame and nothing for a round still at the muzzle", function()
    local s = T.new()
    local tris, tri = recorder()
    s:begin(0, CAM, tri)
    s:round(ORIGIN, at(1), DIR, 360, CAM, tri)
    expect(#tris).toBe(0)
    s:round(ORIGIN, at(12), DIR, 360, CAM, tri)
    expect(#tris).toBe(2)
  end)

  it("keeps the last streak of a round that ended glowing for a moment, fading out", function()
    local s = T.new()
    s:ended(ORIGIN, at(15), DIR, 360, 1.0)
    expect(s:count()).toBe(1)
    local tris, tri = recorder()
    s:begin(1.0 + T.AFTERGLOW_S * 0.2, CAM, tri)
    expect(#tris).toBe(2)
    local early = tris[1][4][4]
    tris, tri = recorder()
    s:begin(1.0 + T.AFTERGLOW_S * 0.8, CAM, tri)
    expect(#tris).toBe(2)
    expect(tris[1][4][4] < early).toBeTruthy()
    tris, tri = recorder()
    s:begin(1.0 + T.AFTERGLOW_S * 1.1, CAM, tri)
    expect(#tris).toBe(0)
    expect(s:count()).toBe(0)
  end)

  it("shows a round that hit within one frame of the muzzle (it never lived through a draw)", function()
    local s = T.new()
    s:ended(ORIGIN, at(6), DIR, 360, 0)
    local tris, tri = recorder()
    s:begin(0.01, CAM, tri)
    expect(#tris).toBe(2)
    expect(tris[1][3].y).toBeNear(T.NEAR_M, 1e-9)
  end)

  it("caps what it draws in one frame", function()
    local s = T.new()
    for _ = 1, T.MAX_DRAWN + 20 do s:ended(ORIGIN, at(30), DIR, 360, 0) end
    expect(s:count()).toBe(T.MAX_DRAWN)
    local tris, tri = recorder()
    s:begin(0.01, CAM, tri)
    for _ = 1, 30 do s:round(ORIGIN, at(30), DIR, 360, CAM, tri) end
    expect(#tris).toBe(2 * T.MAX_DRAWN)
  end)

  it("clears", function()
    local s = T.new()
    s:ended(ORIGIN, at(30), DIR, 360, 0)
    s:clear()
    expect(s:count()).toBe(0)
  end)
end)
