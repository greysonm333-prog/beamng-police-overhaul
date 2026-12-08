<script>
// POG Gun: compact HUD for the player's gun (pog_weapons_gun). Shows the "PogGun" event (8 per second):
// weapon, ammo or reload time, what your own car puts in the line of fire (grey = no shot, yellow = your own
// glass breaks, green = clear), range to the target, view (first / third person); buttons for gun out / put
// away, reload and the driver / passenger windows (green while down). Same render pattern as PogWeapons.
import { defineComponent, h, reactive, onMounted, onBeforeUnmount } from "vue"
import { useBridge } from "@/bridge"

const EVENT = "PogGun"
const STALE_AFTER_MS = 2000
const LOF = {
  clear: { text: "clear", colour: "#22c55e" },
  glass: { text: "breaks your glass", colour: "#facc15" },
  blocked: { text: "blocked, no shot", colour: "#94a3b8" },
}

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
  root: "box-sizing:border-box;width:100%;height:100%;padding:0.5em 0.7em;background:rgba(10,14,22,0.85);" +
    "color:#e2e8f0;font-family:sans-serif;font-size:12px;border-radius:6px;overflow:hidden;" +
    "pointer-events:auto;user-select:none;",
  top: "display:flex;justify-content:space-between;align-items:baseline;",
  weapon: "font-weight:700;color:#cbd5e1;",
  ammo: "font-family:monospace;font-size:1.6em;font-weight:700;",
  reload: "font-family:monospace;font-size:1.1em;font-weight:700;color:#f87171;",
  row: "display:flex;justify-content:space-between;margin:0.2em 0;",
  btns: "display:flex;flex-wrap:wrap;gap:0.25em;margin-top:0.35em;",
  btn: "flex:1;padding:0.3em 0.4em;font-weight:700;color:#f1f5f9;border:none;border-radius:4px;cursor:pointer;" +
    "background:#334155;white-space:nowrap;",
  on: "background:#15803d;",
  small: "font-size:0.85em;color:#94a3b8;",
  error: "color:#f87171;",
}

export default defineComponent({
  name: "PogGun",
  setup() {
    const link = connect()
    const st = reactive({ data: null, at: 0, now: Date.now(), note: "" })

    function action(name, arg) {
      if (!link.engineLua) { st.note = "no engineLua function found"; return }
      const code = "if pog_weapons_gun then pog_weapons_gun.uiAction(" + lit(name) +
        (arg === undefined ? "" : "," + lit(arg)) + ") end"
      try { link.engineLua(code) } catch (e) { st.note = "call failed: " + (e && e.message ? e.message : e) }
    }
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

    function button(label, fn, extra) {
      return h("button", { style: S.btn + (extra || ""), onClick: fn }, label)
    }

    return () => {
      const d = st.data
      if (!d || d.running === false) {
        return h("div", { style: S.root }, [h("div", { style: S.small },
          !d ? "POG GUN: waiting for the mod" : "POG GUN: not running (is the mod on?)")])
      }
      const stale = st.now - st.at > STALE_AFTER_MS
      const view = d.mode === "tp" ? "3rd person, mouse aim" : (d.mode === "fp" ? "1st person" : "")
      const lof = LOF[d.lineOfFire] || LOF.clear
      const ammo = d.reloading !== undefined && d.reloading !== null
        ? h("span", { style: S.reload }, "RELOAD " + fmt(d.reloading, 1) + " s")
        : h("span", { style: S.ammo }, d.ammo === undefined || d.ammo === null ? "inf" :
          d.ammo + " / " + d.magazine)
      const out = [
        h("div", { style: S.top }, [h("span", { style: S.weapon }, d.weapon || "-"), ammo]),
        h("div", { style: S.row }, [
          h("span", { style: S.small }, d.out ? (view || "line of fire") : (stale ? "stale" : "gun put away")),
          d.out ? h("span", { style: "font-weight:700;color:" + lof.colour + ";" },
            lof.text + (d.range ? "  " + fmt(d.range, 0) + " m" : "")) : h("span", ""),
        ]),
        h("div", { style: S.btns }, [
          button(d.out ? "Gun out" : "Gun away", () => action("out"), d.out ? S.on : ""),
          button("Reload", () => action("reload")),
        ]),
        h("div", { style: S.btns }, [
          button(d.driverOpen ? "Driver down" : "Driver window", () => action("window", "driver"),
            d.driverOpen ? S.on : ""),
          button(d.passengerOpen ? "Passenger down" : "Passenger window", () => action("window", "passenger"),
            d.passengerOpen ? S.on : ""),
        ]),
      ]
      if (st.note) out.push(h("div", { style: S.error }, st.note))
      return h("div", { style: S.root }, out)
    }
  },
})
</script>
