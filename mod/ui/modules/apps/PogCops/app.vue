<script>
// POG Cops: test panel for the police AI.
//
// Polls pog_chase_main.pushTestUi() twice a second, which answers with the "PogCops" event (chase
// state, settings, every police car). The buttons are the "cops" and "heli" groups of the dev-tools registry
// (pog_ui_devtools, "PogDevTools" event), so a button another module registers shows here and in POG Control >
// Tools without touching this file. The switches are the chase settings tested most, in foldable sections
// (all of them are in POG Control > Settings > Cops). Render function, no <template>, same pattern as POG Control.
import { defineComponent, h, reactive, onMounted, onBeforeUnmount } from "vue"
import { useBridge } from "@/bridge"

const EVENT = "PogCops"
const TOOLS_EVENT = "PogDevTools"
const TOOL_GROUPS = ["cops", "heli"]
const TOOLS_REFRESH_MS = 2000
const TOOLS_REQUEST = "if pog_ui_devtools then pog_ui_devtools.toolsRequest() end"
const POLL_MS = 500
const STALE_MS = 3000
const MAX_STARS = 5
const TIER_NAMES = { patrol: "patrol 0-2*", fast: "3*", pursuit: "4-5*" }
const PUSH = "if pog_chase_main then pog_chase_main.pushTestUi() end"
const AGGRESSION_STEP = 0.05
const MAX_BACKUPS = 3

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
  small: "font-size:0.8em;color:#94a3b8;margin:0.2em 0;",
  grid: "display:grid;grid-template-columns:1fr 1fr;gap:0.3em;margin:0.3em 0 0.5em;",
  row: "display:flex;justify-content:space-between;align-items:center;margin:0.25em 0;",
  button: "padding:0.3em 0.5em;font-size:0.85em;font-weight:700;color:#f1f5f9;border:none;border-radius:4px;" +
    "cursor:pointer;",
  step: "padding:0.1em 0.55em;font-size:0.9em;font-weight:700;color:#f1f5f9;border:none;border-radius:4px;" +
    "cursor:pointer;background:#475569;margin-left:0.3em;",
  unit: "display:flex;justify-content:space-between;font-size:0.82em;margin:0.1em 0;",
  head: "color:#7dd3fc;margin-top:0.5em;cursor:pointer;font-weight:700;font-size:0.85em;",
}

const LIGHTS = ["dark", "lights", "siren"]

export default defineComponent({
  name: "PogCops",
  setup() {
    const link = connect()
    const st = reactive({ d: null, at: 0, now: Date.now(), note: "", tools: null, toolsAt: 0,
      folded: { driving: false, force: true, heli: true, fleet: true } })
    let timer = null

    function lua(code) {
      if (!link.engineLua) { st.note = "no engineLua function found"; return }
      try { link.engineLua(code) } catch (e) { st.note = "call failed: " + (e && e.message ? e.message : e) }
    }
    function chase(call) { lua("if pog_chase_main then pog_chase_main." + call + " end"); lua(PUSH) }
    function toolsRequest() { st.toolsAt = Date.now(); lua(TOOLS_REQUEST) }
    function runTool(id) {
      lua("if pog_ui_devtools then pog_ui_devtools.run(" + JSON.stringify(id) + ") end")
      lua(PUSH)
    }
    function onTools(raw) {
      const d = decode(raw)
      if (d) st.tools = d
    }
    function setting(key, value) {
      const v = typeof value === "string" ? JSON.stringify(value) : String(value)
      lua("if pog_core_main then pog_core_main.setSetting(" + JSON.stringify(key) + ", " + v + ") end")
      lua(PUSH)
    }
    function onData(raw) {
      const d = decode(raw)
      if (!d) return
      st.d = d
      st.at = Date.now()
    }

    onMounted(() => {
      if (link.events) {
        link.events.on(EVENT, onData)
        link.events.on(TOOLS_EVENT, onTools)
      }
      lua(PUSH)
      toolsRequest()
      timer = setInterval(() => {
        st.now = Date.now()
        lua(PUSH)
        if (st.now - st.toolsAt > TOOLS_REFRESH_MS) toolsRequest()
      }, POLL_MS)
    })
    onBeforeUnmount(() => {
      if (timer) clearInterval(timer)
      if (link.events && typeof link.events.off === "function") {
        link.events.off(EVENT, onData)
        link.events.off(TOOLS_EVENT, onTools)
      }
    })

    function btn(label, color, onClick, title) {
      return h("button", { style: S.button + "background:" + color + ";", onClick, title: title || "" }, label)
    }
    // A foldable block of switches: title (click to fold) and its rows.
    function section(out, id, label, rows) {
      const folded = st.folded[id] === true
      out.push(h("div", { style: S.head, onClick: () => { st.folded[id] = !folded } },
        (folded ? "\u25B8 " : "\u25BE ") + label))
      if (!folded) rows.filter(Boolean).forEach((r) => out.push(r))
    }
    function toolButtons(out) {
      const groups = (st.tools && Array.isArray(st.tools.groups) ? st.tools.groups : [])
        .filter((g) => TOOL_GROUPS.indexOf(g.id) >= 0)
      if (!groups.length) {
        out.push(h("div", { style: S.small }, st.tools ? "No test buttons." : "Loading buttons..."))
        return
      }
      const buttons = []
      groups.forEach((g) => (g.tools || []).forEach((t) => buttons.push(btn(t.label,
        t.on ? "#16a34a" : (t.danger ? "#b91c1c" : (g.id === "heli" ? "#0f766e" : "#2563eb")),
        () => runTool(t.id), t.hint))))
      out.push(h("div", { style: S.grid }, buttons))
      const last = st.tools.last
      if (last && !last.ok && last.age !== undefined && last.age < 10) {
        out.push(h("div", { style: "font-size:0.78em;color:#f87171;" }, last.label + ": " + (last.note || "failed")))
      }
    }
    function toggle(label, on, key) {
      return h("div", { style: S.row }, [
        h("span", label),
        h("button", { style: S.button + "background:" + (on ? "#16a34a" : "#475569") + ";",
          onClick: () => setting(key, !on) }, on ? "On" : "Off"),
      ])
    }
    function stepper(label, value, shown, down, up) {
      return h("div", { style: S.row }, [
        h("span", label),
        h("span", [h("button", { style: S.step, onClick: down }, "-"), h("span", { style: "margin-left:0.4em;" }, shown),
          h("button", { style: S.step, onClick: up }, "+")]),
      ])
    }

    return () => {
      const d = st.d
      const stale = !d || st.now - st.at > STALE_MS
      const out = [h("div", { style: S.title }, [
        h("span", "POG COPS"),
        h("span", stale ? "no data" : (d.running ? (d.state + "  lvl " + d.level) : "not running")),
      ])]
      if (d && d.running) {
        const tags = []
        if (d.solo) tags.push("one-on-one")
        if (d.held) tags.push("no cops")
        if (d.silent) tags.push("silent approach")
        if (d.force && d.force !== "holstered") {
          tags.push(d.force === "free" ? "cleared to fire" + (d.forceReason ? " (" + d.forceReason + ")" : "") : "guns out")
        }
        if (d.onFoot) tags.push("officer on foot: " + d.onFoot)
        const hs = d.heli
        if (hs && hs.phase && hs.phase !== "idle" && hs.phase !== "off") {
          const what = { launched: "launched, ETA " + (hs.etaS != null ? hs.etaS + " s" : "?"), inbound: "flying in",
            onStation: hs.track === "tracking" ? "has you" : (hs.track === "searching" ? "lost visual" : "lost you"),
            leaving: "going home" }[hs.phase] || hs.phase
          tags.push("helicopter: " + what + (hs.fuelS != null ? " (fuel " + Math.ceil(hs.fuelS / 60) + " min)" : ""))
        }
        if (tags.length) out.push(h("div", { style: S.small }, tags.join(" | ")))
      }
      toolButtons(out)
      if (d && d.running && typeof d.level === "number") {
        const lv = d.level
        out.push(stepper("Wanted stars (test)", lv, lv + " / " + MAX_STARS,
          () => chase("setStars(" + Math.max(0, lv - 1) + ")"),
          () => chase("setStars(" + Math.min(MAX_STARS, lv + 1) + ")")))
      }
      if (d && d.running && d.spawnError) out.push(h("div", { style: S.small }, "Last spawn failed: " + d.spawnError))
      if (d && d.running && d.fleet && d.fleet.length) {
        // one row per pool car: Behind = add one to the chase, Solo = one-on-one with it
        section(out, "fleet", "Pool cars (parked / total)", d.fleet.map((f) => {
          const call = JSON.stringify(f.car)
          return h("div", { style: S.unit }, [
            h("span", (TIER_NAMES[f.tier] || f.tier || "any") + "  " + f.car + "  " + f.parked + "/" + f.total),
            h("span", [
              h("button", { style: S.step, disabled: !f.parked, onClick: () => chase("spawnBehind(" + call + ")") },
                "Behind"),
              h("button", { style: S.step, disabled: !f.parked, onClick: () => chase("solo(" + call + ")") }, "Solo"),
            ]),
          ])
        }))
      }
      const s = d && d.settings
      if (s) {
        const agg = Number(s.aggression) || 0
        section(out, "driving", "Driving", [
          stepper("Backup units", s.maxBackups, String(s.maxBackups),
            () => setting("chase.maxBackups", Math.max(0, s.maxBackups - 1)),
            () => setting("chase.maxBackups", Math.min(MAX_BACKUPS, s.maxBackups + 1))),
          stepper("Aggression", agg, agg.toFixed(2),
            () => setting("chase.pursuitAggression", Math.max(0.3, Math.round((agg - AGGRESSION_STEP) * 100) / 100)),
            () => setting("chase.pursuitAggression", Math.min(1, Math.round((agg + AGGRESSION_STEP) * 100) / 100))),
          typeof s.raceDriver === "boolean" ? toggle("Race driver", s.raceDriver, "chase.raceDriver") : null,
          toggle("PIT", s.pit, "chase.pitEnabled"),
          typeof s.pitNeedsBackup === "boolean" ? toggle("PIT needs backup", s.pitNeedsBackup, "chase.pitNeedsBackup")
            : null,
          toggle("Rolling box", s.box, "chase.boxEnabled"),
        ])
        section(out, "force", "Shooting", [
          typeof s.shoot === "boolean" ? toggle("Officers shoot", s.shoot, "chase.policeShoot") : null,
          typeof s.alongside === "boolean" ? toggle("Shooter alongside", s.alongside, "chase.alongsideShooter") : null,
          typeof s.figures === "boolean" ? toggle("Officers in seats", s.figures, "chase.officerFigures") : null,
          typeof s.freeLevel === "number" ? stepper("Fire at heat", s.freeLevel, s.freeLevel >= 6 ? "never" : "lvl " +
            s.freeLevel, () => setting("chase.weaponsFreeLevel", Math.max(3, s.freeLevel - 1)),
          () => setting("chase.weaponsFreeLevel", Math.min(6, s.freeLevel + 1))) : null,
          typeof s.armedResponse === "string" ? h("div", { style: S.row }, [
            h("span", "After shots"),
            h("button", { style: S.button + "background:#2563eb;",
              onClick: () => setting("chase.armedResponse", s.armedResponse === "aggressive" ? "cautious" : "aggressive") },
            s.armedResponse === "aggressive" ? "Stay close" : "Hang back"),
          ]) : null,
        ])
      }
      if (d && d.heli && typeof d.heli.enabled === "boolean") {
        section(out, "heli", "Helicopter", [toggle("Helicopter at 4 stars", d.heli.enabled, "heli.enabled")])
      }
      if (d && d.units && d.units.length) {
        out.push(h("div", { style: S.head }, "Units"))
        for (const u of d.units) {
          out.push(h("div", { style: S.unit }, [
            h("span", u.callsign + "  " + u.role +
              (u.car ? "  " + (TIER_NAMES[u.tier] || u.tier || "") + " " + u.car : "")),
            h("span", (u.dist != null ? u.dist + " m  " : "") + (u.mph != null ? u.mph + " mph  " : "") +
              (LIGHTS[u.lights] || "")),
          ]))
        }
      } else if (d && d.running) {
        out.push(h("div", { style: S.small }, "No police cars out"))
      }
      if (st.note) out.push(h("div", { style: "font-size:0.78em;color:#f87171;" }, st.note))
      return h("div", { style: S.root }, out)
    }
  },
})
</script>
