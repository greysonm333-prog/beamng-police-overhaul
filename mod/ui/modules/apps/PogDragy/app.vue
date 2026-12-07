<script>
// POG Dragy: compact performance meter plus a timeslip popup after each run.
//
// Shows what pog_dragy_main pushes: "PogDragyLive" (~15 Hz), "PogDragyTimeslip" (run
// finished) and "PogDragyBests" (best results for the car setup being driven). Every
// string shown is prepared in Lua; this app only lays them out, and tolerates missing
// fields. Pushed events are the main path; requestState() is called on mount and, as a
// fallback, every POLL_MS while no live event has arrived for STALE_MS.
// Render function, no <template>, same pattern as the M0-proven PogDragyProbe app.
import { defineComponent, h, reactive, onMounted, onBeforeUnmount } from "vue"
import { useBridge } from "@/bridge"

const LIVE = "PogDragyLive"
const SLIP = "PogDragyTimeslip"
const BESTS = "PogDragyBests"
const STALE_MS = 2500
const POLL_MS = 2000
const TICK_MS = 250
const DEFAULT_POPUP_S = 12
const REQUEST = "if pog_dragy_main then pog_dragy_main.requestState() end"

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

function text(value, fallback) {
  return value === undefined || value === null || value === "" ? (fallback === undefined ? "-" : fallback) : String(value)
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
  root: "box-sizing:border-box;width:100%;height:100%;padding:0.5em 0.7em;background:rgba(10,14,22,0.88);" +
    "color:#f1f5f9;font-family:sans-serif;font-size:13px;border-radius:6px;overflow:auto;" +
    "pointer-events:auto;user-select:none;",
  title: "font-size:0.7em;font-weight:700;letter-spacing:0.08em;color:#94a3b8;display:flex;" +
    "justify-content:space-between;gap:0.5em;",
  speedLine: "display:flex;align-items:baseline;justify-content:space-between;",
  speed: "font-size:2.8em;font-weight:800;line-height:1;font-variant-numeric:tabular-nums;",
  unit: "font-size:0.35em;font-weight:600;color:#94a3b8;margin-left:0.3em;",
  alt: "font-size:1.05em;color:#cbd5e1;font-variant-numeric:tabular-nums;",
  line: "display:flex;justify-content:space-between;align-items:baseline;font-variant-numeric:tabular-nums;",
  timer: "font-size:1.5em;font-weight:700;",
  split: "font-size:0.85em;color:#cbd5e1;",
  head: "margin-top:0.5em;padding-top:0.4em;border-top:1px solid #334155;display:flex;" +
    "justify-content:space-between;font-weight:700;",
  row: "margin-top:0.35em;padding:0.25em 0.4em;background:rgba(51,65,85,0.45);border-radius:4px;",
  rowTop: "display:flex;justify-content:space-between;align-items:baseline;gap:0.5em;",
  small: "font-size:0.78em;color:#94a3b8;font-variant-numeric:tabular-nums;",
  badge: "font-size:0.7em;font-weight:800;color:#0f172a;background:#fbbf24;border-radius:3px;" +
    "padding:0 0.35em;margin-left:0.4em;",
  warn: "font-size:0.78em;color:#fbbf24;",
  bad: "font-size:0.78em;color:#f87171;",
  button: "padding:0.15em 0.5em;font-size:0.8em;color:#f1f5f9;background:#334155;border:none;" +
    "border-radius:4px;cursor:pointer;",
  bar: "height:3px;background:#38bdf8;border-radius:2px;margin-top:0.3em;",
}
const STATE_COLOURS = { idle: "#64748b", ready: "#22c55e", launching: "#f59e0b", running: "#38bdf8", braking: "#f87171" }

export default defineComponent({
  name: "PogDragy",
  setup() {
    const link = connect()
    const st = reactive({
      live: null, off: false, liveAt: 0, slip: null, slipAt: 0, dismissed: false, bests: null, showBests: false,
      now: Date.now(),
    })

    function request() {
      if (!link.engineLua) return
      try { link.engineLua(REQUEST) } catch (e) { /* the next poll tries again */ }
    }

    function onLive(raw) {
      const d = decode(raw)
      if (!d) return
      st.off = d.off === true
      st.live = st.off ? null : d
      st.liveAt = Date.now()
    }
    function onSlip(raw) {
      const d = decode(raw)
      if (!d) return
      st.slip = d
      st.slipAt = Date.now()
      st.dismissed = false
    }
    function onBests(raw) {
      const d = decode(raw)
      if (d) st.bests = d
    }

    let timer = null
    let lastPoll = 0
    onMounted(() => {
      if (link.events) {
        link.events.on(LIVE, onLive)
        link.events.on(SLIP, onSlip)
        link.events.on(BESTS, onBests)
      }
      request()
      timer = setInterval(() => {
        st.now = Date.now()
        if (st.now - st.liveAt > STALE_MS && st.now - lastPoll > POLL_MS) {
          lastPoll = st.now
          request()
        }
      }, TICK_MS)
    })
    onBeforeUnmount(() => {
      if (link.events && typeof link.events.off === "function") {
        link.events.off(LIVE, onLive)
        link.events.off(SLIP, onSlip)
        link.events.off(BESTS, onBests)
      }
      if (timer) clearInterval(timer)
    })

    function slipRow(r) {
      const top = [h("span", [h("b", text(r.label, r.id)), r.pb ? h("span", { style: S.badge }, "PB") : null]),
        h("b", text(r.time))]
      const kids = [h("div", { style: S.rowTop }, top)]
      const bits = []
      if (r.trap) bits.push("trap " + r.trap + (r.trapAlt ? "  /  " + r.trapAlt : ""))
      else if (r.dist) bits.push(r.dist + (r.distAlt ? "  /  " + r.distAlt : ""))
      if (r.best && !r.pb) bits.push("best " + r.best)
      if (bits.length) kids.push(h("div", { style: S.small }, bits.join("   ")))
      if (r.slopeFlag) kids.push(h("div", { style: S.warn }, "slope " + text(r.grade) + " (no best)"))
      if (r.invalid) kids.push(h("div", { style: S.bad }, "invalid: " + r.invalid))
      return h("div", { style: S.row }, kids)
    }

    function slipView(slip) {
      const rows = list(slip.rows)
      const life = Number(slip.popupSeconds) > 0 ? Number(slip.popupSeconds) : DEFAULT_POPUP_S
      const left = Math.max(0, 1 - (st.now - st.slipAt) / (life * 1000))
      const out = [h("div", { style: S.head }, [
        h("span", "TIMESLIP" + (slip.hasPb ? "  NEW PB" : "")),
        h("button", { style: S.button, onClick: () => { st.dismissed = true } }, "close"),
      ])]
      if (slip.setup && slip.setup.name) out.push(h("div", { style: S.small }, text(slip.setup.name)))
      rows.forEach((r) => out.push(slipRow(r || {})))
      const notes = []
      if (slip.peak) notes.push("peak " + slip.peak + (slip.peakAlt ? " / " + slip.peakAlt : ""))
      if (slip.rolloutNote) notes.push(slip.rolloutNote)
      if (notes.length) out.push(h("div", { style: S.small }, notes.join("   ")))
      out.push(h("div", { style: S.bar + "width:" + (left * 100).toFixed(0) + "%;" }))
      return h("div", { onClick: () => { st.dismissed = true } }, out)
    }

    function bestsView() {
      const rows = list(st.bests && st.bests.rows)
      const out = [h("div", { style: S.head }, [
        h("span", "BESTS" + (st.bests && st.bests.runs ? " (" + st.bests.runs + " runs)" : "")),
        h("button", { style: S.button, onClick: () => { st.showBests = false } }, "close"),
      ])]
      if (st.bests && st.bests.setup && st.bests.setup.name) out.push(h("div", { style: S.small }, st.bests.setup.name))
      if (!rows.length) out.push(h("div", { style: S.small }, "No runs yet for this car setup."))
      rows.forEach((r) => {
        const row = r || {}
        const bits = []
        if (row.trap) bits.push("trap " + row.trap)
        out.push(h("div", { style: S.row }, [
          h("div", { style: S.rowTop }, [h("span", text(row.label, row.id)), h("b", text(row.best))]),
          bits.length ? h("div", { style: S.small }, bits.join(" ")) : null,
        ]))
      })
      return h("div", out)
    }

    return () => {
      const l = st.live
      const out = [h("div", { style: S.title }, [
        h("span", "POG DRAGY"),
        h("span", { style: "color:" + (STATE_COLOURS[l && l.state] || STATE_COLOURS.idle) }, text(l && l.stateLabel, st.off ? "OFF" : "...")),
      ])]
      if (st.off || !l) {
        out.push(h("div", { style: S.small }, st.off ? "Meter is off (mod or dragy.enabled)." : "Waiting for the game..."))
      } else {
        out.push(h("div", { style: S.speedLine }, [
          h("span", { style: S.speed }, [text(l.speed, "--"), h("span", { style: S.unit }, text(l.speedUnit, ""))]),
          h("span", { style: S.alt }, text(l.speedAlt, "")),
        ]))
        out.push(h("div", { style: S.line }, [
          h("span", { style: S.timer }, text(l.elapsed, "0.00") + " s"),
          h("span", { style: S.split + (l.splitValid === false ? "color:#f87171;" : "") }, text(l.split, "")),
        ]))
      }
      out.push(h("div", { style: "margin-top:0.3em;" }, [
        h("button", { style: S.button, onClick: () => { st.showBests = !st.showBests; request() } }, "bests"),
      ]))
      if (st.showBests) out.push(bestsView())
      else if (st.slip && !st.dismissed && st.now - st.slipAt < (Number(st.slip.popupSeconds) || DEFAULT_POPUP_S) * 1000) {
        out.push(slipView(st.slip))
      }
      return h("div", { style: S.root }, out)
    }
  },
})
</script>
