<script>
// POG Weapons: test bench for the bullet system (pog_weapons_main).
// Shows the "PogWeapons" event pushed 4 times a second and calls back with
// pog_weapons_main.uiAction(action, arg) through engineLua.
// Tabs: Test (the gun in your hand and the test weapon of the key bindings, both dropdowns of every weapon; police
// volley, firing squad, holes, debug view, each car's hit model), Tune (every weapons.* setting; saved through
// pog_ui_devtools.set), Hits (last hits with per-surface detail and effects), Perf (costs, counters, errors).
// The camera / mouse test-fire buttons and the "shoot nearest car" turrets were removed 2026-12-11 (Greyson's OK):
// the player's gun (POG Gun) covers them. Choice settings are dropdowns (weapon ids show their names) since
// 2026-12-11.
// Render function, no <template>, same pattern as the M0-proven PogDragyProbe app.
import { defineComponent, h, reactive, onMounted, onBeforeUnmount } from "vue"
import { useBridge } from "@/bridge"

const EVENT = "PogWeapons"
const STALE_AFTER_MS = 2000
const TABS = ["test", "tune", "hits", "perf"]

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
  select: "max-width:14em;padding:0.1em 0.2em;font-weight:700;font-size:1em;color:#e2e8f0;background:#1e293b;" +
    "border:1px solid #334155;border-radius:3px;",
  input: "width:6em;background:#0f172a;color:#e2e8f0;border:1px solid #334155;border-radius:3px;padding:0.1em;",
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
  name: "PogWeapons",
  setup() {
    const link = connect()
    const st = reactive({ data: null, at: 0, now: Date.now(), tab: "test", note: "", open: null })

    const fields = makeFields((code) => lua(code), st)
    function lua(code) {
      if (!link.engineLua) { st.note = "no engineLua function found"; return }
      try { link.engineLua(code) } catch (e) { st.note = "call failed: " + (e && e.message ? e.message : e) }
    }
    function action(name, arg) {
      lua("if pog_weapons_main then pog_weapons_main.uiAction(" + lit(name) + (arg === undefined ? "" : "," + arg) +
        ") end")
    }
    // Through pog_ui_devtools.set so the change is saved (uiAction "set" did not save it); the app is live (the
    // event comes 4 times a second), so no refresh call is needed.
    function set(key, value) {
      lua("if pog_ui_devtools then pog_ui_devtools.set(" + lit(key) + "," + lit(value) + ") end")
    }

    function onData(raw) {
      const d = decode(raw)
      if (!d) return
      st.data = d
      st.at = Date.now()
    }

    let timer = null
    onMounted(() => {
      if (link.events) {
        link.events.on(EVENT, onData)
        link.events.on("CEFTypingLostFocus", fields.lost)
      }
      timer = setInterval(() => { st.now = Date.now() }, 500)
    })
    onBeforeUnmount(() => {
      if (link.events && typeof link.events.off === "function") {
        link.events.off(EVENT, onData)
        link.events.off("CEFTypingLostFocus", fields.lost)
      }
      fields.release()
      if (timer) clearInterval(timer)
    })

    function row(left, right, style) {
      return h("div", { style: S.row + (style || "") }, [h("span", left), h("span", { style: S.mono }, right)])
    }
    function button(label, onClick, extra) {
      return h("button", { style: S.btn + (extra || ""), onClick }, label)
    }

    function isSquad(s) { return String(s.key).indexOf("weapons.squad") === 0 }

    // A dropdown of { id, label } items (drawn by the app: a native <select> does not open in the game's UI);
    // onPick gets the chosen id. key tells the dropdowns apart (one open at a time).
    function dropdown(key, items, value, onPick, title) {
      return fields.dropdown(key, items.map((it) => ({ id: it.id, label: it.label || it.id })), value, onPick,
        { title })
    }
    // Weapon ids show their names (e.g. "Glock 19 (9mm)") in every dropdown.
    function weaponLabels(d) {
      const out = {}
      list(d.weapons).forEach((w) => { out[w.id] = w.label })
      return out
    }

    // One setting with its control: on/off button, dropdown for a choice, or a number box.
    function settingRow(s, label, labels) {
      let control
      if (s.type === "boolean") {
        control = button(s.value ? "on" : "off", () => set(s.key, !s.value), s.value ? S.on : "")
      } else if (s.type === "enum") {
        const names = labels || {}
        control = dropdown(s.key, list(s.values).map((v) => ({ id: v, label: names[v] || String(v) })), s.value,
          (v) => set(s.key, v), s.description)
      } else {
        control = fields.box(s.key, { type: "number", style: S.input, value: s.value, min: s.min, max: s.max,
          step: s.type === "integer" ? 1 : "any" }, (text) => {
          const n = Number(text)
          if (text !== "" && Number.isFinite(n)) set(s.key, s.type === "integer" ? Math.round(n) : n)
        })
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
      const names = weaponLabels(d)
      Object.keys(SQUAD_LABELS).forEach((k) => {
        if (byKey[k]) out.push(settingRow(byKey[k], SQUAD_LABELS[k], names))
      })
      out.push(h("div", [
        button("Fire squad", () => action("firingSquad"), S.hot),
        button("Stop squad", () => action("stopSquad")),
      ]))
      return out
    }

    // Sound (pog_weapons_audio, Greyson 2026-12-11): loudness, ringing ears, muzzle light, where world sounds come
    // from, and the sound direction test.
    const SOUND_LABELS = {
      "weapons.shotVolume": "gunshots outside", "weapons.cabinShotVolume": "your gunshot inside the car",
      "weapons.fxVolume": "hits and cracks", "weapons.handlingVolume": "reloads, cases, dry trigger",
      "weapons.earRing": "ringing ears", "weapons.earRingStrength": "ringing strength",
      "weapons.soundDelay": "far shots heard late", "weapons.muzzleLight": "muzzle light at night",
      "weapons.muzzleLightBrightness": "muzzle light brightness", "weapons.worldSound": "world sounds placed by",
    }
    function isSound(s) { return Object.prototype.hasOwnProperty.call(SOUND_LABELS, s.key) }
    function soundSection(d) {
      const out = [h("div", { style: S.head }, "sound")]
      const byKey = {}
      list(d.settings).filter(isSound).forEach((s) => { byKey[s.key] = s })
      Object.keys(SOUND_LABELS).forEach((k) => {
        if (byKey[k]) out.push(settingRow(byKey[k], SOUND_LABELS[k]))
      })
      out.push(h("div", [
        button("Sound direction test",
          () => lua("if pog_weapons_audio then pog_weapons_audio.soundDirectionTest() end")),
      ]))
      out.push(h("div", { style: S.small }, "Three gunshots 15 m to your left, one per way of placing sounds "
        + "(ui, channel3d, emitter): which came from the left?"))
      return out
    }

    function testTab(d) {
      const out = []
      out.push(h("div", { style: S.head }, "police rounds on my car"))
      out.push(h("div", [
        button("Police volley at my car (10 rifle rounds)", () => action("policeTest", "10"), S.hot),
      ]))
      squadSection(d).forEach((x) => out.push(x))
      soundSection(d).forEach((x) => out.push(x))
      out.push(h("div", [
        button("Clear holes", () => action("clearHoles")),
        button("Debug view " + (setting(d, "weapons.debug") ? "on" : "off"), () => action("toggleDebug"),
          setting(d, "weapons.debug") ? S.on : ""),
        button("Inspect my car", () => action("describe")),
      ]))
      const weapons = list(d.weapons)
      if (d.gunWeapon) {
        out.push(h("div", { style: S.head }, "your gun (in your hand)"))
        out.push(h("div", { style: S.row }, [h("span", "any weapon"),
          dropdown("gunWeapon", weapons, d.gunWeapon, (id) => lua("if pog_weapons_gun then pog_weapons_gun.selectWeapon(" +
            lit(id) + ") end"), "The gun in your hand: street, police or test guns")]))
      }
      out.push(h("div", { style: S.head }, "test weapon (key binding \"POG: fire test weapon\")"))
      out.push(h("div", { style: S.row }, [h("span", "weapon"),
        dropdown("testWeapon", weapons, d.weapon, (id) => set("weapons.weapon", id), "The weapon the test key fires")]))
      const w = weapons.find((x) => x.id === d.weapon)
      if (w) {
        out.push(row(w.round || "", fmt(w.speed, 0) + " m/s " + fmt(w.energy, 0) + " J" +
          (w.pellets > 1 ? " x" + w.pellets : "") + (w.auto ? " auto" : ""), S.small))
      }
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
      // the firing squad and sound settings live on the Test tab
      list(d.settings).filter((s) => !isSquad(s) && !isSound(s)).forEach((s) => {
        out.push(settingRow(s, s.key.replace("weapons.", ""), weaponLabels(d)))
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
      const body = st.tab === "test" ? testTab(d) : st.tab === "tune" ? tuneTab(d) : st.tab === "hits" ? hitsTab(d)
        : perfTab(d)
      return h("div", { style: S.root, onMousedown: fields.onRootDown }, out.concat(body))
    }
  },
})
</script>
