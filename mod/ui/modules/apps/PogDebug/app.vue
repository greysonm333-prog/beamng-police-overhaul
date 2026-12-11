<script>
// POG Debug: live readout of what the mod is doing (Greyson 2026-12-11 audit). Works whenever the app is open; the
// 3D markers (POG Control > Home) are separate. Polls pog_ui_devtools.debugRequest() twice a second, which answers
// with the "PogDevDebug" event (pog_lib/debug_digest): frame rate, Lua memory, cars, the perf recorder and its
// hints, the chase (state, stars, use of force, prediction, last state changes and radio calls), every police
// car (role, driver mode, tactic, distance, speed), PIT / race driver / box status, the helicopter, bullets, the
// pool, the costliest scheduler tasks, recent warnings and errors. Click a section title to fold it.
// Render function, no <template>, same pattern as the M0-proven PogDragyProbe app.
import { defineComponent, h, reactive, onMounted, onBeforeUnmount } from "vue"
import { useBridge } from "@/bridge"

const EVENT = "PogDevDebug"
const POLL_MS = 500
const STALE_AFTER_MS = 2000
const POLL = "if pog_ui_devtools then pog_ui_devtools.debugRequest() end"
const FOLDED_AT_START = { tasks: true, pool: true, race: true, contain: true }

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

function show(v) {
  return v === undefined || v === null ? "-" : String(v)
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
    "color:#e2e8f0;font-family:monospace;font-size:12px;border-radius:6px;overflow:auto;pointer-events:auto;" +
    "user-select:none;",
  title: "font-family:sans-serif;font-size:0.8em;font-weight:700;letter-spacing:0.08em;color:#94a3b8;" +
    "display:flex;justify-content:space-between;margin-bottom:0.3em;",
  head: "color:#7dd3fc;margin-top:0.5em;cursor:pointer;font-family:sans-serif;font-weight:700;font-size:0.9em;",
  row: "display:flex;justify-content:space-between;gap:0.6em;",
  btns: "display:flex;gap:0.3em;margin:0.3em 0;font-family:sans-serif;",
  btn: "padding:0.2em 0.6em;font-weight:700;color:#f1f5f9;border:none;border-radius:4px;cursor:pointer;" +
    "background:#334155;",
  big: "font-family:sans-serif;font-size:1.3em;font-weight:700;",
  dim: "color:#94a3b8;",
  ok: "color:#4ade80;",
  warn: "color:#fbbf24;",
  error: "color:#f87171;",
}

export default defineComponent({
  name: "PogDebug",
  setup() {
    const link = connect()
    const st = reactive({ data: null, at: 0, now: Date.now(), folded: Object.assign({}, FOLDED_AT_START), note: "" })

    function lua(code) {
      if (!link.engineLua) { st.note = "no engineLua function found"; return }
      try { link.engineLua(code) } catch (e) { st.note = "call failed: " + (e && e.message ? e.message : e) }
    }
    function tool(id) { lua("if pog_ui_devtools then pog_ui_devtools.run(" + JSON.stringify(id) + ") end"); lua(POLL) }
    function onData(raw) {
      const d = decode(raw)
      if (!d) return
      st.data = d
      st.at = Date.now()
    }

    let timer = null
    onMounted(() => {
      if (link.events) link.events.on(EVENT, onData)
      lua(POLL)
      timer = setInterval(() => { st.now = Date.now(); lua(POLL) }, POLL_MS)
    })
    onBeforeUnmount(() => {
      if (link.events && typeof link.events.off === "function") link.events.off(EVENT, onData)
      if (timer) clearInterval(timer)
    })

    function row(left, right, style) {
      return h("div", { style: S.row + (style || "") }, [h("span", left), h("span", right)])
    }
    // A foldable section: title (click to fold) and its lines, skipped when there is nothing to show.
    function section(out, id, label, lines) {
      if (!lines || !lines.length) return
      const folded = st.folded[id] === true
      out.push(h("div", { style: S.head, onClick: () => { st.folded[id] = !folded } },
        (folded ? "▸ " : "▾ ") + label))
      if (!folded) lines.forEach((l) => out.push(l))
    }
    function flatLines(pairs) {
      return list(pairs).map((p) => row(p.k, show(p.v)))
    }

    function perfLines(p) {
      if (!p) return []
      const fpsStyle = p.fps >= 50 ? S.ok : (p.fps >= 30 ? S.warn : S.error)
      const out = [
        h("div", { style: S.row }, [
          h("span", { style: S.big + fpsStyle }, fmt(p.fps, 0) + " fps"),
          h("span", { style: S.dim }, fmt(p.avgMs, 1) + " ms avg, " + fmt(p.worstMs, 1) + " worst"),
        ]),
        row("Lua memory", fmt(p.luaMB, 1) + " MB"),
        row("cars / traffic / police", show(p.vehicles) + " / " + show(p.traffic) + " / " + show(p.police)),
        row("perf recording", p.recording ? "on, " + p.samples + " samples" : "off", p.recording ? S.ok : S.dim),
      ]
      if (p.trend) {
        out.push(row("over " + fmt(p.trend.minutes, 1) + " min", fmt(p.trend.fpsStart, 0) + " -> " +
          fmt(p.trend.fpsNow, 0) + " fps, lua " + fmt(p.trend.luaMBPerMin, 1) + " MB/min"))
      }
      list(p.suspects).forEach((s) => out.push(h("div", { style: S.warn }, "! " + s)))
      out.push(h("div", { style: S.btns }, [
        h("button", { style: S.btn + (p.recording ? "background:#16a34a;" : ""), onClick: () => tool("reports.perf") },
          p.recording ? "Stop recording" : "Record perf"),
        h("button", { style: S.btn, onClick: () => tool("reports.mark") }, "Mark moment"),
      ]))
      return out
    }

    function chaseLines(c) {
      if (!c) return []
      const out = [
        row("state / stars", show(c.state) + " / " + show(c.level) + "  (" + show(c.points) + " pts)",
          c.level >= 4 ? S.error : (c.level >= 1 ? S.warn : "")),
        row("seen / picture", (c.seen ? "eyes on" : "no eyes") + " / " + show(c.picture) +
          (c.sightReason ? " (" + c.sightReason + ")" : "")),
        row("use of force", show(c.force) + (c.armed ? ", suspect armed" : "")),
        row("lead unit", show(c.callsign) + " " + show(c.driverMode)),
        row("intercept", show(c.intercept)),
      ]
      const tags = []
      if (c.solo) tags.push("one-on-one")
      if (c.held) tags.push("no cops (held)")
      if (c.silent) tags.push("silent approach")
      if (c.box) tags.push("box " + c.box)
      if (tags.length) out.push(h("div", { style: S.dim }, tags.join(" | ")))
      if (list(c.offenses).length) out.push(row("offenses", list(c.offenses).join(", ")))
      out.push(row("spawns / respawns / stragglers", show(c.spawns) + " / " + show(c.respawns) + " / " +
        show(c.stragglers)))
      out.push(row("wrecks / police shots", show(c.wrecks) + " / " + show(c.policeShots)))
      if (c.lastAbort) out.push(row("last driver abort", show(c.lastAbort), S.warn))
      if (c.lastSpawnError) out.push(row("last spawn error", show(c.lastSpawnError), S.warn))
      list(c.history).forEach((x) => out.push(h("div", { style: S.dim }, "  " + x)))
      list(c.radio).forEach((x) => out.push(h("div", { style: S.dim }, "  ☎ " + x)))
      return out
    }

    function unitLines(units) {
      return list(units).map((u) => row(
        (u.lead ? "* " : "  ") + show(u.callsign) + " " + show(u.role),
        show(u.mode) + (u.tactic ? "/" + u.tactic : "") + "  " + (u.dist !== undefined ? u.dist + " m " : "") +
          (u.mph !== undefined ? u.mph + " mph" : "")))
    }

    function weaponLines(w) {
      if (!w) return []
      const out = [
        row("in flight / waiting", show(w.inFlight) + " / " + show(w.pending)),
        row("shots / car hits", show(w.shots) + " / " + show(w.hits)),
        row("wall holes / debris / cars", show(w.holes) + " / " + show(w.debris) + " / " + show(w.cars)),
        row("step / draw", fmt(w.stepMs, 3) + " / " + fmt(w.drawMs, 3) + " ms"),
      ]
      if (w.errors) out.push(row("car errors", show(w.errors), S.error))
      if (w.lastError) out.push(h("div", { style: S.error }, show(w.lastError)))
      return out
    }

    function poolLines(p) {
      if (!p) return []
      const c = p.counts || {}
      return [row("parked / active / failed", (c.parked || 0) + " / " + (c.active || 0) + " / " + (c.failed || 0) +
        " of " + show(p.wanted)), p.building ? row("building", "yes") : null].filter(Boolean)
    }

    return () => {
      const d = st.data
      const stale = d && st.now - st.at > STALE_AFTER_MS
      const out = [h("div", { style: S.title }, [
        h("span", "POG DEBUG" + (d && d.level ? "  " + d.level : "")),
        h("span", !d ? "waiting" : (stale ? "stale" : (d.running ? "live" : "mod off"))),
      ])]
      if (st.note) out.push(h("div", { style: S.error }, st.note))
      if (!d) {
        out.push(h("div", { style: S.dim }, "Waiting for the mod..."))
        return h("div", { style: S.root }, out)
      }
      list(d.failures && Object.keys(d.failures).map((k) => k + ": " + d.failures[k])).forEach((f) =>
        out.push(h("div", { style: S.error }, f)))
      section(out, "perf", "performance", perfLines(d.perf))
      section(out, "framePerf", "chase frame window (15 s)", flatLines(d.framePerf))
      section(out, "chase", "chase", chaseLines(d.chase))
      section(out, "units", "police cars", unitLines(d.units))
      section(out, "pit", "PIT", flatLines(d.pit))
      section(out, "race", "race driver", flatLines(d.race))
      section(out, "contain", "box / contain", flatLines(d.contain))
      section(out, "heli", "helicopter", flatLines(d.heli))
      section(out, "weapons", "bullets", weaponLines(d.weapons))
      section(out, "pool", "pool", poolLines(d.pool))
      section(out, "tasks", "costliest tasks (avg / max ms)", list(d.tasks).map((t) => row(t.name,
        fmt(t.avgMs, 3) + " / " + fmt(t.maxMs, 2) + (t.overBudget ? " !" + t.overBudget : ""),
        t.errors ? S.error : (t.overBudget ? S.warn : ""))))
      section(out, "log", "recent warnings", list(d.log).map((e) => h("div", {
        style: e.level === "error" ? S.error : S.warn }, "[" + e.tag + "] " + e.message)))
      section(out, "marks", "marks in beamng.log", list(d.marks).map((m) => row("MARK " + m.n, fmt(m.t, 0) + " s")))
      if (!d.running) out.push(h("div", { style: S.dim }, "The mod is switched off (POG Control)."))
      return h("div", { style: S.root }, out)
    }
  },
})
</script>
