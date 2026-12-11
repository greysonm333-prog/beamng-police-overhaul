<script>
// POG Weapons: test bench for the bullet system (pog_weapons_main).
// Shows the "PogWeapons" event pushed 4 times a second and calls back with
// pog_weapons_main.uiAction(action, arg) through engineLua.
// Tabs: Fire (weapon + test fire), Tune (every weapons.* setting), Hits (last hits with
// per-surface detail and effects), Perf (costs, counters, errors).
// Render function, no <template>, same pattern as the M0-proven PogDragyProbe app.
import { defineComponent, h, reactive, onMounted, onBeforeUnmount } from "vue"
import { useBridge } from "@/bridge"

const EVENT = "PogWeapons"
const STALE_AFTER_MS = 2000
const TABS = ["fire", "tune", "hits", "perf"]

function decode(data) {
  if (typeof data === "string") {
    try { return JSON.parse(data) } catch (e) { return null }
  }
  return data && typeof data === "object" ? data : null
}

function list(value) {
  if (Array.isArray(value)) return value
  if (value && typeof value === "object") return Object.keys(value).map((k) => value[k])
  return []
}

function fmt(value, digits) {
  const n = Number(value)
  return Number.isFinite(n) ? n.toFixed(digits) : "-"
}

// JS value -> Lua literal (numbers, booleans, plain strings).
function lit(v) {
  if (typeof v === "number") return Number.isFinite(v) ? String(v) : "0"
  if (typeof v === "boolean") return v ? "true" : "false"
  if (v === null || v === undefined) return "nil"
  return JSON.stringify(String(v))
}

function connect() {
  const out = { events: null, engineLua: null }
  try {
    const bridge = useBridge()
    if (bridge && bridge.events && typeof bridge.events.on === "function") out.events = bridge.events
    if (bridge && bridge.api && typeof bridge.api.engineLua === "function") {
      out.engineLua = bridge.api.engineLua.bind(bridge.api)
    }
  } catch (e) { /* fall through to window.bngApi */ }
  if (!out.engineLua && window.bngApi && typeof window.bngApi.engineLua === "function") {
    out.engineLua = window.bngApi.engineLua.bind(window.bngApi)
  }
  return out
}

const S = {
  root: "box-sizing:border-box;width:100%;height:100%;padding:0.6em 0.8em;background:rgba(10,14,22,0.9);" +
    "color:#e2e8f0;font-family:sans-serif;font-size:12px;border-radius:6px;overflow:auto;" +
    "pointer-events:auto;user-select:none;",
  title: "font-size:0.8em;font-weight:700;letter-spacing:0.08em;color:#94a3b8;display:flex;" +
    "justify-content:space-between;margin-bottom:0.4em;",
  tabs: "display:flex;gap:0.3em;margin-bottom:0.5em;",
  tab: "flex:1;padding:0.25em;border:none;border-radius:4px;cursor:pointer;font-weight:700;color:#f1f5f9;",
  head: "color:#7dd3fc;margin-top:0.6em;font-weight:700;",
  row: "display:flex;justify-content:space-between;align-items:center;gap:0.6em;margin:0.2em 0;",
  mono: "font-family:monospace;",
  btn: "padding:0.3em 0.6em;margin:0.15em;font-weight:700;color:#f1f5f9;border:none;border-radius:4px;" +
    "cursor:pointer;background:#334155;",
  hot: "background:#b91c1c;",
  on: "background:#15803d;",
  small: "font-size:0.85em;color:#94a3b8;",
  warn: "color:#fbbf24;",
  error: "color:#f87171;",
  input: "width:6em;background:#0f172a;color:#e2e8f0;border:1px solid #334155;border-radius:3px;padding:0.1em;",
}

export default defineComponent({
  name: "PogWeapons",
  setup() {
    const link = connect()
    const st = reactive({ data: null, at: 0, now: Date.now(), tab: "fire", note: "" })

    function lua(code) {
      if (!link.engineLua) { st.note = "no engineLua function found"; return }
      try { link.engineLua(code) } catch (e) { st.note = "call failed: " + (e && e.message ? e.message : e) }
    }
    function action(name, arg) {
      lua("if pog_weapons_main then pog_weapons_main.uiAction(" + lit(name) + (arg === undefined ? "" : "," + arg) +
        ") end")
    }
    function set(key, value) { action("set", "{key=" + lit(key) + ",value=" + lit(value) + "}") }

    function onData(raw) {
      const d = decode(raw)
      if (!d) return
      st.data = d
      st.at = Date.now()
    }

    let timer = null
    onMounted(() => {
      if (link.events) link.events.on(EVENT, onData)
      timer = setInterval(() => { st.now = Date.now() }, 500)
    })
    onBeforeUnmount(() => {
      if (link.events && typeof link.events.off === "function") link.events.off(EVENT, onData)
      if (timer) clearInterval(timer)
    })

    function row(left, right, style) {
      return h("div", { style: S.row + (style || "") }, [h("span", left), h("span", { style: S.mono }, right)])
    }
    function button(label, onClick, extra) {
      return h("button", { style: S.btn + (extra || ""), onClick }, label)
    }

    function isSquad(s) { return String(s.key).indexOf("weapons.squad") === 0 }

    // One setting with its control: on/off button, enum button that cycles, or a number box.
    function settingRow(s, label) {
      let control
      if (s.type === "boolean") {
        control = button(s.value ? "on" : "off", () => set(s.key, !s.value), s.value ? S.on : "")
      } else if (s.type === "enum") {
        const vals = list(s.values)
        const next = vals[(vals.indexOf(s.value) + 1) % vals.length]
        control = button(String(s.value), () => set(s.key, next))
      } else {
        control = h("input", { type: "number", style: S.input, value: s.value, min: s.min, max: s.max,
          step: s.type === "integer" ? 1 : "any",
          onChange: (e) => set(s.key, Number(e.target.value)) })
      }
      return h("div", { style: S.row, title: s.description || "" }, [h("span", label), control])
    }

    // Firing squad: side, gun, rounds, rate, spread, distance, shooters (weapons.squad* settings) + fire / stop.
    const SQUAD_LABELS = {
      "weapons.squadSide": "side", "weapons.squadWeapon": "gun", "weapons.squadRounds": "rounds",
      "weapons.squadRate": "rate (rounds/min, 0 = gun's)", "weapons.squadSpreadDeg": "spread (deg)",
      "weapons.squadDistanceM": "distance (m)", "weapons.squadShooters": "shooters",
    }
    function squadSection(d) {
      const out = [h("div", { style: S.head }, "firing squad (at my car)")]
      const byKey = {}
      list(d.settings).filter(isSquad).forEach((s) => { byKey[s.key] = s })
      Object.keys(SQUAD_LABELS).forEach((k) => { if (byKey[k]) out.push(settingRow(byKey[k], SQUAD_LABELS[k])) })
      out.push(h("div", [
        button("Fire squad", () => action("firingSquad"), S.hot),
        button("Stop squad", () => action("stopSquad")),
      ]))
      return out
    }

    function fireTab(d) {
      const out = []
      out.push(h("div", { style: S.head }, "weapon"))
      list(d.weapons).forEach((w) => {
        const sel = w.id === d.weapon
        out.push(h("div", { style: S.row + "cursor:pointer;" + (sel ? "color:#fde047;" : ""),
          onClick: () => set("weapons.weapon", w.id) }, [
          h("span", (sel ? "> " : "") + w.label),
          h("span", { style: S.mono }, fmt(w.speed, 0) + " m/s " + fmt(w.energy, 0) + " J" +
            (w.pellets > 1 ? " x" + w.pellets : "") + (w.auto ? " auto" : "")),
        ]))
      })
      out.push(h("div", { style: S.head }, "test fire"))
      out.push(h("div", [
        button("Fire (camera)", () => action("fireCamera"), S.hot),
        button("Burst x5", () => action("burstCamera", "5"), S.hot),
        button("Fire at mouse", () => action("fireMouse"), S.hot),
      ]))
      out.push(h("div", [
        button("I shoot nearest car 2 s", () => action("shootNearest", "2")),
        button("Nearest car shoots me 2 s", () => action("nearestShootsMe", "2")),
        button("Stop", () => action("stopTurrets")),
      ]))
      out.push(h("div", [
        button("Police volley at my car (10 rifle rounds)", () => action("policeTest", "10"), S.hot),
      ]))
      squadSection(d).forEach((x) => out.push(x))
      out.push(h("div", [
        button("Clear holes", () => action("clearHoles")),
        button("Debug view " + (setting(d, "weapons.debug") ? "on" : "off"), () => action("toggleDebug"),
          setting(d, "weapons.debug") ? S.on : ""),
        button("Inspect my car", () => action("describe")),
      ]))
      out.push(h("div", { style: S.small }, "Key bindings: Options > Controls > Gameplay > \"POG: fire test weapon\"."))
      list(d.cars).forEach((c) => {
        out.push(h("div", { style: S.head }, "car " + c.vehId + " hit model"))
        if (c.loadError) out.push(h("div", { style: S.error }, c.loadError))
        const counts = c.counts || {}
        out.push(row("triangles", String(c.tris || 0) + "  (" + Object.keys(counts).map((k) => k + " " + counts[k])
          .join(", ") + ")"))
        out.push(row("components", list(c.components).map((x) => x.kind + (x.group ? ":" + x.group : "")).join(", ")))
        out.push(row("build time", fmt(c.modelMs, 2) + " ms"))
        list(c.leaks).forEach((l) => out.push(row("leaking tyre " + (l.name || l.wheelId), "tau " + fmt(l.tau, 1) + " s")))
      })
      return out
    }

    function setting(d, key) {
      const s = list(d.settings).find((x) => x.key === key)
      return s ? s.value : undefined
    }

    function tuneTab(d) {
      const out = []
      // the firing squad settings live on the Fire tab, next to its button
      list(d.settings).filter((s) => !isSquad(s)).forEach((s) => {
        out.push(settingRow(s, s.key.replace("weapons.", "")))
        if (s.description) out.push(h("div", { style: S.small }, s.description))
      })
      return out
    }

    function hitsTab(d) {
      const out = []
      const hits = list(d.hits)
      if (!hits.length) out.push(h("div", { style: S.small }, "No hits yet."))
      hits.forEach((x) => {
        const head = (x.kind === "vehicle" ? "car " + x.vehId : x.material) + "  " + x.weapon + "  " + (x.result || "") +
          "  " + fmt(x.age, 1) + " s ago" + (x.ms ? "  vm " + fmt(x.ms, 2) + " ms" : "")
        out.push(h("div", { style: S.head + "font-weight:400;" }, head))
        if (x.detail) out.push(h("div", { style: S.mono }, x.detail))
        if (x.effects) out.push(h("div", { style: S.warn }, x.effects))
      })
      return out
    }

    function perfTab(d) {
      const s = d.stats || {}
      const holes = d.holes || {}
      const out = []
      out.push(row("in flight / waiting on cars", (d.inFlight || 0) + " / " + (d.pending || 0)))
      out.push(row("last shot spread", d.spreadDeg != null ? d.spreadDeg.toFixed(2) + " deg" : "-"))
      out.push(row("sounds played / failed / near misses", (s.sounds || 0) + " / " + (s.soundFailures || 0) + " / " +
        (s.nearMisses || 0)))
      out.push(row("step avg / max", fmt(s.stepMs, 3) + " / " + fmt(s.stepMaxMs, 2) + " ms"))
      out.push(row("draw avg / max", fmt(s.drawMs, 3) + " / " + fmt(s.drawMaxMs, 2) + " ms"))
      out.push(row("draw holes / debug", fmt(s.drawHolesMs, 3) + " / " + fmt(s.drawDebugMs, 3) + " ms"))
      out.push(row("draw tracers / sparks / debris", fmt(s.drawTracersMs, 3) + " / " + fmt(s.drawSparksMs, 3) + " / " +
        fmt(s.drawDebrisMs, 3) + " ms"))
      out.push(row("effect triangles left out (frame limit)", String(s.fxTrisSkipped || 0)))
      out.push(row("reports saved", String(s.reportsSaved || 0)))
      out.push(row("car trace last / max", fmt(s.vmMs, 3) + " / " + fmt(s.vmMaxMs, 2) + " ms"))
      out.push(row("car model build (max)", fmt(s.modelMs, 2) + " ms"))
      out.push(row("car reply wait (max)", fmt(s.replyMaxS * 1000, 0) + " ms"))
      out.push(h("div", { style: S.head }, "counters"))
      out.push(row("shots / rounds", (s.shots || 0) + " / " + (s.rounds || 0)))
      out.push(row("car hits / world hits", (s.vehicleHits || 0) + " / " + (s.worldHits || 0)))
      out.push(row("penetrations / ricochets / stops", (s.penetrations || 0) + " / " + (s.ricochets || 0) + " / " +
        (s.stops || 0)))
      out.push(row("expired / dropped / timeouts", (s.expired || 0) + " / " + (s.dropped || 0) + " / " +
        (s.timeouts || 0)))
      out.push(row("wall/road holes kept / drawn", (holes.worldHoles || 0) + " / " + (s.holesDrawn || 0)))
      out.push(row("particle fx shown / created / busy / failed", (s.fxSpawned || 0) + " / " + (s.fxCreated || 0) +
        " / " + (s.fxSkipped || 0) + " / " + (s.fxFailures || 0) + (d.fxDisabled ? " (disabled)" : "")))
      if (s.decalFailures) out.push(row("decal failures", String(s.decalFailures), S.error))
      if (s.vehicleErrors) out.push(row("car errors", String(s.vehicleErrors), S.error))
      if (s.lastVehicleError) out.push(h("div", { style: S.error }, "car: " + s.lastVehicleError))
      if (s.lastFxError) out.push(h("div", { style: S.error }, "fx: " + s.lastFxError))
      out.push(h("div", [button("Reset counters", () => action("clearStats")),
          button("Save report", () => action("saveReport"))]))
      return out
    }

    return () => {
      const d = st.data
      const stale = d && st.now - st.at > STALE_AFTER_MS
      const out = [h("div", { style: S.title }, [
        h("span", "POG WEAPONS"),
        h("span", !d ? "waiting" : (d.running === false ? "off" : (stale ? "stale" : "live"))),
      ])]
      out.push(h("div", { style: S.tabs }, TABS.map((t) => h("button", {
        style: S.tab + (st.tab === t ? "background:#2563eb;" : "background:#1e293b;"),
        onClick: () => { st.tab = t },
      }, t))))
      if (st.note) out.push(h("div", { style: S.error }, st.note))
      if (!d || d.running === false) {
        out.push(h("div", { style: S.small }, "The bullet system is not running (is the mod on?)."))
        return h("div", { style: S.root }, out)
      }
      const body = st.tab === "fire" ? fireTab(d) : st.tab === "tune" ? tuneTab(d) : st.tab === "hits" ? hitsTab(d)
        : perfTab(d)
      return h("div", { style: S.root }, out.concat(body))
    }
  },
})
</script>
