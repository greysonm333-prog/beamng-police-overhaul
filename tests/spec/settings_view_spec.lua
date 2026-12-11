local V = require("pog_lib/settings_view")

local function described()
  return {
    { key = "enabled", type = "boolean", value = true, default = true },
    { key = "debug.overlay", type = "boolean", value = true, default = false, description = "3D markers" },
    { key = "pool.size", type = "integer", value = 9, default = 9 },
    { key = "chase.pitEnabled", type = "boolean", value = true, default = true, description = "Units may PIT you" },
    { key = "chase.pitNeedsBackup", type = "boolean", value = true, default = false },
    { key = "chase.pursuitAggression", type = "number", value = 0.75 + 1e-12, default = 0.75 },
    { key = "zzz.thing", type = "string", value = "a", default = "a" },
  }
end

describe("settings view", function()
  it("groups keys by their first part, core sections under mod", function()
    expect(V.groupOf("chase.pitEnabled")).toBe("chase")
    expect(V.groupOf("enabled")).toBe("mod")
    expect(V.groupOf("debug.overlay")).toBe("mod")
    expect(V.groupOf("rng.seed")).toBe("mod")
  end)

  it("turns camel case into words", function()
    expect(V.humanize("pitNeedsBackup")).toBe("pit needs backup")
    expect(V.humanize("squadDistanceM")).toBe("squad distance m")
    expect(V.humanize("maxBackups")).toBe("max backups")
    expect(V.humanize("enabled")).toBe("enabled")
  end)

  it("lists tabs in the fixed order with counts, unknown groups last", function()
    local groups = V.groups(described())
    local ids = {}
    for i, grp in ipairs(groups) do ids[i] = grp.id end
    expect(ids).toEqual({ "mod", "chase", "pool", "zzz" })
    expect(groups[1].count).toBe(2)
    expect(groups[1].changed).toBe(1)
    expect(groups[2].label).toBe("Cops")
    expect(groups[2].changed).toBe(1) -- float noise on aggression is not a change
    expect(groups[4].label).toBe("zzz")
  end)

  it("gives rows of one group with short names and the changed flag", function()
    local rows = V.rows(described(), "chase")
    expect(#rows).toBe(3)
    expect(rows[1].name).toBe("pit enabled")
    expect(rows[2].changed).toBe(true)
    expect(rows[1].changed).toBe(false)
  end)

  it("passes the slider flag on to the row", function()
    local list = described()
    list[#list + 1] = { key = "chase.rubberBand", value = 50, default = 50, type = "integer", min = 0, max = 100,
      slider = true }
    local rows = V.rows(list, "all", { search = "rubber" })
    expect(rows[1].slider).toBe(true)
    expect(V.rows(described(), "chase")[1].slider).toBeNil()
  end)

  it("searches keys and descriptions across all groups, and filters changed", function()
    local rows = V.rows(described(), "all", { search = "PIT" })
    expect(#rows).toBe(2)
    rows = V.rows(described(), "all", { search = "markers" })
    expect(rows[1].key).toBe("debug.overlay")
    rows = V.rows(described(), nil, { changedOnly = true })
    expect(#rows).toBe(2)
    expect(V.changedKeys(described(), "chase")).toEqual({ "chase.pitNeedsBackup" })
  end)

  it("is safe with nothing", function()
    expect(V.groups(nil)).toEqual({})
    expect(V.rows(nil, "mod")).toEqual({})
  end)
end)
