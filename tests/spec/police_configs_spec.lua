-- pog_police_configs: fleet selection. INSTALL is the police config list Greyson's 0.40.6 install
-- reported in the M0 spawn spike (60 configs, Config Type = Police).
local configs = require("modfile")("lua/ge/extensions/pog/police/configs.lua")

local function P(model, key, name) return { model_key = model, key = key, Name = name, ["Config Type"] = "Police" } end

local INSTALL = { configs = {
  P("autobello", "carabinieri", "Piccolina Carabinieri (M)"),
  P("bastion", "police_unmarked_v8_awd_A", "Bastion Police (Unmarked) 5.7 AWD (A)"),
  P("bastion", "police_v8_awd_A", "Bastion Police 5.7 AWD (A)"),
  P("bluebuck", "interceptor", "Bluebuck Police Interceptor (A)"),
  P("bluebuck", "police", "Bluebuck Police Package (A)"),
  P("bolide", "polizia", "Bolide 350 Polizia (M)"),
  P("burnside", "4door_late_v8_3A_police", "Special 313 V8 4-Door Sedan Police Package (A)"),
  P("bx", "police_A", "BX-Series Diana Police (A)"),
  P("bx", "police_alt_A", "BX-Series 240BX Police (A)"),
  P("covet", "police", "Covet Police (A)"),
  P("etk800", "844_police_A", "800-Series 844 Police (A)"),
  P("etk800", "854_police_A", "800-Series 854 Polizei (A)"),
  P("etk800", "854_police_A_alt", "800-Series 854 Polizia (A)"),
  P("etkc", "Police", "K-Series Police"),
  P("etkc", "Police 2", "K-Series Police 2"),
  P("etkc", "Police 3", "K-Series Police 3"),
  P("etkc", "kc6x_340_police_highway_A", "K-Series Kc6x 340 Autobahn Polizei (A)"),
  P("etkc", "nitrouspolice122009", "K-Series Nitrous Police"),
  P("etkc", "nitrouspolice1878407", "K-Series Nitrous police1"),
  P("etkc", "nitrouspolice394770", "K-Series Nitrous Police"),
  P("etkc", "nitrouspolice476348", "K-Series Nitrous Police"),
  P("etkc", "nitrouspolice756657", "K-Series Nitrous police"),
  P("etkc", "nitrouspolice885922", "K-Series Nitrous Police"),
  P("etkc", "ultimate police", "K-Series ultimate police"),
  P("fullsize", "bcpd", "Grand Marshal Belasco City Police Department (A)"),
  P("fullsize", "excop", "Grand Marshal Police Package (Retired) (A)"),
  P("fullsize", "interceptor", "Grand Marshal Police Interceptor (A)"),
  P("fullsize", "police", "Grand Marshal Police Package (A)"),
  P("fullsize", "unmarked", "Grand Marshal Police Package (Unmarked) (A)"),
  P("hopper", "carabinieri", "Hopper Carabinieri (M)"),
  P("hopper", "parkranger", "Hopper Park Ranger (M)"),
  P("hopper", "sheriff", "Hopper Sheriff (M)"),
  P("lansdale", "33_police_late_A", "Lansdale 3.3 S Police (A)"),
  P("legran", "detective", "LeGran Detective Special (Facelift) (M)"),
  P("legran", "police", "LeGran Police Package (A)"),
  P("md_series", "md_60_armored_police", "MD-Series MD60 Armored Police (M)"),
  P("midsize", "police", "Pessima Police (A)"),
  P("midsize", "unmarked", "Pessima Detective Special (A)"),
  P("midtruck", "4x4_police_petrol", "Stambecco 505-F Carabinieri (M)"),
  P("moonhawk", "detective", "Moonhawk 448 Detective Special (A)"),
  P("nine", "nine_police", "Nine Police (M)"),
  P("pickup", "d10_4wd_parkranger", "D-Series D10 Park Ranger (A)"),
  P("roamer", "POLICEA", "Roamer POLICEA"),
  P("roamer", "police", "Roamer Belasco City Police Department (A)"),
  P("roamer", "sheriff", "Roamer Sheriff (A)"),
  P("roamer", "unmarked", "Roamer LXT35 Police Package (Unmarked) (A)"),
  P("scintilla", "POLICE", "Scintilla POLICE"),
  P("scintilla", "gts_polizia", "Scintilla GTs Polizia (DCT)"),
  P("sunburst2", "gendarmerie", "Sunburst Gendarmerie (DCT)"),
  P("sunburst2", "interceptor", "Sunburst Police Interceptor (DCT)"),
  P("sunburst2", "police", "Sunburst Police Package (CVT)"),
  P("sunburst2", "polizia", "Sunburst Polizia (DCT)"),
  P("van", "police", "H-Series H25 Vanster Police Package (A)"),
  P("van", "police_passenger", "H-Series H15 Police Transport Van (A)"),
  P("vivace", "ardente_carabinieri", "FCV Ardente Carabinieri (M)"),
  P("vivace", "ardente_gendarmerie", "FCV Ardente Gendarmerie (DCT)"),
  P("vivace", "tograc_polizia", "FCV Tograc Polizia (M)"),
  P("vivace", "vivace_S_gendarmerie", "FCV Vivace S Gendarmerie (DCT)"),
  P("vivace", "vivace_polizia", "FCV Vivace Polizia (M)"),
  P("wendover", "interceptor", "Wendover Police Interceptor (A)"),
  { model_key = "pickup", key = "d15", Name = "D15", ["Config Type"] = "Factory" },
} }

local function police() return configs.findPoliceConfigs(configs.normalizeConfigList(INSTALL)) end

-- Every config of an install: the stock police list plus our own pog_* configs and the stock donors.
local function allConfigs(extra)
  local raw = { configs = {} }
  for _, e in ipairs(INSTALL.configs) do raw.configs[#raw.configs + 1] = e end
  for _, e in ipairs(extra or {}) do raw.configs[#raw.configs + 1] = e end
  return configs.normalizeConfigList(raw)
end
local OURS = {
  { model_key = "etk800", key = "pog_patrol", Name = "POG Police 844 Stage 1", ["Config Type"] = "Police" },
  { model_key = "bastion", key = "pog_sportgt", Name = "POG Police Sport GT", ["Config Type"] = "Police" },
  { model_key = "bastion", key = "pog_battlehawk", Name = "POG Police Battlehawk", ["Config Type"] = "Police" },
  { model_key = "etkc", key = "pog_kc8x", Name = "POG Police KC8x TTSport+", ["Config Type"] = "Police" },
}
local DONORS = {
  { model_key = "bastion", key = "sport_gt_A", Name = "Sport GT", ["Config Type"] = "Factory" },
  { model_key = "bastion", key = "battlehawk_A", Name = "Battlehawk", ["Config Type"] = "Factory" },
  { model_key = "etkc", key = "kc8x_ttsport_plus_DCT", Name = "KC8x", ["Config Type"] = "Factory" },
}

describe("tiered fleet", function()
  it("fills each tier with its own cars in order: no unmarked, no SUVs, no Sunburst", function()
    local fleet = configs.chooseTieredFleet(allConfigs(OURS), { patrol = 3, fast = 3, pursuit = 3 })
    expect(#fleet).toBe(9)
    local got = {}
    for i, e in ipairs(fleet) do got[i] = e.tier .. ":" .. e.model .. "/" .. e.config end
    expect(table.concat(got, " ")).toBe("patrol:bastion/police_v8_awd_A patrol:etk800/pog_patrol "
      .. "patrol:bastion/police_v8_awd_A fast:bastion/pog_sportgt fast:bastion/pog_sportgt "
      .. "fast:bastion/pog_sportgt pursuit:bastion/pog_battlehawk pursuit:etkc/pog_kc8x pursuit:bastion/pog_battlehawk")
    for _, e in ipairs(fleet) do
      expect(e.source).toBe("tiered")
      expect(e.config:find("unmarked") == nil and e.model ~= "roamer" and e.model ~= "sunburst2").toBe(true)
    end
  end)

  it("uses the stock fallback when our config is missing, and fills an empty tier with patrol cars", function()
    local fleet = configs.chooseTieredFleet(allConfigs(DONORS), { patrol = 2, fast = 1, pursuit = 2 })
    expect(fleet[2].config).toBe("844_police_A")
    expect(fleet[2].source).toBe("fallback")
    expect(fleet[3].config).toBe("sport_gt_A")
    expect(fleet[4].config).toBe("battlehawk_A")
    expect(fleet[5].config).toBe("kc8x_ttsport_plus_DCT")
    local bare = configs.chooseTieredFleet(allConfigs(), { patrol = 1, fast = 1, pursuit = 0 })
    expect(bare[2].tier).toBe("fast")
    expect(bare[2].source).toBe("patrolFill")
    expect(bare[2].model).toBe("bastion")
  end)

  it("returns nil when the install has none of the cars", function()
    local raw = { configs = { { model_key = "pickup", key = "d15", Name = "D15" } } }
    expect(configs.chooseTieredFleet(configs.normalizeConfigList(raw), { patrol = 2 })).toBeNil()
  end)

  it("splits the pool into tiers, always keeping a patrol car", function()
    local c = configs.tierCounts(9, 3, 3)
    expect(c.patrol .. "/" .. c.fast .. "/" .. c.pursuit).toBe("3/3/3")
    c = configs.tierCounts(4, 3, 3)
    expect(c.patrol .. "/" .. c.fast .. "/" .. c.pursuit).toBe("1/0/3")
    c = configs.tierCounts(0, 3, 3)
    expect(c.patrol .. "/" .. c.fast .. "/" .. c.pursuit).toBe("0/0/0")
  end)

  it("names the tiers a new unit may come from at each heat level, best first", function()
    expect(table.concat(configs.tiersFor(0), ",")).toBe("patrol")
    expect(table.concat(configs.tiersFor(2), ",")).toBe("patrol")
    expect(table.concat(configs.tiersFor(3), ",")).toBe("fast,patrol")
    expect(table.concat(configs.tiersFor(5), ",")).toBe("pursuit,fast,patrol")
  end)

  it("keeps the old behaviour in mode all, and the override wins", function()
    local all = configs.chooseFleet(police(), 3, "", 3)
    expect(all[1].model).toBe("fullsize")
    local o = configs.chooseFleet(police(), 2, "bolide/polizia", 3)
    expect(o[1].model).toBe("bolide")
    expect(o[1].source).toBe("override")
  end)
end)
