<script>
// POG Gun: compact HUD for the player's gun (pog_weapons_gun). Shows the "PogGun" event (8 per second):
// the police's view of you while the chase runs (wanted stars 0-5, ARMED, what the police are doing), the
// weapon (a dropdown of the player pool plus previous / next arrows; switching never touches the car), ammo or
// reload time, the shot status, range, view;
// buttons for gun out / put away, reload and the driver / passenger windows (green while down). Same render
// pattern as PogWeapons.
// The crosshair: the "PogGunAim" event (30 per second while the gun is out) drives a crosshair teleported to the
// page body, so it sits at the screen centre (first person) wherever this app is placed. Third person (Greyson
// 2026-12-10): it sits on the mouse cursor (the page's own mousemove when it gets one, else the cursor position
// the game reports in the event) and hides while right mouse swings the camera; with cursor aim off it sits a
// little above the centre. Since Greyson's 2026-12-10 run the game draws the third-person crosshair itself,
// every frame at the pointer (the event says drawn), because this page is painted a few frames late ("looks
// like 10 fps"); the page only hides its arrow under it, and only over the game: over a HUD app the normal
// pointer is back and there is no crosshair. A small centre dot is back in the middle. Run 8 (Greyson): four short, thick, see-through lines and no centre dot; white = clear,
// yellow = a window of yours breaks first, red = no shot. The gap is the current spread (recoil bloom included)
// and every shot kicks the lines out a little more, settling within a fraction of a second. Hit marker: a
// small faint X, white for a hit, red for a critical hit (tire, engine, radiator, oil, fuel tank).
import { defineComponent, h, reactive, onMounted, onBeforeUnmount, Teleport } from "vue"
import { useBridge } from "@/bridge"

const EVENT = "PogGun"
const AIM_EVENT = "PogGunAim"
const STALE_AFTER_MS = 2000
const MOUSE_FRESH_MS = 100 // the page's mousemove wins over the game's cursor report when this recent
const HIT_MS = 140
const LOF = {
  clear: { text: "clear", colour: "#22c55e" },
  glass: { text: "breaks your window", colour: "#facc15" },
  blocked: { text: "no shot", colour: "#f87171" },
}
const CROSS = { clear: "rgba(248,250,252,0.72)", glass: "rgba(250,204,21,0.78)", blocked: "rgba(239,68,68,0.78)",
  reload: "rgba(148,163,184,0.6)" }
const MAX_STARS = 5
const CHASE_STATE = {
  patrol: "no one on you", stop: "traffic stop", pursuit: "in pursuit", lost: "lost sight of you",
  search: "searching the area", clear: "called off", disabled: "unit down",
}
const TICK = 6         // px, length of each crosshair line
const THICK = 3        // px, line thickness
const MIN_GAP = 3      // px, gap at zero spread
const DOT_R = 1.5      // px, radius of the centre dot
const KICK_PX = 3      // px the lines jump out per shot ...
const KICK_MAX = 14    // px ... at most, stacked over rapid fire
const KICK_TAU_MS = 110 // settle time constant
const HIT_COLOUR = { hit: "rgba(255,255,255,0.65)", crit: "rgba(239,68,68,0.85)" }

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
    "color:#e2e8f0;font-family:sans-serif;font-size:12px;border-radius:6px;overflow:hidden;position:relative;" +
    "pointer-events:auto;user-select:none;",
  top: "display:flex;justify-content:space-between;align-items:baseline;",
  weapon: "font-weight:700;color:#cbd5e1;",
  select: "max-width:9em;padding:0.1em 0.2em;font-weight:700;font-size:1em;color:#e2e8f0;background:#1e293b;" +
    "border:1px solid #334155;border-radius:3px;cursor:pointer;",
  wanted: "display:flex;justify-content:space-between;align-items:center;margin-bottom:0.3em;",
  stars: "font-size:1.15em;letter-spacing:0.08em;",
  armed: "margin-left:0.4em;padding:0 0.35em;font-size:0.8em;font-weight:700;color:#fff;background:#b91c1c;" +
    "border-radius:3px;",
  weaponRow: "display:flex;align-items:center;gap:0.3em;",
  arrow: "padding:0 0.35em;font-size:0.9em;color:#cbd5e1;background:#334155;border:none;border-radius:3px;" +
    "cursor:pointer;",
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

// Text / number boxes and dropdowns that work in the game's HUD (Greyson 2026-12-11: "the dropdowns dont work,
// and i cant type/edit values", in every POG app). Same block in PogControl, PogWeapons and PogGun.
//   * The game keeps every key press for itself unless the page asks for the keyboard: setCEFTyping(true) when a
//     box gets the focus, false when it loses it (what the game's own inputs do: ui/lib/int/beamng-core.js
//     bngLinkInput, ui-vue BngTextInput), through pog_adapter.setTyping. The game sends "CEFTypingLostFocus" when
//     it takes the keyboard back; the box then lets go of the focus too.
//   * While a box is being edited it keeps what was typed: these apps re-render several times a second from live
//     events, and Vue writes the value prop back into the box on every render. Enter or leaving the box commits,
//     Escape puts the old value back.
//   * A native <select> never opens in the game's UI (its list is an OS popup the off-screen browser does not
//     draw), so a dropdown is a button and a list of rows drawn by the app.
const FIELD_STYLE = {
  head: "display:inline-flex;justify-content:space-between;align-items:center;gap:0.4em;min-width:5em;" +
    "padding:0.1em 0.4em;font-weight:700;font-size:0.95em;color:#e2e8f0;background:#1e293b;" +
    "border:1px solid #334155;border-radius:3px;cursor:pointer;text-align:left;",
  list: "display:flex;flex-direction:column;margin-top:2px;background:#0f172a;border:1px solid #475569;" +
    "border-radius:3px;max-height:14em;overflow:auto;",
  overlay: "position:absolute;left:0.4em;right:0.4em;top:1.8em;bottom:0.4em;z-index:20;margin:0;",
  item: "padding:0.2em 0.5em;cursor:pointer;color:#e2e8f0;white-space:nowrap;",
  picked: "background:#2563eb;",
}

function makeFields(lua, ui) {
  const drafts = {}
  let focused = null
  function typing(on) { lua("if pog_adapter then pog_adapter.setTyping(" + (on ? "true" : "false") + ") end") }
  // An <input> (props as for h("input")) that takes the keyboard while focused; commit(text) on Enter or blur.
  function box(id, props, commit) {
    const shown = Object.prototype.hasOwnProperty.call(drafts, id) ? drafts[id] : props.value
    return h("input", Object.assign({}, props, {
      value: shown === undefined || shown === null ? "" : shown,
      style: (props.style || "") + "user-select:text;",
      onFocus: (e) => { focused = e.target; drafts[id] = e.target.value; typing(true) },
      onInput: (e) => { drafts[id] = e.target.value; if (props.onInput) props.onInput(e) },
      onKeydown: (e) => {
        if (e.key === "Enter") e.target.blur()
        if (e.key === "Escape") {
          delete drafts[id]
          e.target.value = props.value === undefined || props.value === null ? "" : props.value
          e.target.blur()
        }
      },
      onBlur: (e) => {
        const had = Object.prototype.hasOwnProperty.call(drafts, id)
        delete drafts[id]
        if (focused === e.target) { focused = null; typing(false) }
        if (had && commit && String(e.target.value) !== String(props.value)) commit(e.target.value)
      },
      onChange: undefined,
    }))
  }
  // A dropdown of { id, label } items: a button showing the current one; a click opens the list (inline, or over
  // the app with opts.overlay); a row picks. One list is open at a time (ui.open holds its id).
  function dropdown(id, items, value, onPick, opts) {
    opts = opts || {}
    const open = ui.open === id
    const cur = items.find((it) => it.id === value)
    const head = h("button", { style: FIELD_STYLE.head + (opts.style || ""), title: opts.title || "",
      onClick: () => { ui.open = open ? null : id } },
    [h("span", cur ? String(cur.label) : String(value === undefined ? "-" : value)), h("span", open ? "▴" : "▾")])
    if (!open) return h("span", { "data-pogdd": "1", style: "display:inline-flex;flex-direction:column;" }, [head])
    const rows = items.map((it) => h("div", {
      style: FIELD_STYLE.item + (it.id === value ? FIELD_STYLE.picked : ""),
      onClick: () => { ui.open = null; if (it.id !== value) onPick(it.id) },
    }, String(it.label)))
    const listStyle = FIELD_STYLE.list + (opts.overlay ? FIELD_STYLE.overlay : "")
    return h("span", { "data-pogdd": "1", style: "display:inline-flex;flex-direction:column;" },
      [head, h("div", { "data-pogdd": "1", style: listStyle }, rows)])
  }
  // For the app root: a press outside any dropdown closes the open one.
  function onRootDown(e) {
    if (ui.open && !(e.target && e.target.closest && e.target.closest("[data-pogdd]"))) ui.open = null
  }
  // The game took the keyboard back ("CEFTypingLostFocus"), or the app goes away: let go of the focus.
  function lost() { if (focused) focused.blur() }
  function release() { if (focused) { focused = null; typing(false) } }
  return { box, dropdown, onRootDown, lost, release }
}

export default defineComponent({
  name: "PogGun",
  setup() {
    const link = connect()
    const st = reactive({ data: null, at: 0, now: Date.now(), note: "", aim: null, aimAt: 0, hits: 0, hitAt: 0,
      crits: 0, critHit: false, shots: null, kick: 0, kickAt: 0, mouseX: 0, mouseY: 0, mouseAt: 0, overGame: true,
      open: null })
    const fields = makeFields((code) => {
      if (!link.engineLua) { st.note = "no engineLua function found"; return }
      try { link.engineLua(code) } catch (e) { st.note = "call failed: " + (e && e.message ? e.message : e) }
    }, st)
    // over the game the event's target is the page itself; anything else is a HUD app or a menu
    function overGame(e) {
      const t = e.target
      return !t || t === document.body || t === document.documentElement || t === document
    }
    function onMouseMove(e) {
      st.mouseX = e.clientX
      st.mouseY = e.clientY
      st.mouseAt = Date.now()
      st.overGame = overGame(e)
      syncPointer()
    }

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
    function onAim(raw) {
      const a = decode(raw)
      if (!a) return
      if (a.hits !== undefined && a.hits !== st.hits) {
        if (st.aim) {
          st.hitAt = Date.now()
          st.critHit = a.crits !== undefined && a.crits !== st.crits
        }
        st.hits = a.hits
      }
      if (a.crits !== undefined) st.crits = a.crits
      if (a.shots !== undefined) {
        if (st.shots !== null && a.shots > st.shots) {
          const n = Date.now()
          st.kick = Math.min(KICK_MAX, kickNow(n) + KICK_PX * (a.shots - st.shots))
          st.kickAt = n
        }
        st.shots = a.shots
      }
      st.aim = a
      st.aimAt = Date.now()
    }
    let timer = null
    onMounted(() => {
      if (link.events) {
        link.events.on(EVENT, onData)
        link.events.on(AIM_EVENT, onAim)
        link.events.on("CEFTypingLostFocus", fields.lost)
      }
      timer = setInterval(() => { st.now = Date.now() }, 33) // smooth kick / settle
      window.addEventListener("mousemove", onMouseMove, { passive: true })
    })
    onBeforeUnmount(() => {
      if (link.events && typeof link.events.off === "function") {
        link.events.off(EVENT, onData)
        link.events.off(AIM_EVENT, onAim)
        link.events.off("CEFTypingLostFocus", fields.lost)
      }
      fields.release()
      if (timer) clearInterval(timer)
      window.removeEventListener("mousemove", onMouseMove)
      pointerHidden(false)
    })

    // while the crosshair is the cursor, hide the page's own arrow under it (put back as soon as it is not)
    let hidPointer = false
    function pointerHidden(on) {
      if (on === hidPointer || !document.body) return
      hidPointer = on
      document.body.style.cursor = on ? "none" : ""
    }
    // the arrow hides only while the crosshair is the pointer (third-person cursor aim) and it is over the game
    function syncPointer() {
      const a = st.aim
      const live = a && a.out && a.cursor && !a.hidden && !a.overUi && Date.now() - st.aimAt <= STALE_AFTER_MS
      pointerHidden(!!live && st.overGame)
    }
    function bar(style) { return h("div", { style: "position:absolute;" + style }) }
    function kickNow(n) { return st.kick * Math.exp(-(n - st.kickAt) / KICK_TAU_MS) }

    // the fixed crosshair (nothing when the gun is away or the aim event went stale)
    function crosshair() {
      const a = st.aim
      syncPointer()
      if (!a || !a.out || a.hidden || a.drawn || st.now - st.aimAt > STALE_AFTER_MS) return null
      const colour = CROSS[a.status] || CROSS.clear
      const halfH = (window.innerHeight || 1080) / 2
      const gap = Math.max(MIN_GAP, Math.min(halfH * 0.5, (Number(a.spread) || 0) * halfH)) + kickNow(Date.now())
      const raise = Math.max(0, Number(a.raise) || 0)
      const half = THICK / 2
      const line = "background:" + colour + ";border-radius:1px;box-shadow:0 0 1px rgba(0,0,0,0.6);"
      const parts = [
        bar(line + "left:" + (-gap - TICK) + "px;top:" + -half + "px;width:" + TICK + "px;height:" + THICK + "px;"),
        bar(line + "left:" + gap + "px;top:" + -half + "px;width:" + TICK + "px;height:" + THICK + "px;"),
        bar(line + "top:" + (-gap - TICK) + "px;left:" + -half + "px;height:" + TICK + "px;width:" + THICK + "px;"),
        bar(line + "top:" + gap + "px;left:" + -half + "px;height:" + TICK + "px;width:" + THICK + "px;"),
      ]
      if (a.dot !== false) {
        parts.push(h("div", { style: "position:absolute;left:" + -DOT_R + "px;top:" + -DOT_R + "px;width:" + DOT_R * 2 +
          "px;height:" + DOT_R * 2 + "px;border-radius:50%;background:" + colour + ";box-shadow:0 0 1px rgba(0,0,0,0.6);" }))
      }
      if (Date.now() - st.hitAt < HIT_MS) {
        const m = "background:" + (st.critHit ? HIT_COLOUR.crit : HIT_COLOUR.hit) + ";width:5px;height:1.5px;"
        const r = gap + TICK + 3
        parts.push(
          bar(m + "left:" + (r * 0.7 - 2.5) + "px;top:" + (r * 0.7) + "px;transform:rotate(45deg);"),
          bar(m + "left:" + (-r * 0.7 - 2.5) + "px;top:" + (-r * 0.7) + "px;transform:rotate(45deg);"),
          bar(m + "left:" + (r * 0.7 - 2.5) + "px;top:" + (-r * 0.7) + "px;transform:rotate(-45deg);"),
          bar(m + "left:" + (-r * 0.7 - 2.5) + "px;top:" + (r * 0.7) + "px;transform:rotate(-45deg);"))
      }
      let label = null
      if (a.reloading !== undefined && a.reloading !== null) label = "RELOAD " + fmt(a.reloading, 1)
      else if (a.ammo !== undefined && a.ammo !== null && a.ammo <= Math.ceil((a.magazine || 1) * 0.25)) {
        label = a.ammo === 0 ? "EMPTY" : String(a.ammo)
      }
      if (label) {
        parts.push(h("div", { style: "position:absolute;left:" + (gap + TICK + 6) + "px;top:" + (gap + 2) + "px;" +
          "font:700 12px monospace;color:" + colour + ";text-shadow:0 0 3px #000;white-space:nowrap;" }, label))
      }
      let where = "left:50%;top:calc(50% - " + (raise * 50) + "vh);"
      if (a.cursor && Number.isFinite(Number(a.cursor.x)) && Number.isFinite(Number(a.cursor.y))) {
        const fresh = st.mouseAt >= st.aimAt - MOUSE_FRESH_MS
        const x = fresh ? st.mouseX : Number(a.cursor.x) * (window.innerWidth || 1920)
        const y = fresh ? st.mouseY : Number(a.cursor.y) * (window.innerHeight || 1080)
        where = "left:" + x + "px;top:" + y + "px;"
      }
      return h("div", { style: "position:fixed;" + where + "width:0;height:0;" +
        "pointer-events:none;z-index:2147483000;" }, parts)
    }

    function withCrosshair(panel) {
      const c = crosshair()
      if (!c) return panel
      if (Teleport) return h("div", { style: "width:100%;height:100%;" }, [panel, h(Teleport, { to: "body" }, [c])])
      return h("div", { style: "width:100%;height:100%;" }, [panel, c])
    }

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
      const TP_VIEW = { cursor: "3rd person, cursor", orbit: "turning camera" }
      const seen = d.mode === "tp" ? (TP_VIEW[d.aimMode] || "3rd person") : (d.mode === "fp" ? "1st person" : "")
      const view = d.onFoot ? "on foot" + (seen ? ", " + seen : "") : seen
      const lof = LOF[d.lineOfFire] || LOF.clear
      const ammo = d.reloading !== undefined && d.reloading !== null
        ? h("span", { style: S.reload }, "RELOAD " + fmt(d.reloading, 1) + " s")
        : h("span", { style: S.ammo }, d.ammo === undefined || d.ammo === null ? "inf" :
          d.ammo + " / " + d.magazine)
      const out = []
      const w = d.wanted
      if (w) {
        const level = Math.max(0, Math.min(MAX_STARS, Number(w.level) || 0))
        const starColour = level === 0 ? "#475569" : (level >= 4 ? "#f87171" : "#facc15")
        out.push(h("div", { style: S.wanted }, [
          h("span", null, [
            h("span", { style: S.stars + "color:" + starColour + ";", title: "Wanted level " + level + " of 5" },
              "\u2605".repeat(level) + "\u2606".repeat(MAX_STARS - level)),
            w.armed ? h("span", { style: S.armed, title: "Police know you are armed" }, "ARMED") : null,
          ]),
          h("span", { style: S.small }, (CHASE_STATE[w.state] || w.state || "") + (w.seen ? ", seen" : "")),
        ]))
      }
      const list = Array.isArray(d.weapons) ? d.weapons : []
      // the list opens over the panel (the panel is too small to push the rest down)
      const picker = list.length > 0
        ? fields.dropdown("weapon", list.map((it) => ({ id: it.id, label: it.label || it.id })), d.weaponId,
          (id) => action("selectWeapon", id), { overlay: true, style: "max-width:11em;",
            title: d.perCar ? "This car keeps the gun you pick" : "Gun" })
        : h("span", { style: S.weapon }, d.weapon || "-")
      out.push(
        h("div", { style: S.top }, [
          h("span", { style: S.weaponRow }, [
            h("button", { style: S.arrow, title: "Previous weapon", onClick: () => action("prevWeapon") }, "\u25C0"),
            picker,
            h("button", { style: S.arrow, title: "Next weapon", onClick: () => action("nextWeapon") }, "\u25B6"),
          ]),
          ammo,
        ]),
        h("div", { style: S.row }, [
          h("span", { style: S.small }, d.out ? (view || "line of fire")
            : (stale ? "stale" : (d.thirdPerson ? "first person only" : "gun put away"))),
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
      )
      if (st.note) out.push(h("div", { style: S.error }, st.note))
      return withCrosshair(h("div", { style: S.root, onMousedown: fields.onRootDown }, out))
    }
  },
})
</script>
