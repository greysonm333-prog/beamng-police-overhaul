-- Beadlock drag wheels: the vanilla Alder "Dragger" rear wheels (wheel_09a, 5 lug) with a POG beadlock ring
-- bolted over the outer tyre bead. Data only; tools/make_pog_parts.lua writes them to
-- mod/vehicles/common/pog/pog_wheels.jbeam, and tests/spec/beadlock_wheels_spec.lua checks the committed file.
--
-- Each part copies its vanilla twin from vehicles/common/wheels/wheels_5lug/wheels_R_5.jbeam (0.40.6, read from
-- common.zip on Greyson's PC): the same hub nodes, beam, pressureWheels hub and tyre slot, so it behaves like the
-- vanilla wheel and takes the same tyres. Differences: the ring flexbody, the name, a value of 0 (POG items are
-- free) and BEADLOCK_KG more weight on each hub node (a real ring with its bolts weighs about 2 kg).
-- The parts use slotType wheel_R_5, so they show in the Rear Wheels list of every car with 5-lug rear wheels.

local kit = dofile("mod/lua/ge/extensions/pog/parts/kit.lua")

local M = {}

M.OUT = "mod/vehicles/common/pog/pog_wheels.jbeam"
M.RING_MESH = "pog_beadlock_ring"
M.SLOT_TYPE = "wheel_R_5"
M.BEADLOCK_KG = 1.0 -- extra kg per hub node (two hub nodes per wheel)

-- Outer rim lip of each vanilla mesh along its +X axis (the outer face), metres from the wheel centre.
-- Measured from generic_wheels.dae (the node matrices scale the raw vertices by 0.01).
M.LIP_X = {
  wheel_09a_15x10 = 0.1375,
  wheel_09a_15x14 = 0.1889,
}

-- One entry per vanilla Dragger rear size that comes with a drag tyre. Numbers are vanilla's.
M.WHEELS = {
  {
    size = "15x10", vanilla = "wheel_09a_15x10_R", mesh = "wheel_09a_15x10", posX = 0.53, scale = { 1, 1, 1 },
    tireSlot = "tire_R_15x10", tire = "tire_R_28_10_15_drag",
    hubInnerX = 0.33, hubOuterX = 0.60, nodeWeight = 6.0, beamStrength = 514600,
    wheelOffset = -0.068, hubWidth = 0.275, numRays = 16,
    tread = 1301000, periphery = 1651000, side = 1651000, hubNodeWeight = 0.55,
  },
  {
    size = "15x12", vanilla = "wheel_09a_15x12_R", mesh = "wheel_09a_15x14", posX = 0.51,
    scale = { 0.86, 0.983, 0.983 },
    tireSlot = "tire_R_15x12_alt", tire = "tire_R_29_12_15_drag",
    hubInnerX = 0.33, hubOuterX = 0.60, nodeWeight = 6.0, beamStrength = 514600,
    wheelOffset = -0.045, hubWidth = 0.33, numRays = 20,
    tread = 1201000, periphery = 1501000, side = 1701000, hubNodeWeight = 0.58,
  },
  {
    size = "15x14", vanilla = "wheel_09a_15x14_R", mesh = "wheel_09a_15x14", posX = 0.55, scale = { 1, 1, 1 },
    tireSlot = "tire_R_15x14", tire = "tire_R_31_14_15_drag",
    hubInnerX = 0.35, hubOuterX = 0.62, nodeWeight = 6.0, beamStrength = 514600,
    wheelOffset = -0.065, hubWidth = 0.375, numRays = 20,
    tread = 1301000, periphery = 1601000, side = 1801000, hubNodeWeight = 0.65,
  },
}

local function round(v, step)
  return math.floor(v / step + 0.5) * step
end

function M.partName(w)
  return "pog_beadlock_09a_" .. w.size .. "_R"
end

function M.label(w)
  return "POG Beadlock Dragger Rear Wheels " .. w.size
end

-- Where the ring's back face sits: the wheel's flexbody x plus the rim lip (scaled like the wheel), in mm steps.
function M.ringX(w)
  return round(w.posX + M.LIP_X[w.mesh] * w.scale[1], 0.0001)
end

local function flex(mesh, side, x, scale)
  local right = side == "R"
  return { mesh, { "wheel_R" .. side, "wheelhub_R" .. side }, {}, {
    pos = { x = right and -x or x, y = 0, z = 0 },
    rot = { x = 0, y = 0, z = right and 180 or 0 },
    scale = { x = scale[1], y = scale[2], z = scale[3] },
  } }
end

-- The jbeam sections of one wheel part, in vanilla's row order.
function M.part(w)
  local ringScale = { 1, w.scale[2], w.scale[3] }
  return {
    information = { authors = kit.AUTHORS, name = M.label(w), value = 0 },
    slotType = M.SLOT_TYPE,
    slots = {
      { "type", "default", "description" },
      { w.tireSlot, w.tire, "Rear Tires" },
    },
    flexbodies = {
      { "mesh", "[group]:", "nonFlexMaterials" },
      flex(w.mesh, "R", w.posX, w.scale),
      flex(w.mesh, "L", w.posX, w.scale),
      flex(M.RING_MESH, "R", M.ringX(w), ringScale),
      flex(M.RING_MESH, "L", M.ringX(w), ringScale),
    },
    nodes = {
      { "id", "posX", "posY", "posZ" },
      { frictionCoef = 0.5 },
      { nodeMaterial = "|NM_METAL" },
      { chemEnergy = 200, burnRate = 0.5, flashPoint = 300, smokePoint = 200, selfIgnition = 0, specHeat = 1 },
      { selfCollision = true },
      { collision = true },
      { nodeWeight = w.nodeWeight + M.BEADLOCK_KG },
      { group = "wheelhub_RR" },
      { "rw1r", -w.hubInnerX, 0, 0, { staticCollision = false } },
      { group = "wheelhub_RL" },
      { "rw1l", w.hubInnerX, 0, 0, { staticCollision = false } },
      { group = "wheelhub_RR" },
      { "rw1rr", -w.hubOuterX, 0, 0, { staticCollision = false } },
      { group = "wheelhub_RL" },
      { "rw1ll", w.hubOuterX, 0, 0, { staticCollision = false } },
      { chemEnergy = false, burnRate = false, flashPoint = false, smokePoint = false, selfIgnition = false,
        specHeat = false },
      { group = "" },
    },
    beams = {
      { "id1:", "id2:" },
      { beamPrecompression = 1, beamType = "|NORMAL", beamLongBound = 1.0, beamShortBound = 1.0 },
      { breakGroupType = 0 },
      { beamSpring = 1501000, beamDamp = 25 },
      { beamDeform = 78500, beamStrength = w.beamStrength },
      { "rw1r", "rw1rr" },
      { "rw1l", "rw1ll" },
      { breakGroup = "" },
      { beamPrecompression = 1, beamType = "|NORMAL", beamLongBound = 1.0, beamShortBound = 1.0 },
    },
    pressureWheels = {
      { "name", "hubGroup", "group", "node1:", "node2:", "nodeS", "nodeArm:", "wheelDir" },
      { disableMeshBreaking = false, disableHubMeshBreaking = false, enableHubcaps = false, hasTire = false },
      { hubRadius = 0.205 },
      { wheelOffset = w.wheelOffset },
      { hubWidth = w.hubWidth },
      { numRays = w.numRays },
      { hubTreadBeamSpring = w.tread, hubTreadBeamDamp = 10 },
      { hubPeripheryBeamSpring = w.periphery, hubPeripheryBeamDamp = 10 },
      { hubSideBeamSpring = w.side, hubSideBeamDamp = 10 },
      { hubNodeWeight = w.hubNodeWeight },
      { hubNodeMaterial = "|NM_METAL" },
      { hubFrictionCoef = 0.5 },
      { hubBeamDeform = 68600, hubBeamStrength = 86000 },
    },
  }
end

local SECTION_ORDER = { "information", "slotType", "slots", "flexbodies", "nodes", "beams", "pressureWheels" }

-- Strict JSON jbeam text for all parts (row arrays one per line, fixed section order).
function M.jbeamText(wheels)
  local entries = {}
  for _, w in ipairs(wheels or M.WHEELS) do
    local part, body = M.part(w), {}
    for _, name in ipairs(SECTION_ORDER) do
      local value = part[name]
      if type(value) == "table" and #value > 0 then
        local rows = {}
        for i, row in ipairs(value) do rows[i] = "      " .. kit.encode(row) end
        body[#body + 1] = "    " .. kit.encode(name) .. ": [\n" .. table.concat(rows, ",\n") .. "\n    ]"
      else
        body[#body + 1] = "    " .. kit.encode(name) .. ": " .. kit.encode(value)
      end
    end
    entries[#entries + 1] = "  " .. kit.encode(M.partName(w)) .. ": {\n" .. table.concat(body, ",\n") .. "\n  }"
  end
  return "{\n" .. table.concat(entries, ",\n") .. "\n}\n"
end

return M
