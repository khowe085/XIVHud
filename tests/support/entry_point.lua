--[[ Boots src/XIVHud.lua itself, under a fake Windower.

     The entry point is the one file that reads Windower globals, so until now
     nothing here ran it -- tests/sources_spec.lua only proves it compiles. But
     its `incoming chunk` handler now carries a decision (which ids are
     pre-parsed, and with which parser) that no component spec can see, so the
     wiring needs coverage of its own.

     The trick is Lua 5.1's setfenv: the chunk is loaded, given an environment
     whose `windower`, `io` and `require` are ours, and run. Assignments the
     addon makes to globals (texts, images, res, packets) land in that
     environment rather than in _G, so nothing leaks between specs.

     WHAT IS FAKED, AND WHERE IT DIVERGES FROM THE CLIENT -- this is the entry
     point's first behavioural coverage, and a fake that quietly asserts a
     fiction is worse than no coverage at all:

       - `windower.register_event` only records the handler and hands back an
         id. The real one also decides the ORDER handlers run in and can be
         unregistered mid-event; nothing about ordering is testable from here.
       - `windower.packets.parse_action` returns whatever the spec sets. The
         real one decodes 0x028 into a category/param/targets tree, and what
         it does with a packet it cannot read is not something this container
         can establish -- so `action_raises` covers the throw the entry point
         already pcalls against.
       - `packets.parse` likewise returns a marker table, not a decoded
         packet: what the pre-parse is asserted on is WHICH ids reach WHICH
         parser, never the decode itself (partylist_packets_spec owns that).
       - `packets.new` and `packets.build` hand back what they were asked for
         and a marker string. The real ones fill a packet's fields in by label
         and pack them, and a label the library does not know is silently a
         zero. The labels 0x058 takes are the library's own, which nothing
         here can check, so lib/actionbar/assist checks the built bytes
         before it injects them.
       - `io` is in memory. The addon traces every load step to load.log, and
         a spec must not put that on disk. A handle's `seek` answers "end"
         alone, with the size the file would have; a real one answers every
         whence, and on a text-mode file in Windows its figure is the C
         library's, which nothing here can establish.
       - `_LuaXInput`, the gamepad bridge's native module, never loads unless
         a spec hands one in as `options.xinput`, so the bridge boots
         unavailable by default. `package` is the entry point's own, so the
         `cpath` it extends is not the one busted itself runs on.
       - lib/core and every component factory are stubs, so this exercises the
         wiring alone: what the entry point registers, what it builds each ctx
         out of, and what it dispatches. Component behaviour belongs in the
         component's own spec.
       - lib/guard and components/partylist/packets are the REAL modules: both
         are pure, and the guard's wrapping is part of what a handler does.

     The addon is booted as a fully working install: no safe_mode file, every
     library present. A spec wanting a degraded one passes `options`. ]]

local M = {}

local ENTRY_POINT = "src/XIVHud.lua"

-- The Windower libraries the addon require()s, and the internal modules it is
-- not this harness's job to exercise. Anything not named here falls through to
-- the real require.
local function build_stubs(boot, options)
  local function component(name)
    return function(ctx)
      boot.ctxs[name] = ctx
      boot.built[#boot.built + 1] = name
      return { name = ctx.name or name }
    end
  end

  local stubs = {
    texts = {
      new = function()
        return {}
      end,
    },
    images = {
      new = function()
        return {}
      end,
    },
    resources = { spells = {}, monster_abilities = {} },
    packets = {
      parse = function(direction, data)
        boot.parsed_packets[#boot.parsed_packets + 1] = { direction = direction, data = data }
        -- The library throws on bytes it cannot read; `parse_raises` stands
        -- in for that.
        if boot.parse_raises then
          error("cannot parse " .. tostring(data))
        end
        return boot.parse_answer or { packet = data }
      end,
      -- A packet here is only what it was asked for, and `build` a marker.
      new = function(direction, id, values)
        local packet = { direction = direction, id = id, values = values }
        boot.packets_made[#boot.packets_made + 1] = packet
        return packet
      end,
      build = function(packet)
        return ("built %s 0x%03X"):format(packet.direction, packet.id)
      end,
    },
    extdata = {
      decode = function()
        return nil
      end,
    },
    ["lib/core"] = function(deps)
      boot.core_deps = deps
      return boot.core
    end,
    -- The action service: its deps are recorded, and the instance records
    -- every call the entry point makes on it.
    ["lib/actionbar/service"] = function(deps)
      boot.service_deps = deps
      local service = {}
      for _, name in ipairs({
        "tick",
        "on_chunk",
        "on_outgoing",
        "on_text",
        "on_status",
        "on_job_change",
        "on_ipc",
        "on_logout",
        "on_unload",
      }) do
        service[name] = function(...)
          boot.service_calls[#boot.service_calls + 1] = { name = name, n = select("#", ...), ... }
        end
      end
      -- The bind-time check, refusing only the type `nope`, which is the one
      -- type it does not know.
      service.actions = {
        validate = function(record)
          if record.type == "nope" then
            return nil, "unknown action type: nope"
          end
          return true
        end,
        is_type = function(kind)
          return kind ~= "nope"
        end,
      }
      -- The tier walk's answer for a binding's spell: nothing is under Fire.
      service.spell_tier = {
        has_lower = function(record)
          return record.type == "ma" and record.action ~= "Fire"
        end,
      }
      boot.service = service
      return service
    end,
    ["components/parambar/parambar"] = component("parambar"),
    ["components/partylist/partylist"] = component("partylist"),
    ["components/statusbar/statusbar"] = component("statusbar"),
    ["components/giltracker/giltracker"] = component("giltracker"),
    ["components/equipviewer/equipviewer"] = component("equipviewer"),
    ["components/targetbar/targetbar"] = component("targetbar"),
    ["components/crossbar/crossbar"] = component("crossbar"),
    ["components/hotbar/hotbar"] = component("hotbar"),
    ["components/skillchain/skillchain"] = component("skillchain"),
    ["components/speedcheck/speedcheck"] = component("speedcheck"),
    ["components/expbar/expbar"] = component("expbar"),
    ["components/invtracker/invtracker"] = component("invtracker"),
  }

  for name, failure in pairs(options.require_fails or {}) do
    stubs[name] = nil
    boot.require_fails[name] = failure
  end

  -- The native module: whatever a spec hands in, and otherwise the load
  -- failure an addon without its DLL meets.
  if options.xinput ~= nil then
    stubs._LuaXInput = options.xinput
  elseif boot.require_fails._LuaXInput == nil then
    boot.require_fails._LuaXInput = "module '_LuaXInput' not found"
  end

  return stubs
end

-- In-memory io. Only the calls the load path makes are supported: the trace
-- writes, the safe_mode probe, read_file and debug.log's size at its end.
local function build_io(boot)
  local function handle(path, mode)
    local buffer = {}
    return {
      write = function(_, text)
        buffer[#buffer + 1] = text
      end,
      read = function()
        return boot.files[path]
      end,
      -- Only "end" answers: the size the file would have, what is stored plus
      -- what this handle holds, since writes land at close.
      seek = function(_, whence)
        if whence ~= "end" then
          return nil
        end
        local stored = (not mode:find("w")) and boot.files[path] or ""
        return #(stored or "") + #table.concat(buffer)
      end,
      close = function()
        if mode:find("w") or mode:find("a") then
          local existing = (mode:find("a") and boot.files[path]) or ""
          boot.files[path] = existing .. table.concat(buffer)
        end
      end,
    }
  end

  return {
    open = function(path, mode)
      mode = mode or "r"
      boot.opens[#boot.opens + 1] = { path = path, mode = mode }
      if mode:find("r") and boot.files[path] == nil then
        return nil, path .. ": No such file or directory"
      end
      return handle(path, mode)
    end,
  }
end

local function build_windower(boot)
  return {
    addon_path = boot.addon_path,
    windower_path = "Windower4/",
    ffxi_path = "FFXI/",
    pol_path = "POL/",
    register_event = function(name, handler)
      boot.handlers[name] = handler
      boot.registrations[#boot.registrations + 1] = name
      return #boot.registrations
    end,
    unregister_event = function(id)
      boot.unregistered[#boot.unregistered + 1] = id
    end,
    add_to_chat = function(_, message)
      boot.chat[#boot.chat + 1] = message
    end,
    dir_exists = function()
      return true
    end,
    create_dir = function()
      return true
    end,
    get_dir = function()
      return {}
    end,
    get_windower_settings = function()
      return { ui_x_res = 1920, ui_y_res = 1080 }
    end,
    send_command = function(command)
      boot.commands[#boot.commands + 1] = command
    end,
    -- Focused unless a spec sets `boot.focused = false`.
    has_focus = function()
      return boot.focused ~= false
    end,
    send_ipc_message = function() end,
    -- Core API, not a library: available even when resources/packets did not
    -- load, which is why the action packet can be parsed at all in that case.
    packets = {
      parse_action = function(data)
        boot.action_parses[#boot.action_parses + 1] = data
        if boot.action_raises then
          error("cannot read that packet")
        end
        return boot.action
      end,
      --[[ The client answers (data, timestamp); the addon passes on the data
           alone. `boot.last_incoming_raises` stands in for a client where
           windower.packets is not there at all, which is the case the pcall
           around it exists for. ]]
      last_incoming = function(id)
        boot.last_incoming_asked[#boot.last_incoming_asked + 1] = id
        if boot.last_incoming_raises then
          error("no such packet table")
        end
        return boot.last_incoming[id], 12345
      end,
      inject_incoming = function(id, payload)
        boot.injections[#boot.injections + 1] = { id = id, payload = payload }
      end,
    },
    --[[ The five reads the player service caches are counted, because how many
         of them reach the client is exactly what that service is for and is
         invisible from any component spec. ]]
    ffxi = {
      get_player = function()
        boot.client_calls.player = boot.client_calls.player + 1
        return boot.player
      end,
      get_mob_by_target = function(...)
        boot.client_calls.mob = boot.client_calls.mob + 1
        return boot.mobs[(...)]
      end,
      -- Its own table, so an id read wired to the token read answers nothing.
      get_mob_by_id = function(id)
        boot.client_calls.mob = boot.client_calls.mob + 1
        return boot.mobs_by_id[id]
      end,
      -- Uncounted: only an assist press made while engaged asks either.
      get_mob_by_name = function(name)
        return boot.mobs_by_name[name]
      end,
      get_mob_by_index = function(index)
        return boot.mobs_by_index[index]
      end,
      get_mob_array = function()
        return boot.mobs
      end,
      get_party = function()
        boot.client_calls.party = boot.client_calls.party + 1
        return boot.party
      end,
      get_info = function()
        boot.client_calls.info = boot.client_calls.info + 1
        return { logged_in = boot.logged_in, chat_open = boot.chat_open == true }
      end,
      -- Every call is recorded with its arguments: get_items(bag) answers one
      -- bag and get_items() the lot, and which of the two a component is wired
      -- to is not visible from its own spec.
      get_items = function(...)
        boot.item_reads[#boot.item_reads + 1] = { ... }
        return boot.items
      end,
      get_spell_recasts = function()
        return {}
      end,
      get_ability_recasts = function()
        return {}
      end,
      get_key_items = function()
        return {}
      end,
      get_spells = function()
        return {}
      end,
      get_abilities = function()
        return {}
      end,
      set_equip = function() end,
      get_item = function(...)
        boot.item_moves[#boot.item_moves + 1] = { ... }
      end,
    },
  }
end

local function build_core(boot)
  local core = {}

  function core.register(widget)
    boot.registered[#boot.registered + 1] = widget.name
  end

  -- Every argument is kept, `n` included: whether the fourth one is nil or
  -- absent is exactly what the pre-parse specs turn on.
  function core.dispatch(event, ...)
    boot.dispatches[#boot.dispatches + 1] = { event = event, n = select("#", ...), ... }
  end

  --[[ Stands in for a component reading the target during its per-frame update.
       What that buys a spec is the ordering of `begin_frame` against
       `core.on_prerender`: a component must never see the memo a key press
       filled during the previous frame. `prerender_raises` stands in for a
       component throwing in its frame tick. ]]
  function core.on_prerender()
    boot.prerenders = boot.prerenders + 1
    if boot.prerender_raises then
      error("prerender failed", 0)
    end
    local component = boot.ctxs.targetbar
    if component ~= nil and component.get_mob_by_target ~= nil then
      boot.prerender_targets[#boot.prerender_targets + 1] = component.get_mob_by_target("t")
    end
  end

  function core.wants_keyboard()
    return false
  end

  -- Every behaviour works unless a spec names the ones that do in
  -- `boot.known_behaviors`.
  function core.behavior_check(value)
    if boot.known_behaviors == nil or boot.known_behaviors[value] == true then
      return true
    end
    return nil, "no behavior " .. tostring(value)
  end

  -- lib/behaviors' own reading: a component's behaviour is `<component>.<name>`.
  function core.behavior_is_component(value)
    return type(value) == "string" and value:find(".", 1, true) ~= nil
  end

  -- The bridge's machine-wide settings: a spec sets `boot.gamepad_config`.
  function core.gamepad_config()
    return boot.gamepad_config
  end

  -- `pump_raises` stands in for a component throwing on a pad's key.
  function core.pump_gamepad()
    boot.pumps = boot.pumps + 1
    if boot.pump_raises then
      error("pump failed", 0)
    end
  end

  function core.release_gamepad()
    boot.pad_releases = boot.pad_releases + 1
  end

  -- `keyboard_raises` stands in for a component throwing on a key.
  function core.on_keyboard()
    if boot.keyboard_raises then
      error("key failed", 0)
    end
    return false
  end

  function core.release_keyboard()
    boot.key_releases = boot.key_releases + 1
  end

  function core.on_focus(focused)
    boot.focus[#boot.focus + 1] = focused
  end

  function core.wants_mouse()
    return false
  end

  -- Core's own config, which the action service reads its tuning from.
  boot.core_config = { snap = 10 }
  function core.config()
    return boot.core_config
  end

  -- Whether `//hud config`'s window is open: a spec flips `boot.settings_open`.
  function core.config_active()
    return boot.settings_open == true
  end

  -- A component's hand-off of its buff order, recorded for a spec to read;
  -- answers with how many took it, which a spec sets as `buff_order_takers`.
  boot.buff_orders = {}
  function core.buff_order_changed(from, priority)
    boot.buff_orders[#boot.buff_orders + 1] = { from = from, priority = priority }
    return boot.buff_order_takers
  end

  for _, name in ipairs({
    "suppressed",
    "component_visible",
    "layout_active",
    "on_command",
    "on_load",
    "on_unload",
    "on_login",
    "on_logout",
    -- on_prerender is NOT here: it has a real stub above, which reads a target
    -- the way a component would so a spec can pin the frame memo's clearing
    -- against it. A no-op here would silently overwrite it.
    "on_status_change",
    "on_zone_change",
    "character",
  }) do
    core[name] = function()
      return nil
    end
  end

  return core
end

--[[ Runs the entry point and returns the recorder. `options`:
       files         - seeded in-memory files (an entry named
                       "addons/XIVHud/safe_mode" boots the addon in safe mode)
       require_fails - module name -> message, for a library that will not load
       xinput        - what `require("_LuaXInput")` answers; absent, it fails
       addon_path    - what windower.addon_path answers ("addons/XIVHud/") ]]
-- `options.logged_out` boots at the character screen (get_info reports
-- logged_in = false); `require_fails` maps a module to the error it raises.
function M.boot(options)
  options = options or {}

  local boot = {
    -- Where the addon lives, as windower.addon_path answers it.
    addon_path = options.addon_path or "addons/XIVHud/",
    files = options.files or {},
    opens = {},
    handlers = {},
    registrations = {},
    unregistered = {},
    chat = {},
    ctxs = {},
    built = {},
    registered = {},
    dispatches = {},
    -- Every windower.send_command, in order.
    commands = {},
    -- core.pump_gamepad, core.release_gamepad, core.release_keyboard and
    -- core.on_prerender calls, and every core.on_focus.
    pumps = 0,
    pad_releases = 0,
    key_releases = 0,
    prerenders = 0,
    focus = {},
    service_calls = {},
    parsed_packets = {},
    action_parses = {},
    require_fails = {},
    -- What the fake windower.packets.parse_action answers with.
    action = { category = 8, param = 0, targets = {} },
    action_raises = false,
    parse_raises = false,
    -- What the fake packets.parse answers with in place of its marker table.
    parse_answer = nil,
    -- What the fake windower.packets.last_incoming answers with, per id.
    last_incoming = {},
    last_incoming_asked = {},
    -- Every windower.ffxi.get_items call, with the arguments it was given.
    item_reads = {},
    -- Every windower.ffxi.get_item call: bag, slot, count.
    item_moves = {},
    -- What windower.ffxi.get_mob_by_name and get_mob_by_index answer with.
    mobs_by_name = {},
    mobs_by_index = {},
    -- Every packets.new call, and every windower.packets.inject_incoming.
    packets_made = {},
    injections = {},
    items = {},
    last_incoming_raises = false,
    player = { name = "Tester", vitals = { hp = 1000, hpp = 100, mp = 500, mpp = 100, tp = 0 } },
    -- What get_info reports; `logged_out = true` boots at the character screen.
    logged_in = not options.logged_out,
    party = {},
    mobs = { t = { id = 7 } },
    mobs_by_id = { [42] = { id = 42 } },
    client_calls = { player = 0, party = 0, info = 0, mob = 0 },
    prerender_targets = {},
  }

  boot.core = build_core(boot)

  local stubs = build_stubs(boot, options)
  local real_require = require

  local env = {
    _addon = {},
    io = build_io(boot),
    windower = build_windower(boot),
    package = { cpath = "?.dll" },
    require = function(name)
      local failure = boot.require_fails[name]
      if failure then
        error(failure, 0)
      end
      local stub = stubs[name]
      if stub ~= nil then
        return stub
      end
      -- lib/guard and components/partylist/packets: real, and pure.
      return real_require(name)
    end,
  }
  setmetatable(env, { __index = _G })

  local chunk = assert(loadfile(ENTRY_POINT))
  -- The fake client, so a spec can change what it answers after the boot.
  boot.windower = env.windower
  boot.package = env.package
  setfenv(chunk, env)
  chunk()

  boot.env = env

  -- The registered handler for an event. Handlers are guard-wrapped, so
  -- calling one can never throw -- an error becomes a chat line instead.
  function boot.fire(event, ...)
    local handler = boot.handlers[event]
    assert(handler, "no handler is registered for " .. event)
    return handler(...)
  end

  function boot.chunk(id, data)
    return boot.fire("incoming chunk", id, data)
  end

  -- The last dispatch of an event: {event, [1], [2], ..., n = argument count}.
  function boot.last_dispatch(event)
    for index = #boot.dispatches, 1, -1 do
      if boot.dispatches[index].event == event then
        return boot.dispatches[index]
      end
    end
    return nil
  end

  function boot.said()
    return table.concat(boot.chat, "\n")
  end

  return boot
end

return M
