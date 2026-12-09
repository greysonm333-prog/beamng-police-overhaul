<script>
// POG Police Scanner: the screen of the police scanner POG item. Shows the "PogScanner" event from
// pog_parts_scanner (each police radio call while a scanner is fitted, Ctrl+W > POG > Police scanner):
// a scanner LCD with the channel frequency and the latest calls, newest on top, urgent ones in red.
// Render function, no <template>, same pattern as the other POG apps.
import { defineComponent, h, reactive, onMounted, onBeforeUnmount } from "vue"
import { useBridge } from "@/bridge"

const EVENT = "PogScanner"
const RX_BLINK_S = 3    // "RX" shows while the newest call is this fresh

function decode(data) {
  if (typeof data === "string") {
    try { return JSON.parse(data) } catch (e) { return null }
  }
  return data && typeof data === "object" ? data : null
}

function list(value) {
  if (Array.isArray(value)) return value
  if (value && typeof value === "object") return Object.keys(value).sort((a, b) => a - b).map((k) => value[k])
  return []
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
  root: "box-sizing:border-box;width:100%;height:100%;padding:0.4em 0.6em;background:#0b0f0a;" +
    "border:1px solid #1f2a1d;border-radius:8px;color:#b7f5a0;font-family:monospace;font-size:12px;" +
    "display:flex;flex-direction:column;overflow:hidden;",
  head: "display:flex;justify-content:space-between;align-items:baseline;border-bottom:1px solid #1f3a1a;" +
    "padding-bottom:0.2em;margin-bottom:0.3em;",
  mhz: "font-size:1.35em;font-weight:700;color:#d9ffc9;letter-spacing:0.04em;",
  tag: "font-size:0.85em;color:#5f8f52;",
  rx: "font-size:0.85em;font-weight:700;color:#facc15;",
  line: "white-space:nowrap;overflow:hidden;text-overflow:ellipsis;line-height:1.35;",
  who: "color:#86efac;",
  urgent: "color:#f87171;",
  old: "opacity:0.55;",
  hint: "color:#5f8f52;",
}

export default defineComponent({
  name: "PogScanner",
  setup() {
    const st = reactive({ d: null })
    const link = connect()

    function onData(raw) {
      const d = decode(raw)
      if (d) st.d = d
    }

    onMounted(() => {
      if (link.events) link.events.on(EVENT, onData)
      if (link.engineLua) {
        try { link.engineLua("if pog_parts_scanner then pog_parts_scanner.requestState() end") } catch (e) { /* */ }
      }
    })
    onBeforeUnmount(() => {
      if (link.events && typeof link.events.off === "function") link.events.off(EVENT, onData)
    })

    return () => {
      const d = st.d
      if (!d || !d.fitted) {
        return h("div", { style: S.root }, [
          h("div", { style: S.head }, [h("span", { style: S.tag }, "POG POLICE SCANNER"), h("span", "")]),
          h("div", { style: S.hint }, "Fit one: Ctrl+W > POG > Police scanner"),
        ])
      }
      const lines = list(d.lines)
      const live = lines.length > 0 && Number(lines[0].ageS) <= RX_BLINK_S
      const out = [h("div", { style: S.head }, [
        h("span", { style: S.mhz }, (d.mhz || "") + " MHz"),
        live ? h("span", { style: S.rx }, "RX") : h("span", { style: S.tag }, "SCAN"),
      ])]
      if (!lines.length) out.push(h("div", { style: S.hint }, "Listening... no police traffic yet."))
      lines.forEach((l, i) => {
        out.push(h("div", { style: S.line + (l.urgent ? S.urgent : "") + (i > 2 ? S.old : "") }, [
          h("span", { style: l.urgent ? "" : S.who }, (l.speaker || "?") + ": "),
          h("span", l.text || ""),
        ]))
      })
      return h("div", { style: S.root }, out)
    }
  },
})
</script>
