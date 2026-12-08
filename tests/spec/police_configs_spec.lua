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

local function count(fleet, pred)
  local n = 0
  for _, e in ipairs(fleet) do if pred(e) then n = n + 1 end end
  return n
end

describe("pursuit fleet", function()
  it("picks Bastion V8 sedans first and Roamer SUVs, no foreign or slow cars", function()
    local fleet = configs.chooseFleet(police(), 6, "", 3, "pursuit", 0.34)
    expect(#fleet).toBe(6)
    expect(fleet[1].model).toBe("bastion")
    expect(fleet[1].config).toBe("police_v8_awd_A")
    expect(count(fleet, function(e) return e.role == "suv" end)).toBe(2)
    expect(count(fleet, function(e) return e.model == "roamer" end)).toBe(2)
    expect(count(fleet, function(e) return e.model == "autobello" or e.config:find("carabinieri") end)).toBe(0)
    local models = {}
    for _, e in ipairs(fleet) do models[e.model] = true end
    local n = 0
    for _ in pairs(models) do n = n + 1 end
    expect(n <= 3).toBe(true)
  end)

  it("keeps the old behaviour in mode all, and the override wins over both", function()
    local all = configs.chooseFleet(police(), 3, "", 3, "all")
    expect(all[1].model).toBe("fullsize")
    local o = configs.chooseFleet(police(), 2, "bolide/polizia", 3, "pursuit")
    expect(o[1].model).toBe("bolide")
    expect(o[1].source).toBe("override")
  end)

  it("falls back to the fastest police configs by the game's numbers when the curated cars are missing", function()
    local raw = { configs = {
      { model_key = "a", key = "police", Name = "A Police", ["Config Type"] = "Police", ["0-60 mph"] = 7.5 },
      { model_key = "b", key = "police", Name = "B Police", ["Config Type"] = "Police",
        aggregates = { ["0-60 mph"] = { min = 4.0, max = 4.4 }, ["Top Speed"] = { min = 70, max = 70 } } },
      { model_key = "c", key = "police", Name = "C Police", ["Config Type"] = "Police", ["0-60 mph"] = 11 },
      { model_key = "d", key = "carabinieri", Name = "D", ["Config Type"] = "Police", ["0-60 mph"] = 3 },
    } }
    local list = configs.findPoliceConfigs(configs.normalizeConfigList(raw))
    local fleet = configs.chooseFleet(list, 4, "", 3, "pursuit")
    expect(fleet[1].model).toBe("b")
    expect(fleet[1].source).toBe("fastest")
    expect(count(fleet, function(e) return e.model == "c" or e.model == "d" end)).toBe(0)
  end)

  it("drops a curated car that the install reports as slow", function()
    local raw = { configs = {
      { model_key = "bastion", key = "police_v8_awd_A", Name = "Bastion", ["Config Type"] = "Police",
        ["0-60 mph"] = 9 },
      P("sunburst2", "interceptor", "Sunburst"),
    } }
    local list = configs.findPoliceConfigs(configs.normalizeConfigList(raw))
    local fleet = configs.chooseFleet(list, 2, "", 3, "pursuit")
    expect(fleet[1].model).toBe("sunburst2")
    expect(fleet[2].model).toBe("sunburst2")
  end)

  it("scores performance: quicker 0-60 and higher top speed score higher, no data gives nil", function()
    expect(configs.perfScore({ zeroTo60 = 4 }) > configs.perfScore({ zeroTo60 = 6 })).toBe(true)
    expect(configs.perfScore({})).toBe(nil)
  end)
end)
