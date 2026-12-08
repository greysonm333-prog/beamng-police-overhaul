local view = require("pog_lib/dashcam_view")

describe("dash cam split screen layout", function()
  it("covers the bottom half, fading in from the split line", function()
    local s = view.strips(1920, 1080, { split = 0.5, fade = 0.3, bands = 6 })
    expect(#s).toBe(7)
    expect(s[1].y0).toBeNear(540, 1e-9)
    expect(s[#s].y1).toBeNear(1080, 1e-9)
    expect(s[#s].alpha).toBe(1)
    for i = 2, #s do
      expect(s[i].y0).toBeNear(s[i - 1].y1, 1e-9)        -- no gaps
      expect(s[i].v0).toBeNear(s[i - 1].v1, 1e-9)        -- texture continues
      expect(s[i].alpha >= s[i - 1].alpha).toBe(true)    -- opacity only rises
    end
    expect(s[1].alpha < 0.1).toBe(true)
    expect(s[1].v0).toBe(0)
    expect(s[#s].v1).toBe(1)
  end)

  it("mirrors by swapping the horizontal texture coordinates", function()
    local s = view.strips(100, 100, { mirror = true, fade = 0 })
    expect(#s).toBe(1)
    expect(s[1].u0).toBe(1)
    expect(s[1].u1).toBe(0)
  end)

  it("sizes the rear render to the overlay at the chosen quality", function()
    local w, h = view.rearResolution(1920, 1080, 0.5, 0.5)
    expect(w).toBe(960)
    expect(h).toBe(270)
    local lw, lh = view.rearResolution(100, 100, 0.01, 0.5)
    expect(lw).toBe(64)
    expect(lh).toBe(36)
  end)

  it("tips the front camera further down while the split screen is on", function()
    expect(view.frontPitch(nil, false)).toBe(view.FRONT_PITCH_DEG)
    expect(view.frontPitch(nil, true)).toBe(view.SPLIT_PITCH_DEG)
    expect(view.frontPitch(view.FRONT_PITCH_DEG + 2, true)).toBe(view.SPLIT_PITCH_DEG + 2)
  end)
end)
