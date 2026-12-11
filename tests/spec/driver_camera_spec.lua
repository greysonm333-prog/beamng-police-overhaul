-- pog_lib/driver_camera: the driver's head node of a car, from its jbeam camera data.
-- 0.40.6 moves "camerasInternal" to cameras.onboard and adds cameras.driver / cameras.occupant
-- (lua/common/jbeam/sections/camera.lua upgradeCamera, processOnboard, processOccupantCameras), so the old
-- v.data.camerasInternal lookup found nothing on any car and the gun guessed the head from the car's box.
local DC = require("pog_lib/driver_camera")

describe("driver_camera.find", function()
  it("uses cameras.driver, the game's own driver seat entry", function()
    local data = { cameras = { driver = { seatId = "driver", camNodeID = 812, seatSide = "left" },
      onboard = { { name = "hood", camNodeID = 5 } } } }
    local c = DC.find(data)
    expect(c.cid).toBe(812)
    expect(c.source).toBe("cameras.driver")
  end)

  it("takes the occupant seat the driver sits in when there is no driver entry", function()
    local data = { cameras = { occupant = {
      FR = { camNodeID = 30, defaultPermissionMode = "passenger" },
      FL = { camNodeID = 20, defaultPermissionMode = "driver" } } } }
    local c = DC.find(data)
    expect(c.cid).toBe(20)
    expect(c.source).toBe("cameras.occupant.FL")
  end)

  it("takes the onboard camera named driver, never a hood or passenger camera", function()
    local data = { cameras = { onboard = {
      { name = "passenger", camNodeID = 3 }, { name = "hood", camNodeID = 4 }, { name = "driver", camNodeID = 9 } } } }
    expect(DC.find(data).cid).toBe(9)
    expect(DC.find(data).source).toBe("cameras.onboard.driver")
  end)

  it("still reads the old camerasInternal layout (older game versions, mod cars)", function()
    local c = DC.find({ camerasInternal = { dash = { camNodeID = 77 } } })
    expect(c.cid).toBe(77)
    expect(c.source).toBe("camerasInternal")
  end)

  it("finds nothing on a car without cameras", function()
    expect(DC.find({})).toBe(nil)
    expect(DC.find(nil)).toBe(nil)
    expect(DC.find({ cameras = { driver = { seatId = "driver" } } })).toBe(nil) -- no node
  end)
end)
