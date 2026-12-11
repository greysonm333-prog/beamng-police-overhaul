<script>
// POG Cops: test panel for the police AI.
//
// Polls pog_chase_main.pushTestUi() twice a second, which answers with the "PogCops" event (chase
// state, settings, every police car). Buttons call the chase test functions and pog_core_main.setSetting
// through engineLua. Render function, no <template>, same pattern as POG Control.
import { defineComponent, h, reactive, onMounted, onBeforeUnmount } from "vue"
import { useBridge } from "@/bridge"

const EVENT = "PogCops"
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
}

const LIGHTS = ["dark", "lights", "siren"]

export default defineComponent({
  name: "PogCops",
  setup() {
    const link = connect()
    const st = reactive({ d: null, at: 0, now: Date.now(), note: "" })
    let timer = null

    function lua(code) {
      if (!link.engineLua) { st.note = "no engineLua function found"; return }
      try { link.engineLua(code) } catch (e) { st.note = "call failed: " + (e && e.message ? e.message : e) }
    }
    function chase(call) { lua("if pog_chase_main then pog_chase_main." + call + " end"); lua(PUSH) }
    function heli(call) { lua("if pog_police_heli then pog_police_heli." + call + " end"); lua(PUSH) }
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
      if (link.events) link.events.on(EVENT, onData)
      lua(PUSH)
      timer = setInterval(() => { st.now = Date.now(); lua(PUSH) }, POLL_MS)
    })
    onBeforeUnmount(() => {
      if (timer) clearInterval(timer)
      if (link.events && typeof link.events.off === "function") link.events.off(EVENT, onData)
    })

    function btn(label, color, onClick) {
      return h("button", { style: S.button + "background:" + color + ";", onClick }, label)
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
      out.push(h("div", { style: S.grid }, [
        btn("1 cop behind me", "#b91c1c", () => chase("solo()")),
        btn("Spawn patrol", "#2563eb", () => chase("spawn()")),
        btn("Make me wanted", "#b45309", () => chase("offense(\"stolen\")")),
        btn("Remove all cops", "#475569", () => chase("clearCops()")),
        btn("Reset chase", "#475569", () => chase("reset()")),
        btn(d && d.onFoot ? "Officer back in car" : "Officer steps out (test)", "#7c3aed",
          () => chase("officerStepOut()")),
        btn("Make me 4 stars", "#b45309", () => { chase("offense(\"stolen\")"); chase("offense(\"ramPolice\")") }),
        btn("Helicopter now (test)", "#0f766e", () => heli("launch(10)")),
        btn("Helicopter go home", "#475569", () => heli("dismiss()")),
        btn("Loudspeaker (test)", "#0f766e", () => heli("megaphone()")),
      ]))
      if (d && d.running && typeof d.level === "number") {
        const lv = d.level
        out.push(stepper("Wanted stars (test)", lv, lv + " / " + MAX_STARS,
          () => chase("setStars(" + Math.max(0, lv - 1) + ")"),
          () => chase("setStars(" + Math.min(MAX_STARS, lv + 1) + ")")))
        out.push(h("div", { style: S.small }, "Car behind me (joins the chase, the backup count won't send it home)"))
        out.push(h("div", { style: S.grid }, [
          btn("Patrol car", "#1d4ed8", () => chase("spawnBehind(\"patrol\")")),
          btn("3-star car", "#7c3aed", () => chase("spawnBehind(\"fast\")")),
          btn("4-5 star car", "#9f1239", () => chase("spawnBehind(\"pursuit\")")),
        ]))
      }
      if (d && d.running && d.spawnError) out.push(h("div", { style: S.small }, "Last spawn failed: " + d.spawnError))
      if (d && d.running && d.fleet && d.fleet.length) {
        out.push(h("div", { style: S.small }, "Pool cars (parked / total): Behind = add one, Solo = 1-on-1 with it"))
        for (const f of d.fleet) {
          const call = JSON.stringify(f.car)
          out.push(h("div", { style: S.unit }, [
            h("span", (TIER_NAMES[f.tier] || f.tier || "any") + "  " + f.car + "  " + f.parked + "/" + f.total),
            h("span", [
              h("button", { style: S.step, disabled: !f.parked, onClick: () => chase("spawnBehind(" + call + ")") },
                "Behind"),
              h("button", { style: S.step, disabled: !f.parked, onClick: () => chase("solo(" + call + ")") }, "Solo"),
            ]),
          ]))
        }
      }
      if (d && d.heli && typeof d.heli.enabled === "boolean") {
        out.push(toggle("Helicopter at 4 stars", d.heli.enabled, "heli.enabled"))
      }
      const s = d && d.settings
      if (s) {
        const agg = Number(s.aggression) || 0
        out.push(stepper("Backup units", s.maxBackups, String(s.maxBackups),
          () => setting("chase.maxBackups", Math.max(0, s.maxBackups - 1)),
          () => setting("chase.maxBackups", Math.min(MAX_BACKUPS, s.maxBackups + 1))))
        out.push(stepper("Aggression", agg, agg.toFixed(2),
          () => setting("chase.pursuitAggression", Math.max(0.3, Math.round((agg - AGGRESSION_STEP) * 100) / 100)),
          () => setting("chase.pursuitAggression", Math.min(1, Math.round((agg + AGGRESSION_STEP) * 100) / 100))))
        if (typeof s.raceDriver === "boolean") out.push(toggle("Race driver", s.raceDriver, "chase.raceDriver"))
        out.push(toggle("PIT", s.pit, "chase.pitEnabled"))
        if (typeof s.pitNeedsBackup === "boolean") {
          out.push(toggle("PIT needs backup", s.pitNeedsBackup, "chase.pitNeedsBackup"))
        }
        out.push(toggle("Rolling box", s.box, "chase.boxEnabled"))
        if (typeof s.shoot === "boolean") out.push(toggle("Officers shoot", s.shoot, "chase.policeShoot"))
        if (typeof s.alongside === "boolean") {
          out.push(toggle("Shooter alongside", s.alongside, "chase.alongsideShooter"))
        }
        if (typeof s.figures === "boolean") out.push(toggle("Officers in seats", s.figures, "chase.officerFigures"))
        if (typeof s.freeLevel === "number") {
          out.push(stepper("Fire at heat", s.freeLevel, s.freeLevel >= 6 ? "never" : "lvl " + s.freeLevel,
            () => setting("chase.weaponsFreeLevel", Math.max(3, s.freeLevel - 1)),
            () => setting("chase.weaponsFreeLevel", Math.min(6, s.freeLevel + 1))))
        }
        if (typeof s.armedResponse === "string") {
          out.push(h("div", { style: S.row }, [
            h("span", "After shots"),
            h("button", { style: S.button + "background:#2563eb;",
              onClick: () => setting("chase.armedResponse", s.armedResponse === "aggressive" ? "cautious" : "aggressive") },
            s.armedResponse === "aggressive" ? "Stay close" : "Hang back"),
          ]))
        }
        out.push(h("div", { style: S.row }, [
          h("span", "Lead cop drives"),
          h("button", { style: S.button + "background:#2563eb;",
            onClick: () => setting("chase.pressMode", s.press === "chase" ? "follow" : "chase") },
          s.press === "chase" ? "Chase mode" : "Follow mode"),
        ]))
      }
      if (d && d.units && d.units.length) {
        out.push(h("div", { style: S.small }, "Units"))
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
