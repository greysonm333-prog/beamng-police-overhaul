<script>
// POG Debug: shows the "PogDebug" event pushed twice a second by pog_debug_overlay
// while the debug overlay is on (control panel or pog_core_main.setDebugOverlay(true)).
// Render function, no <template>, same pattern as the M0-proven PogDragyProbe app.
import { defineComponent, h, reactive, onMounted, onBeforeUnmount } from "vue"
import { useBridge } from "@/bridge"

const EVENT = "PogDebug"
const STALE_AFTER_MS = 2000

function decode(data) {
  if (typeof data === "string") {
    try { return JSON.parse(data) } catch (e) { return null }
  }
  return data && typeof data === "object" ? data : null
}

function fmt(value, digits) {
  const n = Number(value)
  return Number.isFinite(n) ? n.toFixed(digits) : "-"
}

function list(value) {
  if (Array.isArray(value)) return value
  if (value && typeof value === "object") return Object.keys(value).map((k) => value[k])
  return []
}

const S = {
  root: "box-sizing:border-box;width:100%;height:100%;padding:0.6em 0.8em;background:rgba(10,14,22,0.88);" +
    "color:#e2e8f0;font-family:monospace;font-size:12px;border-radius:6px;overflow:auto;pointer-events:auto;",
  title: "font-family:sans-serif;font-size:0.8em;font-weight:700;letter-spacing:0.08em;color:#94a3b8;" +
    "display:flex;justify-content:space-between;margin-bottom:0.4em;",
  head: "color:#7dd3fc;margin-top:0.5em;",
  row: "display:flex;justify-content:space-between;gap:0.6em;",
  warn: "color:#fbbf24;",
  error: "color:#f87171;",
}

export default defineComponent({
  name: "PogDebug",
  setup() {
    const st = reactive({ data: null, off: true, at: 0, now: Date.now() })
    let events = null
    try {
      const bridge = useBridge()
      if (bridge && bridge.events && typeof bridge.events.on === "function") events = bridge.events
    } catch (e) { events = null }

    function onData(raw) {
      const d = decode(raw)
      if (!d) return
      st.off = d.off === true
      st.data = st.off ? null : d
      st.at = Date.now()
    }

    let timer = null
    onMounted(() => {
      if (events) events.on(EVENT, onData)
      timer = setInterval(() => { st.now = Date.now() }, 500)
    })
    onBeforeUnmount(() => {
      if (events && typeof events.off === "function") events.off(EVENT, onData)
      if (timer) clearInterval(timer)
    })

    function row(left, right, style) {
      return h("div", { style: S.row + (style || "") }, [h("span", left), h("span", right)])
    }

    return () => {
      const d = st.data || {}
      const stale = st.data && st.now - st.at > STALE_AFTER_MS
      const out = [h("div", { style: S.title }, [
        h("span", "POG DEBUG"),
        h("span", st.off ? "overlay off" : (stale ? "stale" : "live")),
      ])]
      if (!st.data) {
        out.push(h("div", "Turn the debug overlay on in the POG Control app."))
        return h("div", { style: S.root }, out)
      }
      if (d.frame) {
        out.push(row("frame avg / worst", fmt(d.frame.avgMs, 2) + " / " + fmt(d.frame.worstMs, 1) + " ms"))
        out.push(row("fps", fmt(d.frame.fps, 0)))
      }
      if (d.pool) {
        const c = d.pool.counts || {}
        out.push(h("div", { style: S.head }, "pool"))
        out.push(row("parked / active / failed",
          (c.parked || 0) + " / " + (c.active || 0) + " / " + (c.failed || 0) + " of " + (d.pool.wanted || 0)))
        out.push(row("worst placement error", fmt(d.pool.worstPlacementErrorM, 2) + " m"))
        if (d.pool.building) out.push(row("building", "yes"))
      }
      const units = d.drivers && d.drivers.units ? d.drivers.units : null
      if (units) {
        out.push(h("div", { style: S.head }, "drivers"))
        Object.keys(units).forEach((id) => {
          const u = units[id] || {}
          out.push(row("car " + id + " " + (u.mode || "?"),
            "gap " + fmt(u.gapError, 2) + " lat " + fmt(u.lateralError, 2) + (u.aborted ? " ABORT" : ""),
            u.aborted ? S.error : ""))
        })
      }
      out.push(h("div", { style: S.head }, "costliest tasks (avg / max ms)"))
      list(d.tasks).forEach((t) => {
        out.push(row(t.name, fmt(t.avgMs, 3) + " / " + fmt(t.maxMs, 2) + (t.overBudget ? " !" + t.overBudget : ""),
          t.errors ? S.error : (t.overBudget ? S.warn : "")))
      })
      const logs = list(d.log)
      if (logs.length) {
        out.push(h("div", { style: S.head }, "recent warnings"))
        logs.forEach((e) => out.push(h("div", { style: e.level === "error" ? S.error : S.warn },
          "[" + e.tag + "] " + e.message)))
      }
      return h("div", { style: S.root }, out)
    }
  },
})
</script>
