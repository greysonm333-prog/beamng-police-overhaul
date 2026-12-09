<script>
// POG Control: control panel for the police overhaul mod.
//
// Shows the "PogState" event (pushed every second by pog_core_main) and the richer
// "PogPanel" event (pushed by pog_ui_panel.request(), which this app calls on mount and
// after each click). Buttons call pog_core_main through engineLua. The panel keeps
// working while the mod is switched off: pog_core_main stays loaded and keeps pushing.
// Render function, no <template>, same pattern as the M0-proven PogDragyProbe app.
import { defineComponent, h, reactive, onMounted, onBeforeUnmount } from "vue"
import { useBridge } from "@/bridge"

const STATE = "PogState"
const PANEL = "PogPanel"
const SELFTEST = "PogSelfTest"
const SELFTEST_MAX_FAILED = 6 // failed checks listed in the panel; the report file has all of them
const STALE_MS = 3000
const TICK_MS = 500
const REQUEST = "if pog_ui_panel then pog_ui_panel.request() end"
const SELFTEST_REQUEST = "if pog_selftest_main then pog_selftest_main.pushUi() end"

function decode(data) {
  if (typeof data === "string") {
    try { return JSON.parse(data) } catch (e) { return null }
  }
  return data && typeof data === "object" ? data : null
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
  root: "box-sizing:border-box;width:100%;height:100%;padding:0.6em 0.8em;background:rgba(10,14,22,0.88);" +
    "color:#e2e8f0;font-family:sans-serif;font-size:13px;border-radius:6px;overflow:auto;" +
    "pointer-events:auto;user-select:none;",
  title: "font-size:0.75em;font-weight:700;letter-spacing:0.08em;color:#94a3b8;display:flex;" +
    "justify-content:space-between;margin-bottom:0.4em;",
  small: "font-size:0.8em;color:#94a3b8;margin-bottom:0.4em;",
  row: "display:flex;justify-content:space-between;align-items:center;margin:0.3em 0;",
  button: "padding:0.25em 0.7em;font-size:0.9em;font-weight:700;color:#f1f5f9;border:none;border-radius:4px;" +
    "cursor:pointer;min-width:4.5em;",
  error: "font-size:0.78em;color:#f87171;",
}

export default defineComponent({
  name: "PogControl",
  setup() {
    const link = connect()
    const st = reactive({ state: null, panel: null, test: null, at: 0, now: Date.now(), note: "" })

    function lua(code) {
      if (!link.engineLua) { st.note = "no engineLua function found"; return }
      try { link.engineLua(code) } catch (e) { st.note = "call failed: " + (e && e.message ? e.message : e) }
    }
    function request() { lua(REQUEST) }

    function onState(raw) {
      const d = decode(raw)
      if (!d) return
      st.state = d
      st.at = Date.now()
    }
    function onPanel(raw) {
      const d = decode(raw)
      if (d) st.panel = d
    }

    function onSelfTest(raw) {
      const d = decode(raw)
      if (d) st.test = d
    }
    function selfTest() {
      const running = st.test && st.test.running
      lua(running ? "if pog_selftest_main then pog_selftest_main.abort() end"
        : "if pog_selftest_main then pog_selftest_main.run() end")
      lua(SELFTEST_REQUEST)
    }

    function act(code) {
      lua(code)
      request()
    }
    function saveReport() {
      lua("if pog_ui_panel then pog_ui_panel.saveStatusReport() end")
      st.note = "Status report requested (see settings/pog/ and beamng.log)"
    }

    let timer = null
    onMounted(() => {
      if (link.events) {
        link.events.on(STATE, onState)
        link.events.on(PANEL, onPanel)
        link.events.on(SELFTEST, onSelfTest)
      }
      request()
      lua(SELFTEST_REQUEST)
      timer = setInterval(() => {
        st.now = Date.now()
        if (st.now - st.at > STALE_MS) request()
      }, TICK_MS)
    })
    onBeforeUnmount(() => {
      if (link.events && typeof link.events.off === "function") {
        link.events.off(STATE, onState)
        link.events.off(PANEL, onPanel)
        link.events.off(SELFTEST, onSelfTest)
      }
      if (timer) clearInterval(timer)
    })

    function toggle(label, on, code) {
      return h("div", { style: S.row }, [
        h("span", label),
        h("button", {
          style: S.button + "background:" + (on ? "#16a34a" : "#475569") + ";",
          onClick: () => act(code),
        }, on ? "ON" : "OFF"),
      ])
    }

    return () => {
      const s = Object.assign({}, st.panel || {}, st.state || {})
      const stale = st.state && st.now - st.at > STALE_MS
      const out = [h("div", { style: S.title }, [
        h("span", "POG CONTROL"),
        h("span", s.version ? "v" + s.version : (stale ? "no data" : "...")),
      ])]
      out.push(h("div", { style: S.small },
        (st.panel && st.panel.summary ? st.panel.summary : (s.enabled === false ? "Mod is switched off" : "Waiting...")) +
        (s.level ? "  |  " + s.level : "")))
      const enabled = s.enabled !== false
      const kmh = s.dragyUnit === "kmh"
      out.push(toggle("Mod", enabled, "pog_core_main.setEnabled(" + (enabled ? "false" : "true") + ")"))
      out.push(toggle("Debug overlay", s.debugOverlay === true,
        "pog_core_main.setDebugOverlay(" + (s.debugOverlay === true ? "false" : "true") + ")"))
      out.push(h("div", { style: S.row }, [
        h("span", "Dragy unit"),
        h("button", {
          style: S.button + "background:#2563eb;",
          onClick: () => act("pog_core_main.setSetting('dragy.primaryUnit', '" + (kmh ? "mph" : "kmh") + "')"),
        }, kmh ? "km/h" : "mph"),
      ]))
      const radio = s.radioWithoutScanner === true
      out.push(toggle("Radio without scanner (test)", radio,
        "pog_core_main.setSetting('chase.radioWithoutScanner', " + (radio ? "false" : "true") + ")"))
      out.push(h("div", { style: S.row }, [
        h("span", "Status report"),
        h("button", { style: S.button + "background:#475569;", onClick: saveReport }, "Save"),
      ]))
      const t = st.test || {}
      out.push(h("div", { style: S.row }, [
        h("span", "Self-test"),
        h("button", {
          style: S.button + "background:" + (t.running ? "#b45309" : "#2563eb") + ";",
          onClick: selfTest,
        }, t.running ? "Stop" : "Run"),
      ]))
      if (t.running && t.step) {
        out.push(h("div", { style: S.small }, Math.round((t.progress || 0) * 100) + "%  " + t.step))
      } else if (t.summary) {
        out.push(h("div", { style: S.small + "color:" + (t.ok ? "#4ade80" : "#f87171") + ";" }, t.summary))
      }
      if (!t.running && Array.isArray(t.failed)) {
        t.failed.slice(0, SELFTEST_MAX_FAILED).forEach((f) => out.push(
          h("div", { style: S.error }, (f.title || f.id) + ": " + (f.detail || ""))))
      }
      if (s.failures && typeof s.failures === "object") {
        Object.keys(s.failures).forEach((k) => out.push(h("div", { style: S.error }, k + ": " + s.failures[k])))
      }
      if (st.note) out.push(h("div", { style: S.small }, st.note))
      return h("div", { style: S.root }, out)
    }
  },
})
</script>
