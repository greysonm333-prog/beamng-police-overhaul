<script>
// POG Control: the mod's hub (Greyson 2026-12-11 audit). Three tabs:
//   Home     - mod on/off, 3D markers, Dragy unit, self-test, status report, the perf recorder, failures.
//              Shows "PogState" (every second from pog_core_main) and "PogPanel" (pog_ui_panel.request()).
//   Settings - every setting of the mod, grouped, changed ones marked, search, reset one / reset group
//              ("PogDevSettings" from pog_ui_devtools.settingsRequest; changes go through pog_ui_devtools.set,
//              which saves them).
//   Tools    - every test button, grouped ("PogDevTools" from pog_ui_devtools.toolsRequest; run(id)).
// The panel keeps working while the mod is switched off: core main, the config and devtools stay loaded.
// Render function, no <template>, same pattern as the M0-proven PogDragyProbe app.
import { defineComponent, h, reactive, onMounted, onBeforeUnmount } from "vue"
import { useBridge } from "@/bridge"

const STATE = "PogState"
const PANEL = "PogPanel"
const SELFTEST = "PogSelfTest"
const SETTINGS = "PogDevSettings"
const TOOLS = "PogDevTools"
const TABS = [["home", "Home"], ["settings", "Settings"], ["tools", "Tools"]]
const SELFTEST_MAX_FAILED = 6 // failed checks listed in the panel; the report file has all of them
const STALE_MS = 3000
const TICK_MS = 500
const TOOLS_REFRESH_MS = 2000 // the Tools tab refreshes labels (perf recording, officer on foot) this often
const REQUEST = "if pog_ui_panel then pog_ui_panel.request() end"
const SELFTEST_REQUEST = "if pog_selftest_main then pog_selftest_main.pushUi() end"
const TOOLS_REQUEST = "if pog_ui_devtools then pog_ui_devtools.toolsRequest() end"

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
    "color:#e2e8f0;font-family:sans-serif;font-size:13px;border-radius:6px;overflow:auto;" +
    "pointer-events:auto;user-select:none;",
  title: "font-size:0.75em;font-weight:700;letter-spacing:0.08em;color:#94a3b8;display:flex;" +
    "justify-content:space-between;margin-bottom:0.4em;",
  tabs: "display:flex;gap:0.3em;margin-bottom:0.5em;",
  tab: "flex:1;padding:0.25em;border:none;border-radius:4px;cursor:pointer;font-weight:700;color:#f1f5f9;",
  chips: "display:flex;flex-wrap:wrap;gap:0.25em;margin-bottom:0.4em;",
  chip: "padding:0.15em 0.5em;border:none;border-radius:10px;cursor:pointer;font-size:0.82em;color:#f1f5f9;",
  head: "color:#7dd3fc;margin-top:0.6em;font-weight:700;font-size:0.85em;",
  small: "font-size:0.8em;color:#94a3b8;margin:0.2em 0;",
  desc: "font-size:0.75em;color:#64748b;margin:0 0 0.3em;",
  row: "display:flex;justify-content:space-between;align-items:center;gap:0.5em;margin:0.25em 0;",
  grid: "display:grid;grid-template-columns:1fr 1fr;gap:0.3em;margin:0.3em 0;",
  button: "padding:0.25em 0.6em;font-size:0.88em;font-weight:700;color:#f1f5f9;border:none;border-radius:4px;" +
    "cursor:pointer;min-width:4em;background:#475569;",
  tool: "padding:0.35em 0.4em;font-size:0.85em;font-weight:700;color:#f1f5f9;border:none;border-radius:4px;" +
    "cursor:pointer;background:#334155;text-align:center;",
  input: "width:6.5em;background:#0f172a;color:#e2e8f0;border:1px solid #334155;border-radius:3px;padding:0.1em;",
  search: "flex:1;background:#0f172a;color:#e2e8f0;border:1px solid #334155;border-radius:3px;padding:0.2em;",
  select: "max-width:9em;background:#0f172a;color:#e2e8f0;border:1px solid #334155;border-radius:3px;",
  reset: "padding:0 0.35em;margin-left:0.3em;border:none;border-radius:3px;cursor:pointer;background:#1e293b;" +
    "color:#fbbf24;font-weight:700;",
  error: "font-size:0.78em;color:#f87171;",
  ok: "font-size:0.78em;color:#4ade80;",
  dot: "color:#fbbf24;margin-right:0.25em;",
}
const GREEN = "#16a34a"
const BLUE = "#2563eb"
const AMBER = "#b45309"
const RED = "#b91c1c"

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
  name: "PogControl",
  setup() {
    const link = connect()
    const st = reactive({
      tab: "home", state: null, panel: null, test: null, at: 0, now: Date.now(), note: "",
      settings: null, tools: null, open: null, slide: null, group: "", search: "", changedOnly: false, descriptions: false, toolsAt: 0,
    })

    function lua(code) {
      if (!link.engineLua) { st.note = "no engineLua function found"; return }
      try { link.engineLua(code) } catch (e) { st.note = "call failed: " + (e && e.message ? e.message : e) }
    }
    const fields = makeFields(lua, st)
    function request() { lua(REQUEST) }
    function settingsRequest() {
      lua("if pog_ui_devtools then pog_ui_devtools.settingsRequest({group=" + lit(st.group) + ",search=" +
        lit(st.search) + ",changedOnly=" + lit(st.changedOnly) + "}) end")
    }
    function toolsRequest() { st.toolsAt = Date.now(); lua(TOOLS_REQUEST) }

    const on = {
      [STATE]: (raw) => { const d = decode(raw); if (d) { st.state = d; st.at = Date.now() } },
      [PANEL]: (raw) => { const d = decode(raw); if (d) st.panel = d },
      [SELFTEST]: (raw) => { const d = decode(raw); if (d) st.test = d },
      [SETTINGS]: (raw) => {
        const d = decode(raw)
        if (!d) return
        st.settings = d
        st.slide = null // the saved value is in; the slider shows it again
        if (!st.group && d.group) st.group = d.group
      },
      [TOOLS]: (raw) => { const d = decode(raw); if (d) st.tools = d },
    }

    function selfTest() {
      const running = st.test && st.test.running
      lua(running ? "if pog_selftest_main then pog_selftest_main.abort() end"
        : "if pog_selftest_main then pog_selftest_main.run() end")
      lua(SELFTEST_REQUEST)
    }
    function act(code) { lua(code); request() }
    function runTool(id) {
      lua("if pog_ui_devtools then pog_ui_devtools.run(" + lit(id) + ") end")
      request()
    }
    function setValue(key, value) {
      lua("if pog_ui_devtools then pog_ui_devtools.set(" + lit(key) + "," + lit(value) + ") end")
      settingsRequest()
      request()
    }
    function resetKey(key) {
      lua("if pog_ui_devtools then pog_ui_devtools.reset(" + lit(key) + ") end")
      settingsRequest()
    }
    function resetGroup() {
      lua("if pog_ui_devtools then pog_ui_devtools.resetGroup(" + lit(st.search ? "all" : st.group) + ") end")
      settingsRequest()
    }
    function openTab(tab) {
      st.tab = tab
      if (tab === "settings") settingsRequest()
      if (tab === "tools") toolsRequest()
      if (tab === "home") request()
    }

    let timer = null
    onMounted(() => {
      if (link.events) {
        Object.keys(on).forEach((k) => link.events.on(k, on[k]))
        link.events.on("CEFTypingLostFocus", fields.lost)
      }
      request()
      lua(SELFTEST_REQUEST)
      toolsRequest()
      timer = setInterval(() => {
        st.now = Date.now()
        if (st.now - st.at > STALE_MS) request()
        if (st.tab === "tools" && st.now - st.toolsAt > TOOLS_REFRESH_MS) toolsRequest()
      }, TICK_MS)
    })
    onBeforeUnmount(() => {
      if (link.events && typeof link.events.off === "function") {
        Object.keys(on).forEach((k) => link.events.off(k, on[k]))
        link.events.off("CEFTypingLostFocus", fields.lost)
      }
      fields.release()
      if (timer) clearInterval(timer)
    })

    function button(label, colour, onClick, title) {
      return h("button", { style: S.button + "background:" + colour + ";", onClick, title: title || "" }, label)
    }
    function toggle(label, value, code, title) {
      return h("div", { style: S.row, title: title || "" }, [
        h("span", label), button(value ? "ON" : "OFF", value ? GREEN : "#475569", () => act(code)),
      ])
    }

    // Home -------------------------------------------------------------------------------------------
    function home(s) {
      const out = []
      out.push(h("div", { style: S.small },
        (st.panel && st.panel.summary ? st.panel.summary : (s.enabled === false ? "Mod is switched off" : "Waiting...")) +
        (s.level ? "  |  " + s.level : "")))
      const enabled = s.enabled !== false
      const kmh = s.dragyUnit === "kmh"
      out.push(toggle("Mod", enabled, "pog_core_main.setEnabled(" + (enabled ? "false" : "true") + ")",
        "Off restores vanilla police and removes our police cars"))
      out.push(toggle("3D markers over police cars", s.debugOverlay === true,
        "pog_core_main.setDebugOverlay(" + (s.debugOverlay === true ? "false" : "true") + ")",
        "Marker, label and target line over each police car (the numbers are in POG Debug)"))
      out.push(h("div", { style: S.row }, [
        h("span", "Dragy unit"),
        button(kmh ? "km/h" : "mph", BLUE,
          () => act("pog_core_main.setSetting('dragy.primaryUnit', '" + (kmh ? "mph" : "kmh") + "')")),
      ]))
      const t = st.test || {}
      out.push(h("div", { style: S.row }, [
        h("span", "Self-test"), button(t.running ? "Stop" : "Run", t.running ? AMBER : BLUE, selfTest),
      ]))
      if (t.running && t.step) {
        out.push(h("div", { style: S.small }, Math.round((t.progress || 0) * 100) + "%  " + t.step))
      } else if (t.summary) {
        out.push(h("div", { style: t.ok ? S.ok : S.error }, t.summary))
      }
      if (!t.running && Array.isArray(t.failed)) {
        t.failed.slice(0, SELFTEST_MAX_FAILED).forEach((f) => out.push(
          h("div", { style: S.error }, (f.title || f.id) + ": " + (f.detail || ""))))
      }
      out.push(h("div", { style: S.row }, [
        h("span", "Status report"),
        button("Save", "#475569", () => runTool("reports.status"), "settings/pog/status.json"),
      ]))
      const perf = findTool("reports.perf")
      if (perf) {
        out.push(h("div", { style: S.row, title: perf.hint || "" }, [
          h("span", "Perf recording"),
          button(perf.on ? "Stop" : "Start", perf.on ? GREEN : "#475569", () => { runTool("reports.perf") }),
        ]))
      }
      out.push(h("div", { style: S.small }, "Settings: every option of the mod. Tools: every test button."))
      if (s.failures && typeof s.failures === "object") {
        out.push(h("div", { style: S.head }, "subsystem failures"))
        Object.keys(s.failures).forEach((k) => out.push(h("div", { style: S.error }, k + ": " + s.failures[k])))
      }
      return out
    }

    function findTool(id) {
      for (const grp of list(st.tools && st.tools.groups)) {
        for (const t of list(grp.tools)) if (t.id === id) return t
      }
      return null
    }

    // Settings ---------------------------------------------------------------------------------------
    function control(r) {
      if (r.type === "boolean") {
        return button(r.value ? "on" : "off", r.value ? GREEN : "#475569", () => setValue(r.key, !r.value))
      }
      if (r.type === "enum") {
        return fields.dropdown("set:" + r.key, list(r.values).map((v) => ({ id: v, label: String(v) })), r.value,
          (v) => setValue(r.key, v))
      }
      if (r.type === "string") {
        return fields.box("set:" + r.key, { type: "text", style: S.input, value: r.value },
          (text) => setValue(r.key, String(text)))
      }
      if (r.slider) {
        // Dragging moves the thumb and the label (kept in st.slide, so the live re-renders do not snap the thumb
        // back); the value is set when the slider is let go (one save, one event).
        const shown = st.slide && st.slide.key === r.key ? st.slide.value : r.value
        const label = h("span", { style: "min-width:34px;text-align:right;margin-left:6px;" }, String(shown))
        return h("span", { style: "display:flex;align-items:center;" }, [
          h("input", { type: "range", min: r.min, max: r.max, step: r.type === "integer" ? 1 : "any", value: shown,
            style: "width:110px;",
            onInput: (e) => { st.slide = { key: r.key, value: e.target.value } },
            onChange: (e) => {
              st.slide = { key: r.key, value: e.target.value }
              const n = Number(e.target.value)
              if (Number.isFinite(n)) setValue(r.key, r.type === "integer" ? Math.round(n) : n)
            } }),
          label])
      }
      return fields.box("set:" + r.key, { type: "number", style: S.input, value: r.value, min: r.min, max: r.max,
        step: r.type === "integer" ? 1 : "any" }, (text) => {
        const n = Number(text)
        if (text !== "" && Number.isFinite(n)) setValue(r.key, r.type === "integer" ? Math.round(n) : n)
      })
    }

    function settingRow(r) {
      const range = (r.min !== undefined || r.max !== undefined) ? "  [" + (r.min !== undefined ? r.min : "") + " .. " +
        (r.max !== undefined ? r.max : "") + "]" : ""
      const title = r.key + range + "\ndefault: " + r.default + (r.description ? "\n" + r.description : "")
      const out = [h("div", { style: S.row, title }, [
        h("span", [r.changed ? h("span", { style: S.dot }, "●") : null, r.name]),
        h("span", { style: "display:flex;align-items:center;" }, [
          control(r),
          r.changed ? h("button", { style: S.reset, title: "Back to " + r.default, onClick: () => resetKey(r.key) },
            "↺") : null,
        ]),
      ])]
      if (st.descriptions && r.description) out.push(h("div", { style: S.desc }, r.description))
      return out
    }

    function settings() {
      const d = st.settings
      const out = []
      if (!d) {
        out.push(h("div", { style: S.small }, "Loading settings..."))
        return out
      }
      out.push(h("div", { style: S.chips }, list(d.groups).map((grp) => h("button", {
        style: S.chip + "background:" + (grp.id === st.group && !st.search ? BLUE : "#1e293b") + ";",
        title: grp.count + " settings" + (grp.changed ? ", " + grp.changed + " changed" : ""),
        onClick: () => { st.group = grp.id; st.search = ""; settingsRequest() },
      }, grp.label + (grp.changed ? " ●" + grp.changed : "")))))
      out.push(h("div", { style: S.row }, [
        fields.box("search", { type: "text", style: S.search, placeholder: "Search all " + (d.total || "") + " settings",
          value: st.search, onInput: (e) => { st.search = e.target.value; settingsRequest() } }),
      ]))
      out.push(h("div", { style: S.row }, [
        button(st.changedOnly ? "Changed only" : "All", st.changedOnly ? AMBER : "#475569",
          () => { st.changedOnly = !st.changedOnly; settingsRequest() }, "Show only settings that differ from default"),
        button(st.descriptions ? "Hide help" : "Show help", "#475569", () => { st.descriptions = !st.descriptions }),
        button("Reset " + (st.search ? "found" : "tab"), RED, resetGroup, "Every changed setting shown here to default"),
      ]))
      if (d.note) out.push(h("div", { style: S.error }, d.note))
      const rows = list(d.rows)
      if (!rows.length) out.push(h("div", { style: S.small }, st.changedOnly ? "Nothing changed here." : "No match."))
      rows.forEach((r) => settingRow(r).forEach((x) => out.push(x)))
      out.push(h("div", { style: S.desc }, (d.changed || 0) + " of " + (d.total || 0) +
        " settings differ from default. Hover a name for its key, range and default."))
      return out
    }

    // Tools ------------------------------------------------------------------------------------------
    function tools() {
      const d = st.tools
      const out = []
      if (!d) {
        out.push(h("div", { style: S.small }, "Loading tools..."))
        return out
      }
      if (d.running === false) out.push(h("div", { style: S.error }, "The mod is off: most tools need it on."))
      const last = d.last
      if (last) {
        out.push(h("div", { style: last.ok ? S.ok : S.error },
          (last.ok ? "Done: " : "Failed: ") + last.label + (last.note ? " (" + last.note + ")" : "") +
          (last.age ? ", " + last.age + " s ago" : "")))
      }
      list(d.groups).forEach((grp) => {
        out.push(h("div", { style: S.head }, grp.label))
        out.push(h("div", { style: S.grid }, list(grp.tools).map((t) => h("button", {
          style: S.tool + (t.on ? "background:" + GREEN + ";" : (t.danger ? "background:" + RED + ";" : "")),
          title: t.hint || "", onClick: () => runTool(t.id),
        }, t.label))))
      })
      out.push(h("div", { style: S.desc }, "Hover a button for what it does. Key binding for marks: Options > " +
        "Controls > Gameplay > \"POG dev: mark this moment\"."))
      return out
    }

    return () => {
      const s = Object.assign({}, st.panel || {}, st.state || {})
      const stale = st.state && st.now - st.at > STALE_MS
      const out = [h("div", { style: S.title }, [
        h("span", "POG CONTROL"),
        h("span", s.version ? "v" + s.version : (stale ? "no data" : "...")),
      ])]
      out.push(h("div", { style: S.tabs }, TABS.map(([id, label]) => h("button", {
        style: S.tab + (st.tab === id ? "background:" + BLUE + ";" : "background:#1e293b;"),
        onClick: () => openTab(id),
      }, label))))
      const body = st.tab === "settings" ? settings() : (st.tab === "tools" ? tools() : home(s))
      body.forEach((x) => out.push(x))
      if (st.note) out.push(h("div", { style: S.error }, st.note))
      return h("div", { style: S.root, onMousedown: fields.onRootDown }, out)
    }
  },
})
</script>
