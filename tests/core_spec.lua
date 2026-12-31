local new_core = require("lib/core")
local new_queue = require("lib/actionbar/queue")
local new_spell_tier = require("lib/actionbar/spell_tier")
local new_wsgate = require("lib/actionbar/wsgate")
local new_gamepad = require("lib/gamepad")
local new_bar_commands = require("lib/actionbar/commands")
local fakes = require("tests/support/fakes")

local MOVE, LEFT_DOWN, LEFT_UP, RIGHT_DOWN, WHEEL = 0, 1, 2, 4, 10
local DIK_SHIFT = 42
local EVENT_STATUS = 4

describe("core", function()
  local deps, env, core

  local function placed(x, y)
    return { layout = { pos = { x = x, y = y }, scale = 1, visible = true } }
  end

  local function bar(name, x, y)
    return fakes.widget(name or "bar", placed(x or 100, y or 200))
  end

  local function login(name)
    env.login(name or "Azureblood")
    core.on_login()
  end

  before_each(function()
    deps, env = fakes.core_deps()
    core = new_core(deps)
  end)

  describe("registration", function()
    it("returns the component and lists it", function()
      local widget = bar()
      assert.are.equal(widget, core.register(widget))
      assert.are.same({ "bar" }, core.names())
    end)

    it("refuses a component named after a reserved command", function()
      assert.has_error(function()
        core.register(fakes.widget("layout"))
      end)
    end)

    it("leaves a component detached while logged out", function()
      local widget = core.register(bar())
      assert.is_nil(widget.config)
      assert.is_false(widget.shown)
    end)
  end)

  describe("aliases", function()
    local function aliased(name, alias)
      local widget = bar(name)
      widget.alias = alias
      return widget
    end

    it("routes a command sent through the alias to the component", function()
      local widget = aliased("crossbar", "cb")
      local commanded
      widget.handle_command = function(args)
        commanded = args
        return "done"
      end
      core.register(widget)
      login()
      core.on_command({ "cb", "set", "3" })
      assert.are.same({ "set", "3" }, commanded)
    end)

    it("names the alias in the listing", function()
      core.register(aliased("crossbar", "cb"))
      login()
      core.on_command({ "list" })
      assert.is_not_nil(env.said():find("crossbar (cb)", 1, true), "said: " .. env.said())
    end)
  end)

  describe("login and logout", function()
    it("attaches every component to its own config once a character is known", function()
      local widget = core.register(bar())
      login()
      assert.is_not_nil(widget.config)
      assert.are.same({ 100, 200 }, widget.pos)
    end)

    it("gives each component a config of its own", function()
      local one = core.register(fakes.widget("one", { size = 1 }))
      local two = core.register(fakes.widget("two", { size = 2 }))
      login()
      one.config.size = 99
      assert.are.equal(2, two.config.size)
    end)

    it("reads back what a character saved before", function()
      env.fs.put("data/Azureblood/default/bar/layout.lua", "return { pos = { x = 40, y = 50 } }")
      local widget = core.register(bar())
      login()
      assert.are.same({ 40, 50 }, widget.pos)
    end)

    it("writes the framework's own config out, so its options are discoverable", function()
      core.register(bar())
      login()
      local written = env.fs.files["data/Azureblood/core.lua"]
      assert.is_not_nil(written, "core.lua was never created")
      assert.is_not_nil(written:find("hideCutscene", 1, true))
      assert.is_not_nil(written:find("snap", 1, true))
    end)

    it("does not overwrite a core config the user has edited", function()
      env.fs.put("data/Azureblood/core.lua", "return { snap = 25 }")
      core.register(bar())
      login()
      assert.are.equal("return { snap = 25 }", env.fs.files["data/Azureblood/core.lua"])
    end)

    --[[ The player service caches the client for an interval, and core is the
         only thing that knows a different character is now being played - the
         `login` event fires before the client can name anybody, and CLAUDE.md
         records that a switch can resolve without one at all. So core announces
         the scope, and it announces it BEFORE attaching: the incoming
         character's first tick must not be able to read the outgoing one. ]]
    it("announces a scope change before it attaches anything", function()
      local widget = core.register(bar())
      local seen_at_attach = nil
      local attach = widget.attach
      widget.attach = function(...)
        seen_at_attach = #env.scope_changes
        return attach(...)
      end
      env.login("Azureblood")
      core.on_login()
      assert.are.same({ "Azureblood" }, env.scope_changes)
      assert.are.equal(1, seen_at_attach, "attached before the scope change was announced")
    end)

    it("announces the un-scoping on a logout too", function()
      core.register(bar())
      env.login("Azureblood")
      core.on_login()
      env.player = nil
      core.on_logout()
      assert.are.same({ "Azureblood", false }, env.scope_changes)
    end)

    it("ignores a blank character name until the real one arrives", function()
      local widget = core.register(bar())
      env.player = { name = "", vitals = {} }
      core.on_login()
      assert.is_nil(widget.config)
      env.login("Azureblood")
      core.on_prerender()
      assert.is_not_nil(widget.config)
    end)

    -- A login event is a one-shot, and the client may not be able to name the
    -- player yet when it fires. What a component needs beyond the name - the
    -- vitals, the inventory - it waits for itself: the client fills those in
    -- field by field, and there is no one signal that says they are all there.
    it("attaches a character the client has named but not filled in yet", function()
      local widget = core.register(bar())
      env.player = { name = "Azureblood", status = 0 }
      core.on_login()
      assert.is_not_nil(widget.config, "held the whole HUD back for data core does not own")
    end)

    -- A frame spent at character select books the slow slot; a login landing
    -- inside it must not be made to serve out someone else's second.
    it("looks for the character at login speed, not character-select speed", function()
      core.register(bar())
      core.on_prerender()

      env.clock = 0.1
      env.player = { name = "", status = 0 }
      core.on_login()
      core.on_prerender()
      assert.is_nil(core.character())

      env.clock = 0.2
      env.login("Azureblood")
      core.on_prerender()
      assert.are.equal("Azureblood", core.character(), "still serving out the character-select interval")
    end)

    it("stops watching for a character once the login resolves", function()
      local polls = 0
      local counted_deps, counted_env = fakes.core_deps({
        logged_in = function()
          polls = polls + 1
          return true
        end,
      })
      local counted_core = new_core(counted_deps)
      counted_core.register(bar())
      counted_env.login("Azureblood")
      counted_core.on_login()

      polls = 0
      for frame = 1, 100 do
        counted_env.clock = frame
        counted_core.on_prerender()
      end
      assert.are.equal(0, polls, "still asking the client for a character it already has")
    end)

    -- on_prerender only watches for a character when there is none, so a login
    -- arriving over the top of one already scoped has to keep it looking.
    it("switches to a character whose login it could not resolve at the time", function()
      core.register(bar())
      login("Alpha")

      env.player = { name = "", status = 0 }
      core.on_login()
      assert.are.equal("Alpha", core.character(), "dropped the scoped character on an unresolvable login")

      env.login("Bravo")
      core.on_prerender()
      assert.are.equal("Bravo", core.character(), "never picked Bravo up")
    end)

    it("swaps configs when a different character logs in", function()
      env.fs.put("data/Alpha/default/bar/layout.lua", "return { pos = { x = 10, y = 10 } }")
      env.fs.put("data/Bravo/default/bar/layout.lua", "return { pos = { x = 20, y = 20 } }")
      local widget = core.register(bar())
      login("Alpha")
      assert.are.same({ 10, 10 }, widget.pos)
      core.on_logout()
      login("Bravo")
      assert.are.same({ 20, 20 }, widget.pos)
    end)

    it("detaches and hides on logout", function()
      local widget = core.register(bar())
      login()
      core.on_logout()
      assert.is_nil(widget.config)
      assert.is_false(widget.shown)
    end)

    it("initialises on load when the client is already logged in", function()
      local widget = core.register(bar())
      env.login("Azureblood")
      core.on_load()
      assert.is_not_nil(widget.config)
      assert.is_true(widget.shown)
    end)

    it("does nothing on load while logged out", function()
      local widget = core.register(bar())
      core.on_load()
      assert.is_nil(widget.config)
    end)

    it("picks the character up on a later frame when it was not readable at login", function()
      local logged_in = true
      local late_deps, late_env = fakes.core_deps({
        logged_in = function()
          return logged_in
        end,
      })
      local late_core = new_core(late_deps)
      local widget = late_core.register(bar())

      late_core.on_login()
      assert.is_nil(widget.config, "get_player() has not caught up yet")

      late_env.login("Azureblood")
      late_core.on_prerender()
      assert.is_not_nil(widget.config)
    end)

    it("reports the character its configuration is scoped to", function()
      core.register(bar())
      assert.is_nil(core.character())
      login()
      assert.are.equal("Azureblood", core.character())
      core.on_logout()
      assert.is_nil(core.character())
    end)

    it("does not ask the client for a character on every single frame", function()
      local polls = 0
      local polled_deps, polled_env = fakes.core_deps({
        logged_in = function()
          polls = polls + 1
          return true
        end,
      })
      local polled_core = new_core(polled_deps)
      local widget = polled_core.register(bar())

      for _ = 1, 200 do
        polled_core.on_prerender()
      end
      assert.is_true(polls <= 2, "polled " .. polls .. " times across 200 frames")

      -- but it must still notice when the character finally appears
      polled_env.login("Azureblood")
      polled_env.clock = 5
      polled_core.on_prerender()
      assert.is_not_nil(widget.config)
    end)

    it("does not go looking for a character while logged out", function()
      local widget = core.register(bar())
      core.on_prerender()
      assert.is_nil(widget.config)
    end)

    it("hands a component a way to save its own config", function()
      local widget = core.register(bar())
      login()
      widget.config.compact = true
      widget.save()
      assert.is_not_nil(env.fs.files["data/Azureblood/default/bar/config.lua"]:find("compact = true", 1, true))
      -- config.lua alone: layout.lua is core's file, and a component saving for
      -- itself must not be what writes a placement it was never handed.
      assert.is_nil(env.fs.files["data/Azureblood/default/bar/layout.lua"])
    end)

    it("takes the save callback away on logout", function()
      local widget = core.register(bar())
      login()
      core.on_logout()
      assert.is_nil(widget.save)
    end)

    it("attaches a component registered after login", function()
      login()
      local widget = core.register(bar())
      assert.is_not_nil(widget.config)
      assert.is_true(widget.shown)
    end)
  end)

  describe("applying layout state", function()
    it("pushes position, scale and visibility from the active slot", function()
      local widget = core.register(bar("bar", 300, 400))
      login()
      assert.are.same({ 300, 400 }, widget.pos)
      assert.are.equal(1, widget.scale)
      assert.is_true(widget.shown)
      assert.is_false(widget.preview)
    end)

    it("hides a component switched off in its slot", function()
      env.fs.put("data/Azureblood/default/bar/layout.lua", "return { visible = false }")
      local widget = core.register(bar())
      login()
      assert.is_false(widget.shown)
    end)

    it("pulls a stored position that is off screen back into reach", function()
      env.fs.put("data/Azureblood/default/bar/layout.lua", "return { pos = { x = 5000, y = 4000 } }")
      local widget = core.register(bar())
      login()
      assert.are.same({ 1720, 980 }, widget.pos, "otherwise layout mode can never grab it")

      core.on_command({ "list" })
      assert.is_not_nil(env.said():find("1720", 1, true), "said: " .. env.said())
    end)

    it("repairs a scale below the floor, in the stored state as well as on screen", function()
      env.fs.put("data/Azureblood/default/bar/layout.lua", "return { scale = 0.05 }")
      local widget = core.register(bar())
      login()
      assert.are.equal(0.25, widget.scale)

      core.on_command({ "list" })
      assert.is_not_nil(env.said():find("0.25", 1, true), "said: " .. env.said())

      core.on_command({ "layout" })
      core.on_mouse(WHEEL, 150, 250, 100)
      assert.are.equal(1.25, widget.scale, "the next wheel step must start from the repaired value")
    end)
  end)

  describe("auto-hide", function()
    it("hides everything during a cutscene and restores afterwards", function()
      local widget = core.register(bar())
      login()
      core.on_status_change(EVENT_STATUS)
      assert.is_false(widget.shown)
      core.on_status_change(0)
      assert.is_true(widget.shown)
    end)

    it("takes the current status into account at login, not just on the next change", function()
      local widget = core.register(bar())
      env.login("Azureblood")
      env.player.status = 4
      core.on_login()
      assert.is_false(widget.shown, "reloading mid-cutscene must not flash the HUD back on")
      core.on_status_change(0)
      assert.is_true(widget.shown)
    end)

    it("passes the status change on to components so they can re-seed", function()
      local widget = core.register(bar())
      login()
      core.on_status_change(EVENT_STATUS, 0)
      assert.are.same({ "status", EVENT_STATUS, 0 }, widget.updates[#widget.updates])
    end)

    it("hides on zone change and re-shows only after the settle window", function()
      local widget = core.register(bar())
      login()
      core.on_zone_change()
      assert.is_false(widget.shown)

      env.clock = 2
      core.on_prerender()
      assert.is_false(widget.shown)

      env.clock = 3
      core.on_prerender()
      assert.is_true(widget.shown)
    end)

    it("obeys the hideCutscene core option", function()
      env.fs.put("data/Azureblood/core.lua", "return { hideCutscene = false }")
      local widget = core.register(bar())
      login()
      core.on_status_change(EVENT_STATUS)
      assert.is_true(widget.shown)
    end)

    it("outranks layout mode", function()
      local widget = core.register(bar())
      login()
      core.on_command({ "layout" })
      assert.is_true(widget.shown)
      core.on_status_change(EVENT_STATUS)
      assert.is_false(widget.shown)
      assert.is_true(core.layout_active(), "the mode itself stays on")
    end)

    describe("the hidecutscene verb", function()
      it("says how the option stands", function()
        core.register(bar())
        login()
        core.on_command({ "hidecutscene" })
        assert.is_not_nil(env.said():find("hide in cutscenes: on", 1, true))
      end)

      it("switches the option, writing core.lua at once", function()
        core.register(bar())
        login()
        core.on_command({ "hidecutscene", "OFF" })
        assert.is_false(core.config().hideCutscene)
        assert.is_not_nil(env.fs.files["data/Azureblood/core.lua"]:find("hideCutscene = false", 1, true))
        assert.is_not_nil(env.said():find("hide in cutscenes: off", 1, true))
        core.on_command({ "hidecutscene", "on" })
        assert.is_true(core.config().hideCutscene)
      end)

      it("takes effect in the cutscene it is typed in, not at the next login", function()
        local widget = core.register(bar())
        login()
        core.on_status_change(EVENT_STATUS)
        assert.is_false(widget.shown)
        core.on_command({ "hidecutscene", "off" })
        assert.is_true(widget.shown, "the HUD comes back mid-cutscene")
        core.on_command({ "hidecutscene", "on" })
        assert.is_false(widget.shown, "and goes again")
      end)

      it("answers its form for a word that is neither on nor off, and changes nothing", function()
        core.register(bar())
        login()
        core.on_command({ "hidecutscene", "maybe" })
        assert.is_not_nil(env.said():find("hidecutscene [on|off]", 1, true))
        core.on_command({ "hidecutscene", "off", "now" })
        assert.is_true(core.config().hideCutscene)
      end)

      it("needs a character, and nothing of the action service", function()
        core.on_command({ "hidecutscene", "off" })
        assert.is_not_nil(env.said():lower():find("log in"))
        env.forget()
        login()
        core.on_command({ "hidecutscene", "off" })
        assert.is_nil(env.said():lower():find("action service"))
        assert.is_false(core.config().hideCutscene)
      end)

      it("is listed in help", function()
        core.on_command({ "help" })
        assert.is_not_nil(env.said():find("//hud hidecutscene", 1, true))
      end)
    end)
  end)

  --[[ The gamepad bridge: a pad's gestures are behaviours, and core hands
       each to lib/behaviors - a game key, an action, or a component's own. ]]
  describe("the gamepad bridge", function()
    local pad, keys, fired

    local function fake_gamepad()
      pad = { queued = {}, polls = 0, releases = 0, held = {}, reader = true, broken = {} }
      function pad.config_defaults()
        return { enabled = false }
      end
      function pad.poll()
        pad.polls = pad.polls + 1
        local edges = pad.queued
        pad.queued = {}
        return edges
      end
      function pad.release()
        pad.releases = pad.releases + 1
        local edges = pad.held
        pad.held = {}
        return edges
      end
      function pad.available()
        return pad.reader
      end
      function pad.enabled()
        return core.gamepad_config().enabled == true
      end
      function pad.status()
        return pad.enabled() and "gamepad: on - pad 1 connected" or "gamepad: off"
      end
      function pad.problems()
        return pad.broken
      end
      function pad.set_enabled(on)
        core.gamepad_config().enabled = on
      end
      return pad
    end

    -- `files` are on disk before core is built; `overrides` are further deps.
    local function pad_core(files, overrides)
      overrides = overrides or {}
      overrides.gamepad = fake_gamepad()
      keys, fired = {}, {}
      overrides.send_key = overrides.send_key or function(key, down)
        keys[#keys + 1] = { key, down }
      end
      deps, env = fakes.core_deps(overrides)
      for path, contents in pairs(files or {}) do
        env.fs.files[path] = contents
      end
      core = new_core(deps)
    end

    local function keyboard_widget()
      local widget = bar()
      widget.keys = {}
      widget.on_keyboard = function(key, down, flags, blocked)
        widget.keys[#widget.keys + 1] = { key, down, flags, blocked }
        return true
      end
      return widget
    end

    -- A component declaring two behaviours and keeping every edge it hears.
    local function behaving_widget()
      local widget = bar("crossbar")
      widget.heard = {}
      widget.behaviors = function()
        return { "left", "slot1" }
      end
      widget.on_behavior = function(name, down, cancelled)
        widget.heard[#widget.heard + 1] = { name, down, cancelled }
      end
      return widget
    end

    -- An action service that only fires, and keeps what it fired.
    local function firing_service()
      local service = {
        tick = function() end,
        on_logout = function() end,
      }
      function service.fire(record)
        fired[#fired + 1] = record
      end
      return service
    end

    -- The action service's typed-action half, passing every record.
    local function sound_actions()
      return {
        validate = function()
          return true
        end,
      }
    end

    it("hands a component its own behaviours, in order", function()
      pad_core()
      local widget = core.register(behaving_widget())
      login()
      pad.queued = {
        { behavior = "crossbar.left", down = true },
        { behavior = "crossbar.slot1", down = true },
      }
      core.pump_gamepad()
      assert.are.same({ { "left", true, false }, { "slot1", true, false } }, widget.heard)
      core.pump_gamepad()
      assert.are.equal(2, #widget.heard, "an edge is delivered once")
    end)

    it("hands a component nothing for a behaviour it does not declare", function()
      pad_core()
      local widget = core.register(behaving_widget())
      login()
      pad.queued = { { behavior = "crossbar.right", down = true } }
      core.pump_gamepad()
      assert.are.same({}, widget.heard)
    end)

    it("passes a cancelled let-go on as cancelled", function()
      pad_core()
      local widget = core.register(behaving_widget())
      login()
      pad.queued = { { behavior = "crossbar.left", down = true } }
      core.pump_gamepad()
      pad.held = { { behavior = "crossbar.left", down = false, cancelled = true } }
      core.on_focus(false)
      assert.are.same({ "left", false, true }, widget.heard[2])
    end)

    it("lets go of everything the pad holds when asked to", function()
      pad_core()
      local widget = core.register(behaving_widget())
      login()
      pad.queued = { { behavior = "crossbar.left", down = true } }
      core.pump_gamepad()
      pad.held = { { behavior = "crossbar.left", down = false, cancelled = true } }
      core.release_gamepad()
      assert.are.equal(1, pad.releases)
      assert.are.same({ "left", false, true }, widget.heard[2])
    end)

    it("lets go without raising, whatever a component does with the let-go", function()
      pad_core()
      local widget = core.register(behaving_widget())
      login()
      widget.on_behavior = function(_, down)
        if not down then
          error("broken let-go", 0)
        end
      end
      pad.queued = { { behavior = "crossbar.left", down = true } }
      core.pump_gamepad()
      pad.held = { { behavior = "crossbar.left", down = false, cancelled = true } }
      assert.has_no.errors(core.release_gamepad)
      assert.are.equal(1, pad.releases)
    end)

    it("sends a gesture's own game key to the game", function()
      pad_core()
      local own = { key = "f1" }
      pad.queued = { { behavior = own, down = true }, { behavior = own, down = false } }
      core.pump_gamepad()
      assert.are.same({ { "f1", true }, { "f1", false } }, keys)
    end)

    it("sends a shipped behaviour's game key", function()
      pad_core()
      pad.queued = { { behavior = "cancel", down = true } }
      core.pump_gamepad()
      assert.are.same({ { "escape", true } }, keys)
    end)

    it("runs an action behaviour through the action service, with a character only", function()
      pad_core(nil, { actions = firing_service(), behavior_actions = sound_actions() })
      pad.queued = { { behavior = "open_map", down = true }, { behavior = "open_map", down = false } }
      core.pump_gamepad()
      assert.are.same({}, fired, "logged out")
      login()
      pad.queued = { { behavior = "open_map", down = true } }
      core.pump_gamepad()
      assert.are.same({ { type = "open", action = "map" } }, fired)
    end)

    it("tells the action service the press came from a gesture or a key", function()
      local service = firing_service()
      local from
      function service.fire(_, opts)
        from = opts ~= nil and opts.from or nil
      end
      pad_core(nil, { actions = service, behavior_actions = sound_actions() })
      login()
      pad.queued = { { behavior = "open_map", down = true } }
      core.pump_gamepad()
      assert.are.equal("a gesture or a key", from)
    end)

    it("runs no action where a slot's press would not: suppressed, laying out, or in a config window", function()
      local service = firing_service()
      local editing = false
      service.edit_owner = function()
        return editing and "crossbar" or nil
      end
      pad_core(nil, { actions = service, behavior_actions = sound_actions() })
      login()
      local function press()
        pad.queued = { { behavior = "open_map", down = true }, { behavior = "open_map", down = false } }
        core.pump_gamepad()
      end
      core.on_status_change(EVENT_STATUS)
      press()
      core.on_status_change(0)
      core.on_command({ "layout" })
      press()
      core.on_command({ "layout" })
      core.on_command({ "config" })
      press()
      core.on_command({ "config" })
      editing = true
      press()
      assert.are.same({}, fired)
      editing = false
      press()
      assert.are.equal(1, #fired, "and runs once nothing is in the way")
    end)

    it("still sends a game key while suppressed, a cutscene's dialogue wanting one", function()
      pad_core()
      login()
      core.on_status_change(EVENT_STATUS)
      pad.queued = { { behavior = "accept", down = true } }
      core.pump_gamepad()
      assert.are.same({ { "enter", true } }, keys)
    end)

    it("runs no action without the action service", function()
      pad_core(nil, { behavior_actions = sound_actions() })
      login()
      pad.queued = { { behavior = "open_map", down = true } }
      assert.has_no.errors(core.pump_gamepad)
    end)

    it("checks the shipped behaviours, every registered component's and a gesture's own", function()
      pad_core()
      core.register(behaving_widget())
      assert.is_true(core.behavior_check("accept"))
      assert.is_true(core.behavior_check("crossbar.slot1"))
      assert.is_true(core.behavior_check({ key = "f1" }))
      assert.are.same({ nil, "no behavior crossbar.right" }, { core.behavior_check("crossbar.right") })
      assert.are.same({ nil, "no behavior nope" }, { core.behavior_check("nope") })
    end)

    it("checks no behaviour without a bridge", function()
      assert.are.same({ nil, "the gamepad bridge did not load" }, { core.behavior_check("accept") })
    end)

    it("says which behaviours are a component's own", function()
      pad_core()
      assert.is_true(core.behavior_is_component("crossbar.slot1"))
      assert.is_false(core.behavior_is_component("autorun"))
      assert.is_false(core.behavior_is_component({ key = "f1" }))
    end)

    it("says no behaviour is a component's without a bridge", function()
      assert.is_false(core.behavior_is_component("crossbar.slot1"))
    end)

    it("leaves the pad to its own pump, out of the frame tick", function()
      pad_core()
      login()
      core.on_prerender()
      assert.are.equal(0, pad.polls)
    end)

    it("polls while logged out, as keyboard delivery runs", function()
      pad_core()
      pad.queued = { { behavior = "accept", down = true } }
      core.pump_gamepad()
      assert.are.equal(1, pad.polls)
      assert.are.same({ { "enter", true } }, keys)
    end)

    it("delivers every edge when a component throws on one, then raises the first error", function()
      pad_core()
      local widget = core.register(behaving_widget())
      login()
      widget.on_behavior = function(name, down)
        widget.heard[#widget.heard + 1] = { name, down }
        if name == "left" then
          error("broken on left", 0)
        end
      end
      pad.queued = { { behavior = "crossbar.left", down = true }, { behavior = "crossbar.slot1", down = true } }
      assert.has_error(core.pump_gamepad, "broken on left")
      assert.are.same({ { "left", true }, { "slot1", true } }, widget.heard)
    end)

    describe("the keyboard", function()
      it("takes no key: every key reaches the components", function()
        pad_core()
        local widget = core.register(keyboard_widget())
        core.on_keyboard(100, true, 0, false)
        assert.are.same({ { 100, true, 0, false } }, widget.keys)
      end)

      it("hands every key to the components without a bridge", function()
        local widget = core.register(keyboard_widget())
        core.on_keyboard(100, true, 0, false)
        assert.are.same({ { 100, true, 0, false } }, widget.keys)
      end)

      it("wants no keyboard on its own account", function()
        pad_core()
        assert.is_false(core.wants_keyboard())
      end)
    end)

    describe("the map's problems", function()
      it("says them once, at the first pump with the bridge on", function()
        pad_core({ ["data/gamepad.lua"] = "return { enabled = true }" })
        pad.broken = { "gamepad: x - no behavior nope" }
        core.pump_gamepad()
        core.pump_gamepad()
        local _, count = env.said():gsub("no behavior nope", "")
        assert.are.equal(1, count)
      end)

      it("says nothing while the bridge is off", function()
        pad_core()
        pad.broken = { "gamepad: x - no behavior nope" }
        core.pump_gamepad()
        assert.is_nil(env.said():find("no behavior nope", 1, true))
      end)

      it("lists them after the status, and the pump does not say them again", function()
        pad_core()
        pad.broken = { "gamepad: x - no behavior nope" }
        core.on_command({ "gamepad", "on" })
        assert.is_not_nil(env.said():find("gamepad: on", 1, true))
        assert.is_not_nil(env.said():find("gamepad: x - no behavior nope", 1, true))
        env.forget()
        core.pump_gamepad()
        assert.is_nil(env.said():find("no behavior nope", 1, true))
      end)

      it("re-reads data/gamepad.lua before switching, so a hand edit survives and applies", function()
        pad_core()
        env.fs.files["data/gamepad.lua"] = 'return { enabled = false, map = { a = "cancel" } }'
        core.on_command({ "gamepad", "on" })
        assert.is_true(core.gamepad_config().enabled)
        assert.are.equal("cancel", core.gamepad_config().map.a)
        assert.is_not_nil(env.fs.files["data/gamepad.lua"]:find('a = "cancel"', 1, true))
      end)

      it("refuses to switch over a data/gamepad.lua it cannot read, leaving the file as it is", function()
        pad_core()
        env.fs.files["data/gamepad.lua"] = "return { enabled = "
        core.on_command({ "gamepad", "on" })
        assert.are.equal("return { enabled = ", env.fs.files["data/gamepad.lua"])
        assert.is_not_nil(env.said():find("gamepad: data/gamepad.lua could not be read", 1, true))
      end)

      it("lists nothing after the form", function()
        pad_core()
        pad.broken = { "gamepad: x - no behavior nope" }
        core.on_command({ "gamepad", "maybe" })
        assert.is_nil(env.said():find("no behavior nope", 1, true))
      end)
    end)

    describe("focus", function()
      it("stops polling while the game is out of focus, and starts again with it", function()
        pad_core()
        core.on_focus(false)
        core.pump_gamepad()
        assert.are.equal(0, pad.polls)
        core.on_focus(true)
        core.pump_gamepad()
        assert.are.equal(1, pad.polls)
      end)

      it("lets go of what the pad held as focus goes", function()
        pad_core()
        pad.queued = { { behavior = "accept", down = true } }
        core.pump_gamepad()
        pad.held = { { behavior = "accept", down = false, cancelled = true } }
        core.on_focus(false)
        assert.are.equal(1, pad.releases)
        assert.are.same({ { "enter", true }, { "enter", false } }, keys)
      end)

      it("starts out of focus where the game says it has none", function()
        pad_core(nil, {
          has_focus = function()
            return false
          end,
        })
        core.pump_gamepad()
        assert.are.equal(0, pad.polls)
        core.on_focus(true)
        core.pump_gamepad()
        assert.are.equal(1, pad.polls)
      end)

      it("starts in focus where asking the game fails", function()
        pad_core(nil, {
          has_focus = function()
            error("no such call")
          end,
        })
        core.pump_gamepad()
        assert.are.equal(1, pad.polls)
      end)

      it("goes out of focus even when a component throws on the pad's let-go", function()
        pad_core()
        local widget = core.register(behaving_widget())
        login()
        widget.on_behavior = function(_, down)
          if not down then
            error("broken let-go", 0)
          end
        end
        pad.queued = { { behavior = "crossbar.left", down = true } }
        core.pump_gamepad()
        pad.held = { { behavior = "crossbar.left", down = false, cancelled = true } }
        assert.has_no.errors(function()
          core.on_focus(false)
        end)
        core.pump_gamepad()
        assert.are.equal(1, pad.polls, "not polled out of focus")
      end)

      it("goes out of focus even when the pad's own release throws", function()
        pad_core()
        function pad.release()
          error("send failed", 0)
        end
        assert.has_no.errors(function()
          core.on_focus(false)
        end)
        core.pump_gamepad()
        assert.are.equal(0, pad.polls)
      end)

      it("says the bridge is paused while the game is out of focus", function()
        pad_core(nil, {
          has_focus = function()
            return false
          end,
        })
        core.on_command({ "gamepad" })
        assert.is_nil(env.said():find("paused", 1, true), "not while it is off")
        core.on_command({ "gamepad", "on" })
        assert.is_not_nil(env.said():find("paused - the game is not in focus", 1, true))
        env.forget()
        core.on_focus(true)
        core.on_command({ "gamepad" })
        assert.is_nil(env.said():find("paused", 1, true))
      end)
    end)

    it("tears down on unload even when a component throws on the pad's let-go", function()
      pad_core()
      local widget = core.register(behaving_widget())
      login()
      pad.queued = { { behavior = "crossbar.left", down = true } }
      core.pump_gamepad()
      widget.on_behavior = function()
        error("broken let-go", 0)
      end
      pad.held = { { behavior = "crossbar.left", down = false, cancelled = true } }
      assert.has_no.errors(core.on_unload)
      assert.are.equal(1, widget.destroyed)
    end)

    it("tears down on unload even when the pad's own release throws", function()
      pad_core()
      local widget = core.register(behaving_widget())
      login()
      function pad.release()
        error("send failed", 0)
      end
      assert.has_no.errors(core.on_unload)
      assert.are.equal(1, widget.destroyed)
    end)

    it("lets go of what the pad held on unload, before the components go", function()
      pad_core()
      local widget = core.register(behaving_widget())
      login()
      pad.queued = { { behavior = "crossbar.left", down = true } }
      core.pump_gamepad()
      pad.held = { { behavior = "crossbar.left", down = false, cancelled = true } }
      core.on_unload()
      assert.are.equal(1, pad.releases)
      assert.are.same({ "left", false, true }, widget.heard[#widget.heard])
    end)

    it("reads the bridge's settings from data/gamepad.lua before any login", function()
      pad_core({ ["data/gamepad.lua"] = "return { enabled = true }" })
      assert.is_true(core.gamepad_config().enabled)
    end)

    it("starts from the bridge's own defaults where there is no file", function()
      pad_core()
      assert.is_false(core.gamepad_config().enabled)
    end)

    it("leaves them out of a character's core.lua", function()
      pad_core()
      login()
      assert.is_nil(core.config().gamepad)
      assert.is_nil(core.config().behaviors)
    end)

    it("says how the bridge stands, logged out", function()
      pad_core()
      core.on_command({ "gamepad" })
      assert.is_not_nil(env.said():find("gamepad: off", 1, true))
    end)

    it("switches the bridge for every character, writing data/gamepad.lua at once", function()
      pad_core()
      core.on_command({ "gamepad", "ON" })
      assert.is_true(core.gamepad_config().enabled)
      assert.is_not_nil(env.fs.files["data/gamepad.lua"]:find("enabled = true", 1, true))
      assert.is_not_nil(env.said():find("gamepad: on", 1, true))
      login("Azureblood")
      assert.is_true(core.gamepad_config().enabled, "a login does not change it")
      core.on_command({ "gamepad", "off" })
      assert.is_false(core.gamepad_config().enabled)
    end)

    it("answers its form for a word that is neither on nor off, and changes nothing", function()
      pad_core()
      core.on_command({ "gamepad", "maybe" })
      assert.is_not_nil(env.said():find("gamepad [on|off]", 1, true))
      core.on_command({ "gamepad", "on", "now" })
      assert.is_false(core.gamepad_config().enabled)
    end)

    it("says so when the bridge did not load", function()
      login()
      core.on_command({ "gamepad" })
      assert.is_not_nil(env.said():find("the gamepad bridge did not load", 1, true))
    end)

    -- The real bridge under the verbs, wired as the entry point wires it.
    describe("changing the map", function()
      local function real_pad_core(overrides)
        overrides = overrides or {}
        keys = {}
        overrides.send_key = function(key, down)
          keys[#keys + 1] = { key, down }
        end
        overrides.gamepad = new_gamepad({
          read = function()
            return nil
          end,
          now = function()
            return 0
          end,
          config = function()
            return core.gamepad_config()
          end,
          check = function(value)
            return core.behavior_check(value)
          end,
        })
        deps, env = fakes.core_deps(overrides)
        core = new_core(deps)
      end

      it("binds a gesture, writing data/gamepad.lua at once", function()
        real_pad_core()
        core.on_command({ "gamepad", "bind", "b+a", "accept" })
        assert.is_not_nil(env.said():find("gamepad: bound b+a to accept", 1, true))
        assert.is_not_nil(env.fs.files["data/gamepad.lua"]:find('["b+a"] = "accept"', 1, true))
      end)

      it("binds an action as a slot's bind reads one", function()
        local parser = new_bar_commands({ validate = sound_actions().validate })
        real_pad_core({
          behavior_actions = {
            parse = parser.parse_action,
            describe = parser.describe_action,
            is_type = function(kind)
              return kind == "ma"
            end,
            validate = sound_actions().validate,
          },
        })
        core.on_command({ "gamepad", "bind", "lt+r3", "ma", "Cure IV", "<t>" })
        assert.is_not_nil(env.said():find("gamepad: bound lt+r3 to ma Cure IV <t>", 1, true))
        assert.are.same({ type = "ma", action = "Cure IV", target = "t" }, core.gamepad_config().map["lt+r3"])
      end)
    end)

    it("is listed in help", function()
      core.on_command({ "help" })
      assert.is_not_nil(env.said():find("//hud gamepad", 1, true))
    end)
  end)

  --[[ The keyboard map: a key is a behaviour too, and kept from the game
       when its behaviour takes the press. ]]
  describe("the keyboard map", function()
    local SEMICOLON, ONE, F9, LCTRL = 39, 2, 67, 29
    local ON = { ["data/keyboard.lua"] = "return { enabled = true }" }
    local OFF = { ["data/keyboard.lua"] = "return { enabled = false }" }
    local keys, chat

    -- `files` are on disk before core is built.
    local function keyboard_core(files)
      keys, chat = {}, false
      deps, env = fakes.core_deps({
        keyboard_map = true,
        chat_open = function()
          return chat
        end,
        send_key = function(key, down)
          keys[#keys + 1] = { key, down }
        end,
      })
      for path, contents in pairs(files or {}) do
        env.fs.files[path] = contents
      end
      core = new_core(deps)
    end

    -- A component of `name` declaring `names`, answering `takes` for every
    -- press and keeping each edge it hears.
    local function behaving_widget(takes, name, names)
      local widget = bar(name or "crossbar")
      widget.heard = {}
      widget.behaviors = function()
        return names or { "left", "right", "slot1" }
      end
      widget.on_behavior = function(behavior, down, cancelled)
        widget.heard[#widget.heard + 1] = { behavior, down, cancelled }
        return takes
      end
      return widget
    end

    -- A component that still reads raw keys, as any may.
    local function keyboard_widget()
      local widget = bar("reader")
      widget.keys = {}
      widget.on_keyboard = function(key, down, _, blocked)
        widget.keys[#widget.keys + 1] = { key, down, blocked }
        return false
      end
      return widget
    end

    it("hands a mapped key to its behaviour, and keeps it from the game when the behaviour takes it", function()
      keyboard_core(ON)
      local widget = core.register(behaving_widget(true))
      login()
      assert.is_true(core.on_keyboard(SEMICOLON, true, 0, false))
      assert.is_true(core.on_keyboard(SEMICOLON, false, 0, false))
      assert.are.same({ { "left", true, false }, { "left", false, false } }, widget.heard)
    end)

    it("leaves a key its behaviour leaves to the game", function()
      keyboard_core(ON)
      core.register(behaving_widget(false))
      login()
      assert.is_false(core.on_keyboard(ONE, true, 0, false))
    end)

    it("hands a component that reads raw keys a key the map took as already taken", function()
      keyboard_core(ON)
      core.register(behaving_widget(true))
      local reader = core.register(keyboard_widget())
      login()
      core.on_keyboard(ONE, true, 0, false)
      assert.are.same({ { ONE, true, true } }, reader.keys)
    end)

    it("ships on: a key reaches its behaviour with no file written yet", function()
      keyboard_core()
      local widget = core.register(behaving_widget(true))
      login()
      core.on_keyboard(SEMICOLON, true, 0, false)
      assert.are.same({ { "left", true, false } }, widget.heard)
    end)

    it("hands a Ctrl chord to the hotbar's row behaviour", function()
      keyboard_core(ON)
      local hotbar = core.register(behaving_widget(true, "hotbar", { "bar1_slot1" }))
      login()
      core.on_keyboard(LCTRL, true, 0, false)
      assert.is_true(core.on_keyboard(ONE, true, 0, false))
      assert.are.same({ { "bar1_slot1", true, false } }, hotbar.heard)
    end)

    it("hands nothing to a behaviour while it is off, and no key reaches the bars any other way", function()
      keyboard_core(OFF)
      local widget = core.register(behaving_widget(true))
      login()
      assert.is_false(core.on_keyboard(SEMICOLON, true, 0, false))
      assert.are.same({}, widget.heard)
    end)

    it("lets go of every key it holds, cancelled, as it is switched off, as focus goes and on unload", function()
      keyboard_core(ON)
      local widget = core.register(behaving_widget(true))
      login()
      core.on_keyboard(SEMICOLON, true, 0, false)
      core.on_command({ "keyboard", "off" })
      assert.are.same({ "left", false, true }, widget.heard[2])
      core.on_command({ "keyboard", "on" })
      core.on_keyboard(SEMICOLON, true, 0, false)
      core.on_focus(false)
      assert.are.same({ "left", false, true }, widget.heard[4])
      core.on_focus(true)
      core.on_keyboard(SEMICOLON, true, 0, false)
      core.on_unload()
      assert.are.same({ "left", false, true }, widget.heard[6])
    end)

    it("lets go of every key it holds, cancelled, when asked to", function()
      keyboard_core(ON)
      local widget = core.register(behaving_widget(true))
      login()
      core.on_keyboard(SEMICOLON, true, 0, false)
      core.release_keyboard()
      assert.are.same({ "left", false, true }, widget.heard[2])
    end)

    it("lets go without raising, whatever a component does with the let-go", function()
      keyboard_core(ON)
      local widget = core.register(behaving_widget(true))
      login()
      local let_go = 0
      widget.on_behavior = function(_, down)
        if not down then
          let_go = let_go + 1
          error("broken let-go", 0)
        end
        return true
      end
      core.on_keyboard(SEMICOLON, true, 0, false)
      assert.has_no.errors(core.release_keyboard)
      assert.are.equal(1, let_go)
    end)

    it("has nothing to let go of where the map was never built", function()
      deps, env = fakes.core_deps()
      core = new_core(deps)
      assert.has_no.errors(function()
        core.release_keyboard()
      end)
    end)

    it("leaves a key bound to a game key to type while the chat line is open", function()
      keyboard_core({ ["data/keyboard.lua"] = 'return { enabled = true, map = { f9 = "accept" } }' })
      chat = true
      assert.is_false(core.on_keyboard(F9, true, 0, false))
      core.on_keyboard(F9, false, 0, false)
      assert.are.same({}, keys)
      chat = false
      assert.is_true(core.on_keyboard(F9, true, 0, false))
      assert.are.same({ { "enter", true } }, keys)
    end)

    it("switches with its own verb and saves the file, with no character needed", function()
      keyboard_core()
      core.on_command({ "keyboard", "on" })
      assert.is_not_nil(env.said():find("keyboard: on", 1, true))
      assert.is_not_nil(env.fs.files["data/keyboard.lua"]:find("enabled = true", 1, true))
    end)

    it("says it did not load where there is none", function()
      core.on_command({ "keyboard" })
      assert.is_not_nil(env.said():find("the keyboard map did not load", 1, true))
    end)

    it("wants the keyboard for itself, with no component wanting it", function()
      keyboard_core()
      assert.is_true(core.wants_keyboard())
    end)

    it("is listed in help", function()
      core.on_command({ "help" })
      assert.is_not_nil(env.said():find("//hud keyboard", 1, true))
    end)
  end)

  describe("the render loop", function()
    it("ticks every attached component once per frame", function()
      local widget = core.register(bar())
      login()
      core.on_prerender()
      core.on_prerender()
      assert.are.equal(2, #widget.updates)
      assert.are.same({}, widget.updates[1])
    end)

    it("does not tick while logged out", function()
      local widget = core.register(bar())
      core.on_prerender()
      assert.are.equal(0, #widget.updates)
    end)

    it("keeps feeding a suppressed component so its data is current when it returns", function()
      local widget = core.register(bar())
      login()
      core.on_status_change(EVENT_STATUS)
      core.on_prerender()
      assert.is_true(#widget.updates > 0)
    end)

    it("forwards game events to every component", function()
      local widget = core.register(bar())
      login()
      core.dispatch("hp", 500, 600)
      assert.are.same({ "hp", 500, 600 }, widget.updates[#widget.updates])
    end)
  end)

  describe("layout mode", function()
    it("captures input while on and releases it when off", function()
      core.register(bar())
      login()
      core.on_command({ "layout" })
      assert.is_true(env.capture)
      assert.is_true(core.layout_active())
      core.on_command({ "setup" })
      assert.is_false(env.capture)
      assert.is_false(core.layout_active())
    end)

    it("previews and force-shows even a component switched off", function()
      env.fs.put("data/Azureblood/default/bar/layout.lua", "return { visible = false }")
      local widget = core.register(bar())
      login()
      core.on_command({ "layout" })
      assert.is_true(widget.shown)
      assert.is_true(widget.preview)

      core.on_command({ "layout" })
      assert.is_false(widget.shown)
      assert.is_false(widget.preview)
    end)

    it("draws a highlight over each widget, and clears it on the way out", function()
      core.register(bar("bar", 100, 200))
      login()
      assert.are.equal(0, #env.prims.images, "no overlay prims until the mode is used")

      core.on_command({ "layout" })
      local highlight = env.prims.images[1]
      assert.is_true(highlight.visible)
      assert.are.same({ 100, 200 }, { highlight.x, highlight.y })
      assert.are.same({ 200, 100 }, { highlight.width, highlight.height })
      assert.are.equal("bar", env.prims.texts[1].last.text)

      core.on_command({ "layout" })
      assert.is_false(highlight.visible)
      assert.is_false(env.prims.texts[1].visible)
    end)

    it("follows the widget as it is dragged", function()
      core.register(bar("bar", 100, 200))
      login()
      core.on_command({ "layout" })
      core.on_mouse(LEFT_DOWN, 150, 250)
      core.on_mouse(MOVE, 400, 500)
      assert.are.same({ 350, 450 }, { env.prims.images[1].x, env.prims.images[1].y })
    end)

    it("marks a widget the right-click toggle has switched off", function()
      core.register(bar())
      login()
      core.on_command({ "layout" })
      core.on_mouse(RIGHT_DOWN, 150, 250)
      assert.is_not_nil(env.prims.texts[1].last.text:lower():find("hidden"))
    end)

    it("clears the highlight while something is suppressing", function()
      core.register(bar())
      login()
      core.on_command({ "layout" })
      core.on_status_change(EVENT_STATUS)
      assert.is_false(env.prims.images[1].visible)
    end)

    it("needs a character before it will start", function()
      core.register(bar())
      core.on_command({ "layout" })
      assert.is_false(core.layout_active())
      assert.is_not_nil(env.said():lower():find("log in"))
    end)

    it("drags a widget and writes the new position to its own config file", function()
      local widget = core.register(bar("bar", 100, 200))
      login()
      core.on_command({ "layout" })

      assert.is_true(core.on_mouse(LEFT_DOWN, 150, 250))
      assert.is_true(core.on_mouse(MOVE, 400, 500))
      assert.is_true(core.on_mouse(LEFT_UP, 400, 500))

      assert.are.same({ 350, 450 }, widget.pos)
      assert.is_not_nil(env.fs.files["data/Azureblood/default/bar/layout.lua"]:find("x = 350", 1, true))
    end)

    -- The other half of the split: core owns layout.lua, so a drag writes that
    -- and nothing else. Flushing the component's table here would persist edits
    -- it has not asked to keep.
    it("writes only the layout file when a drag moves a widget", function()
      local widget = core.register(bar("bar", 100, 200))
      login()
      widget.config.compact = "unsaved"

      core.on_command({ "layout" })
      core.on_mouse(LEFT_DOWN, 150, 250)
      core.on_mouse(LEFT_UP, 400, 400)
      core.on_command({ "layout" })

      assert.is_not_nil(env.fs.files["data/Azureblood/default/bar/layout.lua"])
      assert.is_nil(env.fs.files["data/Azureblood/default/bar/config.lua"], "a drag is not the component's save")
    end)

    it("scales with the wheel and saves", function()
      local widget = core.register(bar())
      login()
      core.on_command({ "layout" })
      assert.is_true(core.on_mouse(WHEEL, 150, 250, 120))
      assert.are.equal(2.2, widget.scale)
      assert.is_not_nil(env.fs.files["data/Azureblood/default/bar/layout.lua"]:find("scale = 2.2", 1, true))
    end)

    it("toggles a widget off with a right click and saves", function()
      local widget = core.register(bar())
      login()
      core.on_command({ "layout" })
      assert.is_true(core.on_mouse(RIGHT_DOWN, 150, 250))
      assert.is_true(widget.shown, "still force-shown while positioning")
      assert.is_not_nil(env.fs.files["data/Azureblood/default/bar/layout.lua"]:find("visible = false", 1, true))

      core.on_command({ "layout" })
      assert.is_false(widget.shown)
    end)

    it("ignores input the game has already blocked", function()
      core.register(bar())
      login()
      core.on_command({ "layout" })
      assert.is_false(core.on_mouse(LEFT_DOWN, 150, 250, 0, true))
      assert.is_false(core.on_mouse(MOVE, 400, 500))
    end)

    it("ignores mouse input while something is suppressing, so hidden widgets cannot be dragged", function()
      local widget = core.register(bar("bar", 100, 200))
      login()
      core.on_command({ "layout" })
      core.on_status_change(EVENT_STATUS)
      assert.is_false(core.on_mouse(LEFT_DOWN, 150, 250))
      core.on_mouse(MOVE, 400, 500)
      assert.are.same({ 100, 200 }, widget.pos)
    end)

    it("ignores mouse input entirely when the mode is off", function()
      core.register(bar())
      login()
      assert.is_false(core.on_mouse(LEFT_DOWN, 150, 250))
    end)

    it("frees the grid while CTRL is held", function()
      local widget = core.register(bar("bar", 100, 200))
      login()
      core.on_command({ "layout" })
      core.on_keyboard(29, true)
      core.on_mouse(LEFT_DOWN, 150, 250)
      core.on_mouse(MOVE, 404, 456)
      assert.are.same({ 354, 406 }, widget.pos)
    end)

    it("leaves the mode on logout so a re-login is not stuck in it", function()
      core.register(bar())
      login()
      core.on_command({ "layout" })
      core.on_logout()
      assert.is_false(core.layout_active())
      assert.is_false(env.capture)
    end)
  end)

  describe("commands", function()
    it("answers a bare command with help", function()
      core.on_command({})
      assert.is_not_nil(env.said():find("//hud layout", 1, true))
    end)

    it("reports every component with its state", function()
      core.register(bar("bar", 100, 200))
      login()
      core.on_command({ "list" })
      local said = env.said()
      assert.is_not_nil(said:find("bar", 1, true))
      assert.is_not_nil(said:find("100", 1, true))
    end)

    it("reports a hand-edited non-boolean visible the way the screen reads it", function()
      env.fs.put("data/Azureblood/default/bar/layout.lua", "return { visible = 1 }")
      local widget = core.register(bar())
      login()
      assert.is_false(widget.shown)
      core.on_command({ "list" })
      assert.is_not_nil(env.said():find("hidden", 1, true), "said: " .. env.said())
    end)

    it("says so when there are no components", function()
      core.on_command({ "list" })
      assert.is_not_nil(env.said():lower():find("no components"))
    end)

    it("shows and hides a component, saving each time", function()
      local widget = core.register(bar())
      login()
      core.on_command({ "hide", "bar" })
      assert.is_false(widget.shown)
      assert.is_not_nil(env.fs.files["data/Azureblood/default/bar/layout.lua"]:find("visible = false", 1, true))

      core.on_command({ "show", "BAR" })
      assert.is_true(widget.shown)
      assert.is_not_nil(env.fs.files["data/Azureblood/default/bar/layout.lua"]:find("visible = true", 1, true))
    end)

    it("resets one component back to its defaults", function()
      local widget = core.register(bar("bar", 100, 200))
      login()
      core.on_command({ "layout" })
      core.on_mouse(LEFT_DOWN, 150, 250)
      core.on_mouse(LEFT_UP, 800, 800)
      core.on_command({ "layout" })

      core.on_command({ "reset", "bar" })
      assert.are.same({ 100, 200 }, widget.pos)
      assert.is_not_nil(widget.config, "the component is re-attached to the fresh config")
    end)

    -- Reset is scoped to the slot the player is in: another slot's copy of the
    -- same component is a separate configuration and is left alone.
    it("resets one component in the active slot only", function()
      local widget = core.register(bar("bar", 100, 200))
      login()
      core.on_command({ "slot", "create", "raid" })
      env.fs.put("data/Azureblood/raid/bar/layout.lua", "return { pos = { x = 700, y = 700 } }")

      core.on_command({ "reset", "bar" })
      assert.is_not_nil(env.fs.files["data/Azureblood/raid/bar/layout.lua"], "another slot must survive")
      core.on_command({ "slot", "raid" })
      assert.are.same({ 700, 700 }, widget.pos)
    end)

    it("resets everything at once", function()
      local one = core.register(fakes.widget("one", placed(10, 10)))
      local two = core.register(fakes.widget("two", placed(20, 20)))
      login()
      core.on_command({ "hide", "one" })
      core.on_command({ "hide", "two" })
      core.on_command({ "reset", "all" })
      assert.is_true(one.shown)
      assert.is_true(two.shown)
    end)

    it("needs a character before it will change anything", function()
      core.register(bar())
      core.on_command({ "hide", "bar" })
      assert.is_not_nil(env.said():lower():find("log in"))
    end)

    it("passes unrecognised arguments to the component that owns them", function()
      local widget = core.register(bar())
      widget.handle_command = function(args)
        return "got " .. table.concat(args, " ")
      end
      login()
      core.on_command({ "bar", "width", "150" })
      assert.is_not_nil(env.said():find("got width 150", 1, true))
    end)

    -- A component whose answer is a list -- an ordering, a search result -- has
    -- nowhere to put it in one chat line, and FFXI's chat does not wrap on \n.
    it("says every line of a component's answer when it replies with a list", function()
      local widget = core.register(bar())
      widget.handle_command = function()
        return { "first line", "second line" }
      end
      login()
      core.on_command({ "bar", "list" })
      assert.is_not_nil(env.said():find("first line", 1, true))
      assert.is_not_nil(env.said():find("second line", 1, true))
    end)

    it("says nothing for a component that answers with an empty list", function()
      local widget = core.register(bar())
      widget.handle_command = function()
        return {}
      end
      login()
      local before = #env.chat
      core.on_command({ "bar", "quiet" })
      assert.are.equal(before, #env.chat)
    end)

    it("refuses a component command while logged out, rather than losing the change", function()
      local widget = core.register(bar())
      widget.handle_command = function()
        return "changed"
      end
      core.on_command({ "bar", "width", "200" })
      assert.is_not_nil(env.said():lower():find("log in"))
      assert.is_nil(env.said():find("changed", 1, true))
    end)

    it("says a component takes no commands rather than swallowing them", function()
      core.register(bar())
      login()
      core.on_command({ "bar", "width" })
      assert.is_not_nil(env.said():lower():find("no commands"))
    end)

    it("reports unknown input", function()
      core.on_command({ "bogus" })
      assert.is_not_nil(env.said():find("bogus", 1, true))
      assert.is_not_nil(env.said():find("//hud help", 1, true))
    end)
  end)

  describe("layout slots", function()
    local widget

    before_each(function()
      widget = core.register(bar("bar", 100, 200))
      login()
    end)

    -- Grabs the widget wherever it currently is, so this still works after a
    -- slot switch has moved it.
    local function move_to(x, y)
      core.on_command({ "layout" })
      core.on_mouse(LEFT_DOWN, widget.pos[1] + 50, widget.pos[2] + 50)
      core.on_mouse(LEFT_UP, x + 50, y + 50)
      core.on_command({ "layout" })
    end

    it("starts on the default slot and lists it as active", function()
      core.on_command({ "slot", "list" })
      local said = env.said()
      assert.is_not_nil(said:find("default", 1, true))
      assert.is_not_nil(said:lower():find("active"))
    end)

    it("creates a slot from the active one without switching to it", function()
      move_to(300, 400)
      core.on_command({ "slot", "create", "raid" })

      assert.is_not_nil(env.fs.files["data/Azureblood/raid/bar/layout.lua"])
      core.on_command({ "slot", "list" })
      assert.is_not_nil(env.said():find("raid", 1, true))
      assert.are.same({ 300, 400 }, widget.pos, "creating must not move anything")
    end)

    it("switches between slots, restoring each one's layout", function()
      move_to(300, 400)
      core.on_command({ "slot", "create", "raid" })
      core.on_command({ "slot", "raid" })
      move_to(600, 700)
      assert.are.same({ 600, 700 }, widget.pos)

      core.on_command({ "slot", "default" })
      assert.are.same({ 300, 400 }, widget.pos)
      core.on_command({ "slot", "raid" })
      assert.are.same({ 600, 700 }, widget.pos)
    end)

    it("remembers the active slot across a re-login", function()
      core.on_command({ "slot", "create", "raid" })
      core.on_command({ "slot", "raid" })
      core.on_logout()
      login()
      core.on_command({ "slot", "list" })
      assert.is_not_nil(env.said():find("raid  (active)", 1, true), "said: " .. env.said())
    end)

    it("gives a component with no entry for the slot its default layout", function()
      core.on_command({ "slot", "create", "raid" })
      core.on_command({ "slot", "raid" })
      local late = core.register(fakes.widget("late", placed(11, 22)))
      assert.are.same({ 11, 22 }, late.pos)
    end)

    it("falls back to the default slot when the stored active slot is nonsense", function()
      env.fs.put("data/Azureblood/core.lua", "return { slot = 7 }")
      core.on_logout()
      login()
      assert.has_no.errors(function()
        core.on_command({ "slot", "list" })
      end)
      assert.is_not_nil(env.said():find("default  (active)", 1, true), "said: " .. env.said())
    end)

    it("keeps every component's slots in step", function()
      local clock = core.register(fakes.widget("clock", placed(10, 20)))
      core.on_command({ "slot", "create", "raid" })
      core.on_command({ "slot", "raid" })

      for _, name in ipairs({ "bar", "clock" }) do
        assert.is_not_nil(env.fs.files["data/Azureblood/raid/" .. name .. "/layout.lua"], name)
      end

      move_to(500, 500)
      assert.are.same({ 10, 20 }, clock.pos, "the other component keeps its own layout")

      core.on_command({ "slot", "default" })
      assert.are.same({ 100, 200 }, widget.pos)
      assert.are.same({ 10, 20 }, clock.pos)

      core.on_command({ "slot", "delete", "raid" })
      for _, name in ipairs({ "bar", "clock" }) do
        assert.is_nil(env.fs.files["data/Azureblood/raid/" .. name .. "/layout.lua"], name)
      end
    end)

    -- A slot is a directory now, and one made by hand can be capitalised
    -- however the player likes.
    it("matches a hand-made slot directory whatever its case", function()
      env.fs.put("data/Azureblood/default/bar/layout.lua", "return { pos = { x = 1, y = 2 } }")
      env.fs.put("data/Azureblood/Raid/bar/layout.lua", "return { pos = { x = 300, y = 400 } }")
      core.on_logout()
      login()

      core.on_command({ "slot", "raid" })
      assert.are.same({ 300, 400 }, widget.pos)
      assert.is_nil(env.said():lower():find("no layout slot"))

      core.on_command({ "slot", "default" })
      core.on_command({ "slot", "delete", "RAID" })
      assert.is_nil(env.fs.files["data/Azureblood/Raid/bar/layout.lua"])
    end)

    -- The decision behind the whole directory layout: a slot scopes the
    -- component's own configuration too, not just where it is drawn.
    it("gives each slot its own component config", function()
      widget.config.compact = "from-default"
      widget.save()
      core.on_command({ "slot", "create", "raid" })
      core.on_command({ "slot", "raid" })
      assert.are.equal("from-default", widget.config.compact, "a new slot is a copy of the active one")

      widget.config.compact = "from-raid"
      widget.save()
      core.on_command({ "slot", "default" })
      assert.are.equal("from-default", widget.config.compact)
      core.on_command({ "slot", "raid" })
      assert.are.equal("from-raid", widget.config.compact)
    end)

    -- core.lua and the directory listing are two different sources, and a hand
    -- edit can disagree with the disk about case. Reading as two slots would
    -- list the same slot twice and let the active one be deleted.
    it("treats a stored slot name and its directory as one slot whatever the case", function()
      env.fs.put("data/Azureblood/Raid/bar/layout.lua", "return { pos = { x = 300, y = 400 } }")
      env.fs.put("data/Azureblood/core.lua", "return { slot = 'raid' }")
      core.on_logout()
      login()

      env.forget()
      core.on_command({ "slot", "list" })
      local _, listed = env.said():lower():gsub("raid", "")
      assert.are.equal(1, listed, "listed twice: " .. env.said())
      assert.is_not_nil(env.said():lower():find("active"), "and marked active: " .. env.said())

      core.on_command({ "slot", "delete", "RAID" })
      assert.is_not_nil(env.said():lower():find("active"), "the active slot must not be deletable")
      assert.is_not_nil(env.fs.files["data/Azureblood/Raid/bar/layout.lua"])
    end)

    it("refuses to create a slot whose name differs only by case", function()
      core.on_command({ "slot", "create", "raid" })
      core.on_command({ "slot", "create", "RAID" })
      assert.is_not_nil(env.said():lower():find("already"))
    end)

    it("refuses to switch to a slot that does not exist, and lists the ones that do", function()
      core.on_command({ "slot", "nope" })
      local said = env.said()
      assert.is_not_nil(said:find("nope", 1, true))
      assert.is_not_nil(said:find("default", 1, true))
    end)

    it("refuses to create a slot twice", function()
      core.on_command({ "slot", "create", "raid" })
      core.on_command({ "slot", "create", "raid" })
      assert.is_not_nil(env.said():lower():find("already"))
    end)

    it("deletes a slot", function()
      core.on_command({ "slot", "create", "raid" })
      core.on_command({ "slot", "delete", "raid" })
      assert.is_nil(env.fs.files["data/Azureblood/raid/bar/layout.lua"])
    end)

    -- `os.remove` refuses a directory outright on Windows, so deleting a slot
    -- empties its tree and leaves the directories standing. A slot that is
    -- only empty directories is not a slot.
    it("stops listing a deleted slot, though its directories survive the delete", function()
      core.on_command({ "slot", "create", "raid" })
      core.on_command({ "slot", "delete", "raid" })
      assert.is_true(env.fs.is_dir("data/Azureblood/raid"), "the directory itself cannot be removed")

      env.forget()
      core.on_command({ "slot", "list" })
      assert.is_nil(env.said():find("raid", 1, true), "said: " .. env.said())

      env.forget()
      core.on_command({ "slot", "create", "raid" })
      assert.is_nil(env.said():lower():find("already"), "and the name is free again: " .. env.said())
    end)

    -- What a pre-slot install left beside core.lua: `data/<Char>/crossbar/`
    -- full of per-job binding files. A slot holds component directories; a
    -- directory of loose files is something else.
    it("does not offer a directory of loose files as a slot", function()
      env.fs.put("data/Azureblood/crossbar/WAR.lua", "return {}")
      core.on_command({ "slot", "list" })
      assert.is_nil(env.said():find("crossbar", 1, true), "said: " .. env.said())
    end)

    -- core.lua is hand-editable and `//hud copy` imports another character's,
    -- and the name becomes a path segment that `//hud reset` deletes inside.
    it("refuses a stored slot name that is not a plain word", function()
      env.fs.put("data/Azureblood/core.lua", "return { slot = '../Bravo' }")
      core.on_logout()
      login()

      core.on_command({ "hide", "bar" })
      assert.is_nil(env.fs.files["data/Azureblood/../Bravo/bar/layout.lua"], "must not escape the character's dir")
      assert.is_not_nil(env.fs.files["data/Azureblood/default/bar/layout.lua"])
    end)

    it("says so when the new slot could not be written, instead of claiming success", function()
      env.fs.fail_write_paths["data/Azureblood/raid/bar/layout.lua"] = true
      core.on_command({ "slot", "create", "raid" })
      assert.is_not_nil(env.said():lower():find("could not"), "said: " .. env.said())
    end)

    it("says so when the active slot could not be written down to be copied", function()
      env.fs.fail_writes = true
      core.on_command({ "slot", "create", "raid" })
      -- The wording matters: lib/settings warns about each failed write through
      -- the same chat, so "could not" alone would pass without this guard.
      assert.is_not_nil(env.said():find("nothing to copy", 1, true), "said: " .. env.said())
      assert.is_nil(env.said():find("created from", 1, true), "and it must not claim success")
      env.fs.fail_writes = false
      env.forget()
      core.on_command({ "slot", "list" })
      assert.is_nil(env.said():find("raid", 1, true), "an unwritten slot must not be listed")
    end)

    -- A re-issued switch used to re-attach every component, which on the
    -- crossbar rebuilds its state and drops a countdown in flight.
    it("changes nothing when the active slot is switched to again", function()
      widget.config.compact = "unsaved"
      core.on_command({ "slot", "default" })
      assert.are.equal("unsaved", widget.config.compact, "no re-attach, so an unsaved edit survives")
      assert.is_not_nil(env.said():lower():find("already"), "said: " .. env.said())
    end)

    it("lists a differently-cased default directory first all the same", function()
      -- `Battle` sorts before `Default`, so only the hoist can put default first.
      env.fs.put("data/Azureblood/Default/bar/layout.lua", "return { pos = { x = 1, y = 2 } }")
      env.fs.put("data/Azureblood/Battle/bar/layout.lua", "return { pos = { x = 3, y = 4 } }")
      core.on_logout()
      login()

      env.forget()
      core.on_command({ "slot", "list" })
      local said = env.said()
      assert.is_true(said:lower():find("default", 1, true) < said:find("Battle", 1, true), "said: " .. said)
    end)

    -- active_slot() answers `default` for a stored value it rejects, so without
    -- this the bad value sits in core.lua with nothing able to overwrite it.
    it("repairs an invalid stored slot name when its fallback is switched to", function()
      env.fs.put("data/Azureblood/core.lua", "return { slot = '../Bravo' }")
      core.on_logout()
      login()

      core.on_command({ "slot", "default" })
      local written = env.fs.files["data/Azureblood/core.lua"]
      assert.is_nil(written:find("Bravo", 1, true), "wrote: " .. written)
      assert.is_not_nil(env.said():lower():find("already"), "and it is still a no-op switch")
    end)

    it("says so when the copy found nothing to write, instead of claiming success", function()
      local listing = deps.list_dir
      deps.list_dir = function(path)
        return path ~= "data/Azureblood/default" and listing(path) or nil
      end

      core.on_command({ "slot", "create", "raid" })
      assert.is_nil(env.said():find("created from", 1, true), "said: " .. env.said())
      assert.is_not_nil(env.said():lower():find("nothing"), "said: " .. env.said())
    end)

    it("refuses to delete the default slot", function()
      core.on_command({ "slot", "delete", "default" })
      assert.is_not_nil(env.said():lower():find("cannot be deleted"))
    end)

    it("refuses to delete the active slot", function()
      core.on_command({ "slot", "create", "raid" })
      core.on_command({ "slot", "raid" })
      core.on_command({ "slot", "delete", "raid" })
      assert.is_not_nil(env.said():lower():find("active"))
      core.on_command({ "slot", "list" })
      assert.is_not_nil(env.said():find("raid", 1, true))
    end)

    it("refuses to delete a slot that never existed", function()
      core.on_command({ "slot", "delete", "nope" })
      assert.is_not_nil(env.said():find("nope", 1, true))
    end)

    it("needs a character before it will touch slots", function()
      core.on_logout()
      core.on_command({ "slot", "create", "raid" })
      assert.is_not_nil(env.said():lower():find("log in"))
    end)
  end)

  describe("copying one character's configuration onto another", function()
    local widget

    before_each(function()
      env.fs.put("data/Alpha/default/bar/layout.lua", "return { pos = { x = 40, y = 50 } }")
      env.fs.put("data/Alpha/core.lua", "return { snap = 25 }")
      env.fs.put("data/Alpha/default/bar/extra.lua", "return { deep = true }")
      widget = core.register(bar("bar", 100, 200))
      login("Azureblood")
    end)

    it("copies every file, including a component's own directory", function()
      core.on_command({ "copy", "Alpha", "Bravo" })
      assert.is_not_nil(env.fs.files["data/Bravo/default/bar/layout.lua"]:find("x = 40", 1, true))
      assert.are.equal("return { snap = 25 }", env.fs.files["data/Bravo/core.lua"])
      assert.are.equal("return { deep = true }", env.fs.files["data/Bravo/default/bar/extra.lua"])
    end)

    it("needs no confirmation", function()
      core.on_command({ "copy", "Alpha", "Bravo" })
      assert.is_not_nil(env.fs.files["data/Bravo/default/bar/layout.lua"])
    end)

    it("wipes the destination first, so nothing of its own survives", function()
      env.fs.put("data/Bravo/default/clock/config.lua", "return { stale = true }")
      env.fs.put("data/Bravo/raid/clock/config.lua", "return { alsostale = true }")

      core.on_command({ "copy", "Alpha", "Bravo" })
      assert.is_nil(env.fs.files["data/Bravo/default/clock/config.lua"], "a file the source lacks must not survive")
      assert.is_nil(env.fs.files["data/Bravo/raid/clock/config.lua"], "nor a slot the source lacks")
      assert.is_not_nil(env.fs.files["data/Bravo/default/bar/layout.lua"])
    end)

    it("leaves other characters alone", function()
      env.fs.put("data/Charlie/default/bar/config.lua", "return { mine = true }")
      core.on_command({ "copy", "Alpha", "Bravo" })
      assert.are.equal("return { mine = true }", env.fs.files["data/Charlie/default/bar/config.lua"])
    end)

    it("reloads and re-applies when the destination is the character being played", function()
      core.on_command({ "copy", "Alpha", "Azureblood" })
      assert.are.same({ 40, 50 }, widget.pos)
      assert.is_not_nil(widget.config)
    end)

    -- settings.reload() re-reads every component under the slot that was active
    -- a moment ago; the copied core.lua can name another one.
    it("follows the copied core.lua onto its own active slot", function()
      env.fs.put("data/Alpha/core.lua", "return { slot = 'raid' }")
      env.fs.put("data/Alpha/raid/bar/layout.lua", "return { pos = { x = 600, y = 700 } }")

      core.on_command({ "copy", "Alpha", "Azureblood" })
      assert.are.same({ 600, 700 }, widget.pos)
      core.on_command({ "slot", "list" })
      assert.is_not_nil(env.said():find("raid  (active)", 1, true), "said: " .. env.said())
    end)

    it("does not disturb the running HUD when copying to someone else", function()
      core.on_command({ "copy", "Alpha", "Bravo" })
      assert.are.same({ 100, 200 }, widget.pos)
    end)

    it("copies from the character being played too", function()
      core.on_command({ "hide", "bar" })
      core.on_command({ "copy", "Azureblood", "Bravo" })
      assert.is_not_nil(env.fs.files["data/Bravo/default/bar/layout.lua"]:find("visible = false", 1, true))
    end)

    it("matches both character names case-insensitively", function()
      core.on_command({ "copy", "alpha", "AZUREBLOOD" })
      assert.are.same({ 40, 50 }, widget.pos)
    end)

    it("lists the characters it knows when the source is unknown", function()
      core.on_command({ "copy", "Nobody", "Bravo" })
      local said = env.said()
      assert.is_not_nil(said:find("Nobody", 1, true))
      assert.is_not_nil(said:find("Alpha", 1, true))
      assert.is_nil(env.fs.files["data/Bravo/default/bar/layout.lua"])
    end)

    it("refuses a destination that is not a plain character name", function()
      -- Defence in depth: the parser rejects these, but the destination is
      -- deleted before it is written, so core does not take it on trust.
      for _, bad in ipairs({ "..", ".", "../..", "bar/baz" }) do
        core.on_command({ "copy", "Alpha", bad })
      end
      assert.is_not_nil(env.fs.files["data/Alpha/default/bar/layout.lua"], "the source must be untouched")
      assert.is_not_nil(env.said():lower():find("character name"))
    end)

    it("refuses to copy a character onto itself", function()
      core.on_command({ "copy", "Alpha", "alpha" })
      assert.is_not_nil(env.said():lower():find("same character"))
    end)

    it("says so when a file could not be copied, instead of claiming success", function()
      env.fs.fail_write_paths["data/Bravo/default/bar/layout.lua"] = true
      core.on_command({ "copy", "Alpha", "Bravo" })
      assert.is_not_nil(env.said():lower():find("could not"))
    end)

    it("does not walk the . and .. entries a directory listing may include", function()
      env.fs.dot_entries = true
      assert.has_no.errors(function()
        core.on_command({ "copy", "Alpha", "Bravo" })
      end)
      assert.is_not_nil(env.fs.files["data/Bravo/default/bar/layout.lua"])
    end)
  end)
  describe("unload", function()
    it("destroys every component and drops the registry", function()
      local widget = core.register(bar())
      login()
      core.on_unload()
      assert.are.equal(1, widget.destroyed)
      assert.are.same({}, core.names())
    end)

    it("disposes the layout-mode overlays too", function()
      core.register(bar())
      login()
      core.on_command({ "layout" })
      core.on_unload()
      assert.are.equal(1, env.prims.images[1].destroyed)
      assert.are.equal(1, env.prims.texts[1].destroyed)
    end)

    it("releases input capture", function()
      core.register(bar())
      login()
      core.on_command({ "layout" })
      core.on_unload()
      assert.is_false(env.capture)
    end)
  end)

  -- Touchpoint 1: a component may consume the keyboard by declaring an
  -- optional `on_keyboard(key, down, flags, blocked) -> block` member. Core
  -- delivers every event and propagates a `true` out to Windower.
  describe("buffs", function()
    local resources = { buffs = { [33] = { en = "Haste" }, [632] = { en = "Black Sanctus" } } }

    local function buffs_core()
      deps, env = fakes.core_deps({ resources = resources })
      core = new_core(deps)
    end

    it("lists the verb in help", function()
      core.on_command({ "help" })
      assert.is_not_nil(env.said():find("//hud buffs", 1, true))
    end)

    it("refuses while logged out", function()
      core.on_command({ "buffs", "active" })
      assert.is_not_nil(env.said():lower():find("log in"))
    end)

    -- Sorted by the shipped priority, not by id: Black Sanctus (632) outranks
    -- Haste (33) there. Empty slots (255) are dropped.
    it("lists the player's buffs by id and name in shipped order", function()
      buffs_core()
      login()
      env.player.buffs = { 33, 255, 632 }
      core.on_command({ "buffs", "active" })
      local said = env.said()
      local sanctus = said:find("632  Black Sanctus", 1, true)
      local haste = said:find("33  Haste", 1, true)
      assert.is_not_nil(sanctus)
      assert.is_not_nil(haste)
      assert.is_true(sanctus < haste)
      assert.is_not_nil(said:find("2 buff(s)", 1, true))
    end)

    it("says so when the player has no buffs", function()
      buffs_core()
      login()
      env.player.buffs = { 255, 255 }
      core.on_command({ "buffs", "active" })
      assert.is_not_nil(env.said():lower():find("no buffs"))
    end)

    it("names a buff by id without the resources", function()
      login()
      env.player.buffs = { 33 }
      core.on_command({ "buffs", "active" })
      assert.is_not_nil(env.said():find("33  buff 33", 1, true))
    end)

    it("routes a component's buff verbs to its handle_buffs, words untouched", function()
      local widget = core.register(bar())
      local got
      widget.handle_buffs = function(args)
        got = args
        return { "first", "second" }
      end
      login()
      core.on_command({ "buffs", "bar", "Main", "top", "Haste" })
      assert.are.same({ "Main", "top", "Haste" }, got)
      assert.is_not_nil(env.said():find("first", 1, true))
      assert.is_not_nil(env.said():find("second", 1, true))
    end)

    it("says a component draws no buffs rather than swallowing the verb", function()
      local widget = core.register(bar())
      widget.handle_command = function()
        return "handled as a plain command"
      end
      login()
      core.on_command({ "buffs", "bar", "top", "Haste" })
      assert.is_not_nil(env.said():lower():find("draws no buffs"))
      assert.is_nil(env.said():find("plain command", 1, true))
    end)

    --[[ A component cannot reach a sibling, so one buff order reaches another
         component through core: every OTHER component declaring
         `adopt_buff_order` is handed it, and one without the member is not
         asked. The answer is how many took it, so the sender's reply cannot
         claim a replacement nobody made. ]]
    it("hands a changed buff order to every other component that adopts one, counting who took it", function()
      local source = core.register(bar("source"))
      local follower = core.register(bar("follower", 300, 200))
      local declining = core.register(bar("declining", 500, 200))
      core.register(bar("bystander", 700, 200))
      local adopted, echoed, declined = {}, {}, 0
      source.adopt_buff_order = function(priority)
        echoed[#echoed + 1] = priority
        return true
      end
      follower.adopt_buff_order = function(priority)
        adopted[#adopted + 1] = priority
        return true
      end
      declining.adopt_buff_order = function()
        declined = declined + 1
        return false
      end
      login()
      local order = { [15] = 1 }
      assert.are.equal(1, core.buff_order_changed("source", order))
      assert.are.same({ order }, adopted)
      assert.are.same({}, echoed)
      assert.are.equal(1, declined)
      assert.is_nil(env.said():find("bystander", 1, true), "said: " .. env.said())
    end)

    --[[ It runs inside the sender's own handlers - a drop is the mouse
         handler, where five errors switch the mouse off for every component -
         so one receiver's error is said and swallowed, and the rest are still
         handed the order. ]]
    it("says a receiver's error rather than throwing it, and hands the rest the order", function()
      core.register(bar("source"))
      local broken = core.register(bar("broken", 300, 200))
      local follower = core.register(bar("follower", 500, 200))
      broken.adopt_buff_order = function()
        error("no buff settings")
      end
      local adopted = 0
      follower.adopt_buff_order = function()
        adopted = adopted + 1
        return true
      end
      login()
      local took
      assert.has_no.errors(function()
        took = core.buff_order_changed("source", { [15] = 1 })
      end)
      assert.are.equal(1, adopted)
      assert.are.equal(1, took, "the one that threw took nothing")
      assert.is_not_nil(env.said():find("broken", 1, true))
      assert.is_not_nil(env.said():find("no buff settings", 1, true))
    end)

    it("hands a buff order to nobody while logged out", function()
      core.register(bar("source"))
      local follower = core.register(bar("follower", 300, 200))
      local called = false
      follower.adopt_buff_order = function()
        called = true
        return true
      end
      assert.are.equal(0, core.buff_order_changed("source", { [15] = 1 }))
      assert.is_false(called)
    end)

    it("refuses a component's buff verbs while logged out", function()
      local widget = core.register(bar())
      local called = false
      widget.handle_buffs = function()
        called = true
      end
      core.on_command({ "buffs", "bar", "top", "Haste" })
      assert.is_false(called)
      assert.is_not_nil(env.said():lower():find("log in"))
    end)
  end)

  describe("component keyboard dispatch", function()
    local function keyboard_widget(name)
      local widget = bar(name)
      widget.keys = {}
      widget.block = false
      widget.on_keyboard = function(key, down, flags, blocked)
        widget.keys[#widget.keys + 1] = { key, down, flags, blocked }
        return widget.block
      end
      return widget
    end

    it("forwards the full event signature, not just key and down", function()
      local widget = core.register(keyboard_widget())
      login()
      core.on_keyboard(39, true, 4, false)
      assert.are.same({ 39, true, 4, false }, widget.keys[1])
    end)

    it("propagates a component's true return out to Windower", function()
      local widget = core.register(keyboard_widget())
      login()
      widget.block = true
      assert.is_true(core.on_keyboard(39, true, 0, false))
      widget.block = false
      assert.is_false(core.on_keyboard(39, false, 0, false))
    end)

    it("answers false when no component wants the keyboard", function()
      core.register(bar())
      login()
      assert.is_false(core.on_keyboard(39, true, 0, false))
    end)

    it("blocks when any one of several components does", function()
      local quiet = core.register(keyboard_widget("quiet"))
      local hungry = core.register(keyboard_widget("hungry"))
      login()
      hungry.block = true
      assert.is_true(core.on_keyboard(39, true, 0, false))
      assert.are.equal(1, #quiet.keys, "every keyboard component still sees the event")
    end)

    -- The mirror ordering: a block from an EARLIER component must survive the
    -- later ones answering false - the fold is an OR, not last-answer-wins.
    it("keeps an early component's block when a later one answers false", function()
      local hungry = core.register(keyboard_widget("hungry"))
      local quiet = core.register(keyboard_widget("quiet"))
      login()
      hungry.block = true
      assert.is_true(core.on_keyboard(39, true, 0, false))
      assert.are.equal(1, #quiet.keys, "the later component still sees the event")
    end)

    -- Pinned 2026-08-16: the inertness during layout mode lives inside the
    -- component's input module, NOT in dispatch going quiet - otherwise its
    -- dedicated keys could not stay blocked while anchors are placed.
    it("hands a later component the block an earlier one took, and the first the inbound flag", function()
      local first = core.register(keyboard_widget("first"))
      local second = core.register(keyboard_widget("second"))
      login()
      first.block = true
      assert.is_true(core.on_keyboard(2, true, 0, false))
      assert.is_false(first.keys[1][4], "the first sees what Windower said")
      assert.is_true(second.keys[1][4], "the second sees the first's claim")
      first.block = false
      core.on_keyboard(2, false, 0, false)
      assert.is_false(second.keys[2][4], "and nothing more once the claim is gone")
    end)

    it("keeps delivering, and honouring blocks, while layout mode is on", function()
      local widget = core.register(keyboard_widget())
      login()
      core.on_command({ "layout" })
      widget.block = true
      assert.is_true(core.on_keyboard(39, true, 0, false))
      assert.are.equal(1, #widget.keys)
    end)

    it("still tracks CTRL for the layout-mode grid while a component listens", function()
      local widget = core.register(keyboard_widget("grabby"))
      local mover = core.register(bar("mover"))
      login()
      core.on_command({ "layout" })
      core.on_keyboard(29, true, 0, false)
      core.on_mouse(LEFT_DOWN, mover.pos[1] + 50, mover.pos[2] + 50)
      core.on_mouse(MOVE, mover.pos[1] + 54, mover.pos[2] + 56)
      assert.are.same({ 104, 206 }, mover.pos, "CTRL must free the grid exactly as before")
      assert.is_true(#widget.keys > 0)
    end)

    -- Suppression hides the HUD; it must not hide the keyboard from the
    -- component, whose own guards decide what stays blocked (a latched
    -- release, the dedicated keys) while nothing fires.
    it("keeps delivering while suppressed", function()
      local widget = core.register(keyboard_widget())
      login()
      core.on_status_change(EVENT_STATUS)
      core.on_keyboard(39, true, 0, false)
      assert.are.equal(1, #widget.keys)
    end)

    it("keeps delivering while logged out, so a latched release is still swallowed", function()
      local widget = core.register(keyboard_widget())
      login()
      widget.block = true
      core.on_keyboard(39, true, 0, false)
      core.on_logout()
      core.on_keyboard(39, false, 0, false)
      assert.are.equal(2, #widget.keys)
    end)

    it("answers false and calls nobody after unload", function()
      local widget = core.register(keyboard_widget())
      login()
      core.on_unload()
      assert.is_false(core.on_keyboard(39, true, 0, false))
      assert.are.equal(0, #widget.keys)
    end)

    -- A keyboard consumer's input guards need to know what core knows: its
    -- suppression guard keys off the same resolver that hides the HUD.
    it("exposes the suppression the components are subject to", function()
      login()
      assert.is_false(core.suppressed())
      core.on_status_change(EVENT_STATUS)
      assert.is_true(core.suppressed())
      core.on_logout()
      assert.is_true(core.suppressed(), "logged out counts as suppressed")
    end)

    -- The other half of core.suppressed() for the same guards: suppression
    -- and a user hide both reach a widget as hide(), and only core can say
    -- which is which - disabled must outrank suppressed.
    it("exposes a component's user visibility, unmoved by suppression", function()
      core.register(bar())
      login()
      assert.is_true(core.component_visible("bar"))
      core.on_status_change(EVENT_STATUS)
      assert.is_true(core.component_visible("bar"), "suppression is not the user's hide")
      core.on_command({ "hide", "bar" })
      assert.is_false(core.component_visible("bar"), "the user's hide is, even mid-suppression")
      core.on_command({ "show", "bar" })
      assert.is_true(core.component_visible("bar"))
      assert.is_false(core.component_visible("nobody"))
    end)

    it("reports whether any registered component wants the keyboard", function()
      assert.is_false(core.wants_keyboard())
      core.register(keyboard_widget())
      assert.is_true(core.wants_keyboard())
      core.on_unload()
      assert.is_false(core.wants_keyboard())
    end)
  end)

  -- Touchpoint 3: same shape for the mouse, for edit-mode UI. Unlike the
  -- keyboard, layout mode owns the mouse outright while it is on - entering
  -- layout mode exits edit mode, so the two never contend.
  describe("component mouse dispatch", function()
    local function mouse_widget(name)
      local widget = bar(name)
      widget.mice = {}
      widget.block = false
      widget.on_mouse = function(mouse_type, x, y, delta, extra)
        -- `extra` catches a fifth argument the contract does not promise:
        -- core answers a blocked event itself, so a component only ever sees
        -- events nobody has taken - there is no `blocked` to forward.
        widget.mice[#widget.mice + 1] = { mouse_type, x, y, delta, extra }
        return widget.block
      end
      return widget
    end

    it("forwards mouse events to a component that asks, and propagates its block", function()
      local widget = core.register(mouse_widget())
      login()
      widget.block = true
      assert.is_true(core.on_mouse(LEFT_DOWN, 10, 20, 0, false))
      assert.are.same({ LEFT_DOWN, 10, 20, 0 }, widget.mice[1])
      widget.block = false
      assert.is_false(core.on_mouse(MOVE, 11, 21, 0, false))
    end)

    -- Blocker first: the fold across components is an OR, so a later false
    -- must not overwrite an earlier block.
    it("keeps an early component's block when a later one answers false", function()
      local hungry = core.register(mouse_widget("hungry"))
      local quiet = core.register(mouse_widget("quiet"))
      login()
      hungry.block = true
      assert.is_true(core.on_mouse(LEFT_DOWN, 10, 20, 0, false))
      assert.are.equal(1, #quiet.mice, "the later component still sees the event")
    end)

    it("gives layout mode the mouse while it is on, not the component", function()
      local widget = core.register(mouse_widget())
      login()
      core.on_command({ "layout" })
      core.on_mouse(LEFT_DOWN, widget.pos[1] + 50, widget.pos[2] + 50)
      assert.are.equal(0, #widget.mice)
    end)

    it("passes nothing a prior addon already blocked", function()
      local widget = core.register(mouse_widget())
      login()
      assert.is_false(core.on_mouse(LEFT_DOWN, 10, 20, 0, true))
      assert.are.equal(0, #widget.mice)
    end)

    it("passes nothing while something is suppressing", function()
      local widget = core.register(mouse_widget())
      login()
      core.on_status_change(EVENT_STATUS)
      assert.is_false(core.on_mouse(LEFT_DOWN, 10, 20, 0, false))
      assert.are.equal(0, #widget.mice)
    end)

    it("answers false and calls nobody after unload", function()
      local widget = core.register(mouse_widget())
      login()
      core.on_unload()
      assert.is_false(core.on_mouse(LEFT_DOWN, 10, 20, 0, false))
      assert.are.equal(0, #widget.mice)
    end)

    it("reports whether any registered component wants the mouse", function()
      assert.is_false(core.wants_mouse())
      core.register(mouse_widget())
      assert.is_true(core.wants_mouse())
    end)
  end)

  -- Touchpoint 2: a component exposing `anchors() -> {names}` keeps pos and
  -- scale per anchor inside its layout file; core applies, clamps, describes
  -- and overlays each anchor on its own. `visible` stays per component.
  -- Widgets without `anchors()` take the paths above unchanged.
  describe("multi-anchor components", function()
    local ANCHORS = { "top", "bottom" }

    local function anchored_defaults()
      return {
        layout = {
          anchors = {
            top = { pos = { x = 100, y = 100 }, scale = 1 },
            bottom = { pos = { x = 400, y = 600 }, scale = 1 },
          },
          visible = true,
        },
      }
    end

    local function cross(names)
      return fakes.widget("cross", anchored_defaults(), names or ANCHORS)
    end

    it("applies each anchor's own position and scale from the defaults", function()
      local widget = core.register(cross())
      login()
      assert.are.same({ 100, 100 }, widget.anchor.top.pos)
      assert.are.same({ 400, 600 }, widget.anchor.bottom.pos)
      assert.are.equal(1, widget.anchor.top.scale)
      assert.is_true(widget.shown)
    end)

    it("pulls a stored anchor that is off screen back into reach, alone", function()
      env.fs.put(
        "data/Azureblood/default/cross/layout.lua",
        "return { anchors = { bottom = { pos = { x = 5000, y = 4000 } } } }"
      )
      local widget = core.register(cross())
      login()
      assert.are.same({ 1720, 980 }, widget.anchor.bottom.pos)
      assert.are.same({ 100, 100 }, widget.anchor.top.pos, "the on-screen anchor must not move")
    end)

    it("repairs an anchor scale below the floor in the stored state", function()
      env.fs.put("data/Azureblood/default/cross/layout.lua", "return { anchors = { top = { scale = 0.05 } } }")
      local widget = core.register(cross())
      login()
      assert.are.equal(0.25, widget.anchor.top.scale)
      assert.are.equal(1, widget.anchor.bottom.scale)
    end)

    it("lists every anchor's position and scale", function()
      core.register(cross())
      login()
      core.on_command({ "list" })
      local said = env.said()
      assert.is_not_nil(said:find("cross", 1, true), "said: " .. said)
      assert.is_not_nil(said:find("top", 1, true))
      assert.is_not_nil(said:find("bottom", 1, true))
      assert.is_not_nil(said:find("400,600", 1, true), "said: " .. said)
    end)

    it("drags one anchor in layout mode and persists it without moving the other", function()
      local widget = core.register(cross())
      login()
      core.on_command({ "layout" })
      assert.is_true(core.on_mouse(LEFT_DOWN, 450, 650))
      assert.is_true(core.on_mouse(MOVE, 750, 850))
      assert.is_true(core.on_mouse(LEFT_UP, 750, 850))

      assert.are.same({ 700, 800 }, widget.anchor.bottom.pos)
      assert.are.same({ 100, 100 }, widget.anchor.top.pos)
      local written = env.fs.files["data/Azureblood/default/cross/layout.lua"]
      assert.is_not_nil(written:find("x = 700", 1, true), "wrote: " .. written)
      assert.is_not_nil(written:find("x = 100", 1, true), "the other anchor keeps its place on disk")
    end)

    it("scales one anchor with the wheel and saves", function()
      local widget = core.register(cross())
      login()
      core.on_command({ "layout" })
      assert.is_true(core.on_mouse(WHEEL, 150, 150, 120))
      assert.are.equal(2.2, widget.anchor.top.scale)
      assert.are.equal(1, widget.anchor.bottom.scale)
      assert.is_not_nil(env.fs.files["data/Azureblood/default/cross/layout.lua"]:find("scale = 2.2", 1, true))
    end)

    it("right-click on any anchor toggles the whole component off", function()
      local widget = core.register(cross())
      login()
      core.on_command({ "layout" })
      assert.is_true(core.on_mouse(RIGHT_DOWN, 450, 650))
      assert.is_true(widget.shown, "still force-shown while positioning")
      assert.is_not_nil(env.fs.files["data/Azureblood/default/cross/layout.lua"]:find("visible = false", 1, true))
      core.on_command({ "layout" })
      assert.is_false(widget.shown)
    end)

    --[[ Per-anchor visibility. The widget's own `visible` still governs the
         whole of it; an anchor's is a second, narrower switch stored beside
         its pos and scale, and ABSENT there means shown. ]]
    it("takes one hidden anchor down and leaves the rest on screen", function()
      env.fs.put(
        "data/Azureblood/default/cross/layout.lua",
        "return { anchors = { bottom = { pos = { x = 400, y = 600 }, scale = 1, visible = false } } }"
      )
      local widget = core.register(cross())
      login()
      assert.is_false(widget.anchor.bottom.shown)
      assert.is_true(widget.anchor.top.shown)
      assert.is_true(widget.shown, "the widget itself is still on screen")
    end)

    --[[ The mirror of "anchored defaults, no anchors() member" below: the
         member is there and the defaults are not anchored, so there is no
         anchor state to address. Core falls back to the whole-widget show
         rather than leaving a registered component silently off screen. ]]
    it("shows a widget that declares anchors its defaults never seeded", function()
      local widget = core.register(fakes.widget("odd", { layout = { pos = { x = 10, y = 20 }, scale = 1 } }, ANCHORS))
      login()
      assert.is_true(widget.shown)
    end)

    it("takes every anchor down through the widget's own switch", function()
      local widget = core.register(cross())
      login()
      core.on_command({ "hide", "cross" })
      assert.is_false(widget.shown)
    end)

    it("force-shows a hidden anchor in layout mode", function()
      env.fs.put(
        "data/Azureblood/default/cross/layout.lua",
        "return { anchors = { bottom = { pos = { x = 400, y = 600 }, scale = 1, visible = false } } }"
      )
      local widget = core.register(cross())
      login()
      core.on_command({ "layout" })
      assert.is_true(widget.shown)
      core.on_command({ "layout" })
      assert.is_false(widget.anchor.bottom.shown, "and back down when the mode ends")
    end)

    it("hides and shows one anchor by name from //hud, persisting each", function()
      local widget = core.register(cross())
      login()
      core.on_command({ "hide", "cross", "bottom" })
      assert.is_false(widget.anchor.bottom.shown)
      assert.is_true(widget.anchor.top.shown)
      assert.is_true(widget.shown)
      local written = env.fs.files["data/Azureblood/default/cross/layout.lua"]
      assert.is_not_nil(written:find("visible = false", 1, true), "wrote: " .. written)

      core.on_command({ "show", "cross", "bottom" })
      assert.is_true(widget.anchor.bottom.shown)
    end)

    -- The two switches are independent, so this is not an error - but a
    -- command that draws nothing and says nothing is indistinguishable from
    -- one that failed.
    it("says the widget itself is off when an anchor is shown under it", function()
      local widget = core.register(cross())
      login()
      core.on_command({ "hide", "cross" })
      core.on_command({ "show", "cross", "bottom" })
      local said = env.said()
      assert.is_not_nil(said:find("//hud show cross", 1, true), "said: " .. said)
      assert.is_false(widget.shown, "and the widget stays off")
    end)

    it("says nothing of the sort when the widget is on", function()
      core.register(cross())
      login()
      core.on_command({ "hide", "cross", "bottom" })
      assert.is_nil(env.said():find("//hud show cross", 1, true), "said: " .. env.said())
    end)

    it("refuses an anchor name the component does not have", function()
      core.register(cross())
      login()
      core.on_command({ "hide", "cross", "middle" })
      local said = env.said()
      assert.is_not_nil(said:find("middle", 1, true), "said: " .. said)
      assert.is_not_nil(said:find("top", 1, true), "the names it does have are worth saying")
    end)

    it("refuses an anchor name on a component that has none", function()
      core.register(fakes.widget("bar"))
      login()
      core.on_command({ "hide", "bar", "top" })
      assert.is_not_nil(env.said():find("no anchors", 1, true), "said: " .. env.said())
    end)

    it("lists each anchor's own state beside its placement", function()
      env.fs.put(
        "data/Azureblood/default/cross/layout.lua",
        "return { anchors = { bottom = { pos = { x = 400, y = 600 }, scale = 1, visible = false } } }"
      )
      core.register(cross())
      login()
      core.on_command({ "list" })
      local said = env.said()
      assert.is_not_nil(said:find("bottom - hidden", 1, true), "said: " .. said)
      assert.is_not_nil(said:find("top - shown", 1, true), "said: " .. said)
    end)

    it("hides one anchor with SHIFT + right-click in layout mode", function()
      local widget = core.register(cross())
      login()
      core.on_command({ "layout" })
      core.on_keyboard(DIK_SHIFT, true)
      assert.is_true(core.on_mouse(RIGHT_DOWN, 450, 650))
      assert.is_true(widget.shown, "still force-shown while positioning")
      local written = env.fs.files["data/Azureblood/default/cross/layout.lua"]
      assert.is_not_nil(written:find("visible = false", 1, true), "wrote: " .. written)

      core.on_command({ "layout" })
      assert.is_false(widget.anchor.bottom.shown)
      assert.is_true(widget.anchor.top.shown)
      assert.is_true(widget.shown)
    end)

    it("greys a hidden anchor's highlight and leaves its siblings lit", function()
      env.fs.put(
        "data/Azureblood/default/cross/layout.lua",
        "return { anchors = { bottom = { pos = { x = 400, y = 600 }, scale = 1, visible = false } } }"
      )
      core.register(cross())
      login()
      core.on_command({ "layout" })
      assert.are.equal("cross:top", env.prims.texts[1].last.text)
      assert.are.equal("cross:bottom (hidden)", env.prims.texts[2].last.text)
    end)

    it("draws one highlight per anchor, named for it, and clears them on exit", function()
      core.register(cross())
      login()
      core.on_command({ "layout" })
      assert.are.equal(2, #env.prims.images)
      assert.are.same({ 100, 100 }, { env.prims.images[1].x, env.prims.images[1].y })
      assert.are.same({ 400, 600 }, { env.prims.images[2].x, env.prims.images[2].y })
      assert.are.equal("cross:top", env.prims.texts[1].last.text)
      assert.are.equal("cross:bottom", env.prims.texts[2].last.text)

      core.on_command({ "layout" })
      assert.is_false(env.prims.images[1].visible)
      assert.is_false(env.prims.images[2].visible)
    end)

    it("clears every anchor's highlight while something is suppressing", function()
      core.register(cross())
      login()
      core.on_command({ "layout" })
      core.on_status_change(EVENT_STATUS)
      assert.is_false(env.prims.images[1].visible)
      assert.is_false(env.prims.images[2].visible)
    end)

    -- The CB2 stand-in registered the anchored slot schema before the
    -- framework understood it, so layout repair fabricated and persisted a
    -- spurious top-level pos/scale. CB3 tolerates the residue and sheds it on
    -- the first write.
    it("drops a stray top-level pos and scale on the first write", function()
      env.fs.put(
        "data/Azureblood/default/cross/layout.lua",
        "return { pos = { x = 0, y = 0 }, scale = 1, visible = true, "
          .. "anchors = { top = { pos = { x = 100, y = 100 }, scale = 1 }, "
          .. "bottom = { pos = { x = 400, y = 600 }, scale = 1 } } }"
      )
      core.register(cross())
      login()

      core.on_command({ "hide", "cross" })
      local written = env.fs.files["data/Azureblood/default/cross/layout.lua"]
      assert.is_nil(written:find("x = 0", 1, true), "wrote: " .. written)
    end)

    it("skips an anchor the component lists but its defaults do not", function()
      local widget = core.register(cross({ "top", "bottom", "ghost" }))
      assert.has_no.errors(function()
        login()
        core.on_command({ "list" })
      end)
      assert.is_nil(widget.anchor.ghost, "nothing must be applied to an anchor with no state")
      assert.are.same({ 100, 100 }, widget.anchor.top.pos)
    end)

    it("skips a widget whose defaults are anchored but which exposes no anchors()", function()
      -- Anchored defaults with no anchors() member. layout.repair strips the
      -- top-level pos, so the single-anchor apply must skip the mismatch
      -- rather than crash on it.
      local widget = core.register(fakes.widget("odd", anchored_defaults()))
      assert.has_no.errors(function()
        login()
      end)
      assert.is_nil(widget.pos, "nothing must be applied through the mismatch")
      assert.is_true(widget.shown)
    end)

    it("lists the mismatched widget without its unplaceable position", function()
      core.register(fakes.widget("odd", anchored_defaults()))
      login()
      assert.has_no.errors(function()
        core.on_command({ "list" })
      end)
      assert.is_not_nil(env.said():find("odd - shown", 1, true), "said: " .. env.said())
    end)

    it("treats a non-table anchors() answer as a single-anchor component", function()
      local widget = fakes.widget("odd", placed(100, 200))
      widget.anchors = function()
        return 5
      end
      core.register(widget)
      assert.has_no.errors(function()
        login()
      end)
      assert.are.same({ 100, 200 }, widget.pos)
    end)

    it("keeps a named slot's anchors apart from the default slot's", function()
      local widget = core.register(cross())
      login()
      core.on_command({ "slot", "create", "raid" })
      core.on_command({ "slot", "raid" })
      core.on_command({ "layout" })
      core.on_mouse(LEFT_DOWN, 450, 650)
      core.on_mouse(LEFT_UP, 750, 850)
      core.on_command({ "layout" })
      assert.are.same({ 700, 800 }, widget.anchor.bottom.pos)

      core.on_command({ "slot", "default" })
      assert.are.same({ 400, 600 }, widget.anchor.bottom.pos)
    end)
  end)

  -- Touchpoint 5: a component declaring `wants_store = true` is attached with
  -- a third argument, a store accessor over its own config directory. The
  -- others see exactly what they always did.
  describe("directory config store", function()
    local function store_widget(name)
      local widget = bar(name)
      widget.wants_store = true
      return widget
    end

    it("hands a store accessor to a component that claims the directory form", function()
      local widget = core.register(store_widget())
      login()
      assert.is_not_nil(widget.store)
      assert.is_true(widget.store.save("WAR", { active_set = 2 }))
      -- Beside the two files core owns, never into them: nothing has persisted
      -- either at this point, and a store save must not be what creates one.
      assert.is_nil(env.fs.files["data/Azureblood/default/bar/config.lua"])
      assert.is_nil(env.fs.files["data/Azureblood/default/bar/layout.lua"])
      assert.is_not_nil(env.fs.files["data/Azureblood/default/bar/WAR.lua"])
      assert.are.same({ active_set = 2 }, widget.store.load("WAR"))
    end)

    it("passes no store to a component that does not claim it", function()
      local widget = core.register(bar())
      login()
      assert.is_not_nil(widget.config)
      assert.is_nil(widget.store)
    end)

    it("attaches with the store on a login after registration too", function()
      local widget = core.register(store_widget())
      assert.is_nil(widget.store)
      login()
      assert.is_not_nil(widget.store)
    end)

    it("clears the directory on reset and re-attaches with a working store", function()
      local widget = core.register(store_widget())
      login()
      widget.store.save("WAR", { active_set = 5 })
      core.on_command({ "reset", "bar" })
      assert.is_nil(env.fs.files["data/Azureblood/default/bar/WAR.lua"], "reset must not leave per-job files behind")
      assert.is_nil(widget.store.load("WAR"))
      assert.is_true(widget.store.save("WAR", { active_set = 1 }))
    end)

    it("gives each slot its own store, copied when the slot is created", function()
      local widget = core.register(store_widget())
      login()
      widget.store.save("WAR", { active_set = 5 })

      core.on_command({ "slot", "create", "raid" })
      assert.is_not_nil(env.fs.files["data/Azureblood/raid/bar/WAR.lua"], "the store copies with the slot")

      core.on_command({ "slot", "raid" })
      assert.are.same({ active_set = 5 }, widget.store.load("WAR"))
      widget.store.save("WAR", { active_set = 8 })

      core.on_command({ "slot", "default" })
      assert.are.same({ active_set = 5 }, widget.store.load("WAR"), "the other slot's bindings are untouched")
    end)

    it("rebuilds the store after //hud copy, so copied files are not shadowed by a stale cache", function()
      env.fs.put("data/Alpha/default/bar/config.lua", "return {}")
      env.fs.put("data/Alpha/default/bar/WAR.lua", "return { active_set = 7 }")
      local widget = core.register(store_widget())
      login()
      widget.store.save("WAR", { active_set = 1 })
      core.on_command({ "copy", "Alpha", "Azureblood" })
      assert.are.equal(7, widget.store.load("WAR").active_set)
    end)
  end)

  describe("the action service", function()
    local calls, service

    local function fake_service()
      calls = {}
      service = {
        config = {
          delay = 5,
        },
        travel = {
          delay = function()
            return service.config.delay
          end,
        },
      }
      function service.config_defaults()
        return {
          delay = 5,
        }
      end
      function service.warp(all)
        calls[#calls + 1] = { "warp", all }
      end
      function service.builtin(name)
        calls[#calls + 1] = { "builtin", name }
        if name == "mr" then
          return "no mount here"
        end
        return nil
      end
      function service.tick()
        calls[#calls + 1] = { "tick" }
      end
      function service.on_logout()
        calls[#calls + 1] = { "logout" }
      end
      return service
    end

    local function service_core(overrides)
      overrides = overrides or {}
      overrides.actions = fake_service()
      deps, env = fakes.core_deps(overrides)
      core = new_core(deps)
    end

    it("lists the verbs in help", function()
      service_core()
      core.on_command({ "help" })
      for _, verb in ipairs({ "warp", "mr", "sneak", "invisible", "draw", "delay", "wsgate" }) do
        assert.is_not_nil(env.said():find("//hud " .. verb, 1, true), verb .. " missing from help")
      end
      assert.is_nil(env.said():find("//hud retry", 1, true), "retry is gone")
    end)

    it("refuses the action verbs while logged out", function()
      service_core()
      core.on_command({ "warp" })
      assert.is_not_nil(env.said():lower():find("log in"))
      assert.are.same({}, calls)
    end)

    it("hands warp and warp all to the service", function()
      service_core()
      login()
      core.on_command({ "warp" })
      core.on_command({ "warp", "all" })
      assert.are.same({ { "warp", false }, { "warp", true } }, calls)
    end)

    it("runs a built-in and says the hint it answers", function()
      service_core()
      login()
      core.on_command({ "draw" })
      assert.are.same({ { "builtin", "draw" } }, calls)
      env.forget()
      core.on_command({ "mr" })
      assert.is_not_nil(env.said():find("no mount here", 1, true))
      env.forget()
      core.on_command({ "sneak" })
      assert.are.equal("", env.said(), "a press that went says nothing, and throws nothing")
    end)

    it("lists reraise in help and hands it to the service", function()
      service_core()
      core.on_command({ "help" })
      assert.is_not_nil(env.said():find("//hud reraise", 1, true))
      login()
      core.on_command({ "reraise" })
      assert.are.same({ { "builtin", "reraise" } }, calls)
    end)

    describe("assist", function()
      -- The service's answer to a target, as it would say it.
      local function answers_assist()
        service.assist = function(target)
          calls[#calls + 1] = { "assist", target }
          return "assist: " .. target
        end
      end

      it("is listed in help", function()
        service_core()
        core.on_command({ "help" })
        assert.is_not_nil(env.said():find("//hud assist [<target>]", 1, true))
      end)

      it("is a press when bare, which needs a character", function()
        service_core()
        core.on_command({ "assist" })
        assert.is_not_nil(env.said():lower():find("log in"))
        assert.are.same({}, calls)
        login()
        core.on_command({ "assist" })
        assert.are.same({ { "builtin", "assist" } }, calls)
      end)

      it("hands a target to the service and says its answer, with no character", function()
        service_core()
        answers_assist()
        core.on_command({ "assist", "Bob" })
        assert.are.same({ { "assist", "Bob" } }, calls)
        assert.is_not_nil(env.said():find("assist: Bob", 1, true))
      end)

      it("says so when the service did not load, target or none", function()
        deps, env = fakes.core_deps()
        core = new_core(deps)
        core.on_command({ "assist", "Bob" })
        assert.is_not_nil(env.said():lower():find("action service"))
        env.forget()
        login()
        core.on_command({ "assist" })
        assert.is_not_nil(env.said():lower():find("action service"))
      end)
    end)

    it("says so when the service did not load", function()
      deps, env = fakes.core_deps()
      core = new_core(deps)
      login()
      core.on_command({ "warp" })
      assert.is_not_nil(env.said():lower():find("action service"))
    end)

    it("seeds the service's tuning into core.lua at login", function()
      service_core()
      login()
      local written = env.fs.files["data/Azureblood/core.lua"]
      assert.is_not_nil(written:find("delay", 1, true))
      assert.are.equal(5, core.config().delay)
    end)

    it("reports and sets the travel delay", function()
      service_core()
      login()
      core.on_command({ "delay" })
      assert.is_not_nil(env.said():find("travel delay: 5 seconds", 1, true))
      core.on_command({ "delay", "0" })
      assert.are.equal(0, core.config().delay)
      env.forget()
      core.on_command({ "delay", "soon" })
      assert.is_not_nil(env.said():find("delay <seconds>", 1, true))
      assert.are.equal(0, core.config().delay)
    end)

    describe("the wsgate verb", function()
      -- A service that carries the range gate over core's own config, as the
      -- real one does.
      local function gate_core()
        service_core()
        service.wsgate = new_wsgate({
          config = function()
            return core.config()
          end,
        })
        login()
        env.forget()
      end

      it("reports the range in force, the shipped one until one is set", function()
        gate_core()
        core.on_command({ "wsgate" })
        assert.is_not_nil(env.said():find("weaponskill gate: 10 yalms - zero switches it off", 1, true), env.said())
      end)

      it("sets the range, and writes it to core.lua", function()
        gate_core()
        core.on_command({ "wsgate", "14" })
        assert.are.equal(14, core.config().wsgate)
        assert.is_not_nil(env.fs.files["data/Azureblood/core.lua"]:find("wsgate = 14", 1, true))
        assert.is_not_nil(env.said():find("weaponskill gate: 14 yalms", 1, true), env.said())
      end)

      it("switches the gate off at zero, and says so when asked again", function()
        gate_core()
        core.on_command({ "wsgate", "0" })
        assert.are.equal(0, core.config().wsgate)
        assert.is_not_nil(env.said():find("weaponskill gate: off", 1, true), env.said())
        env.forget()
        core.on_command({ "wsgate" })
        assert.is_not_nil(env.said():find("weaponskill gate: off", 1, true), env.said())
      end)

      it("refuses what is no distance, and writes nothing", function()
        for _, words in ipairs({ { "far" }, { "-1" }, { "nan" }, { "inf" }, { "12", "yalms" } }) do
          gate_core()
          core.on_command({ "wsgate", unpack(words) })
          assert.is_not_nil(env.said():find("wsgate <yalms>", 1, true), table.concat(words, " "))
          assert.is_nil(core.config().wsgate, table.concat(words, " "))
        end
      end)

      it("is not seeded into core.lua, so a gate nobody set follows the shipped range", function()
        gate_core()
        assert.is_nil(core.config().wsgate)
      end)

      --[[ The queue is what asks the gate, so with the queue off nothing is
           cancelled whatever the range says, and the reply must not read as
           if it were (from review, 2026-12-30). ]]
      describe("with the action queue off", function()
        local function idle_core()
          gate_core()
          service.queue = {
            mode = function()
              return "off"
            end,
          }
        end

        it("says the gate is idle when asked for the range", function()
          idle_core()
          core.on_command({ "wsgate" })
          assert.is_not_nil(
            env.said():find("weaponskill gate: 10 yalms - idle while the action queue is off", 1, true),
            env.said()
          )
        end)

        it("says so when a range is set too", function()
          idle_core()
          core.on_command({ "wsgate", "14" })
          assert.are.equal(14, core.config().wsgate)
          assert.is_not_nil(
            env.said():find("weaponskill gate: 14 yalms - idle while the action queue is off", 1, true),
            env.said()
          )
        end)

        it("says nothing of the queue where the gate is switched off itself", function()
          idle_core()
          core.on_command({ "wsgate", "0" })
          assert.is_not_nil(env.said():find("weaponskill gate: off", 1, true), env.said())
          assert.is_nil(env.said():find("queue", 1, true), env.said())
        end)
      end)

      it("says nothing of the queue while the queue is on", function()
        gate_core()
        service.queue = {
          mode = function()
            return "on"
          end,
        }
        core.on_command({ "wsgate" })
        assert.is_not_nil(env.said():find("weaponskill gate: 10 yalms - zero switches it off", 1, true), env.said())
      end)

      it("needs a character, as the delay does", function()
        service_core()
        core.on_command({ "wsgate" })
        assert.is_not_nil(env.said():lower():find("log in"))
      end)
    end)

    describe("the autospelltier verb, gone now each binding says for itself", function()
      -- A service that carries the tier walk, as the real one does.
      local function tier_core()
        service_core()
        service.spell_tier = new_spell_tier({})
        login()
        env.forget()
      end

      it("is not in help", function()
        tier_core()
        core.on_command({ "help" })
        assert.is_nil(env.said():find("autospelltier", 1, true))
      end)

      it("is answered as any word core does not know, and writes nothing", function()
        tier_core()
        core.on_command({ "autospelltier", "on" })
        assert.is_not_nil(env.said():find("unknown command 'autospelltier'", 1, true), env.said())
        assert.is_nil(core.config().autospelltier)
      end)
    end)

    describe("the queue verb", function()
      local function queue_core()
        service_core()
        service.queue = new_queue({
          now = function()
            return 0
          end,
          config = function()
            return core.config()
          end,
        })
        login()
      end

      it("is in help", function()
        queue_core()
        core.on_command({ "help" })
        assert.is_not_nil(env.said():find("//hud queue [on|debug|off]", 1, true))
      end)

      it("reports the mode", function()
        queue_core()
        env.forget()
        core.on_command({ "queue" })
        assert.is_not_nil(env.said():find("action queue: off", 1, true))
      end)

      it("answers with the mode in force, which is off with no packets coming", function()
        queue_core()
        service.queue = new_queue({
          no_packets = true,
          now = function()
            return 0
          end,
          config = function()
            return core.config()
          end,
        })
        env.forget()
        core.on_command({ "queue", "on" })
        assert.is_not_nil(env.said():find("action queue: off", 1, true))
        assert.are.equal("on", core.config().queue, "what was asked for waits for a repaired install")
      end)

      it("sets each mode, in any case, and saves it", function()
        queue_core()
        for _, word in ipairs({ "on", "DEBUG", "off" }) do
          env.forget()
          core.on_command({ "queue", word })
          assert.are.equal(word:lower(), core.config().queue)
          assert.is_not_nil(env.said():find("action queue: " .. word:lower(), 1, true))
          assert.is_not_nil(env.fs.files["data/Azureblood/core.lua"]:find('queue = "' .. word:lower(), 1, true))
        end
      end)

      it("refuses any other word and changes nothing", function()
        queue_core()
        core.on_command({ "queue", "on" })
        env.forget()
        core.on_command({ "queue", "maybe" })
        assert.is_not_nil(env.said():find("queue [on|debug|off]", 1, true))
        assert.are.equal("on", core.config().queue)
      end)

      it("refuses a second word and changes nothing", function()
        queue_core()
        env.forget()
        core.on_command({ "queue", "on", "now" })
        assert.is_not_nil(env.said():find("queue [on|debug|off]", 1, true))
        assert.is_nil(core.config().queue)
      end)

      describe("lock", function()
        local USAGE = "queue lock [<kind> <seconds>]"

        it("is in help", function()
          queue_core()
          core.on_command({ "help" })
          assert.is_not_nil(env.said():find("//hud queue lock", 1, true))
        end)

        it("lists every lock in force", function()
          queue_core()
          env.forget()
          core.on_command({ "queue", "lock" })
          for _, expected in ipairs({
            "spell 2.7",
            "weaponskill 2.4",
            "ability 0.5",
            "item 1,",
            "ranged 1",
            "interrupted 2.7",
          }) do
            assert.is_not_nil(env.said():find(expected, 1, true), expected)
          end
        end)

        it("reports one", function()
          queue_core()
          env.forget()
          core.on_command({ "queue", "lock", "spell" })
          assert.is_not_nil(env.said():find("spell lock: 2.7 seconds", 1, true))
        end)

        it("sets one, in any case, and saves it", function()
          queue_core()
          env.forget()
          core.on_command({ "queue", "lock", "SPELL", "2.4" })
          assert.are.equal(2.4, core.config().queue_locks.spell)
          assert.is_not_nil(env.said():find("spell lock: 2.4 seconds", 1, true))
          assert.is_not_nil(env.fs.files["data/Azureblood/core.lua"]:find("queue_locks", 1, true))
        end)

        it("seeds nothing, so a lock never set follows the shipped length", function()
          queue_core()
          assert.is_nil(core.config().queue_locks)
        end)

        it("leaves the others alone", function()
          queue_core()
          core.on_command({ "queue", "lock", "spell", "2.4" })
          core.on_command({ "queue", "lock", "item", "1.2" })
          assert.are.same({ spell = 2.4, item = 1.2 }, core.config().queue_locks)
        end)

        it("rounds to a tenth, what the window steps in", function()
          queue_core()
          core.on_command({ "queue", "lock", "spell", "2.46" })
          assert.are.equal(2.5, core.config().queue_locks.spell)
        end)

        it("takes both ends of its range", function()
          queue_core()
          core.on_command({ "queue", "lock", "spell", "0" })
          assert.are.equal(0, core.config().queue_locks.spell)
          core.on_command({ "queue", "lock", "spell", "5" })
          assert.are.equal(5, core.config().queue_locks.spell)
        end)

        for _, bad in ipairs({ "soon", "-0.1", "5.1", "inf", "nan" }) do
          it("refuses " .. bad .. " and changes nothing", function()
            queue_core()
            env.forget()
            core.on_command({ "queue", "lock", "spell", bad })
            assert.is_not_nil(env.said():find(USAGE, 1, true))
            assert.is_nil(core.config().queue_locks)
          end)
        end

        it("refuses a kind it does not know", function()
          queue_core()
          env.forget()
          core.on_command({ "queue", "lock", "magic", "2" })
          assert.is_not_nil(env.said():find(USAGE, 1, true))
          assert.is_nil(core.config().queue_locks)
        end)

        it("refuses a further word", function()
          queue_core()
          env.forget()
          core.on_command({ "queue", "lock", "spell", "2", "now" })
          assert.is_not_nil(env.said():find(USAGE, 1, true))
          assert.is_nil(core.config().queue_locks)
        end)

        it("replaces a stored table that is not one", function()
          queue_core()
          core.config().queue_locks = "broken"
          core.on_command({ "queue", "lock", "spell", "2.4" })
          assert.are.same({ spell = 2.4 }, core.config().queue_locks)
        end)

        it("leaves the mode alone", function()
          queue_core()
          core.on_command({ "queue", "debug" })
          core.on_command({ "queue", "lock", "spell", "2.4" })
          assert.are.equal("debug", core.config().queue)
        end)
      end)
    end)

    it("ticks the service once per frame, before any component", function()
      service_core()
      local widget = bar("bar")
      widget.update = function(event)
        if event == nil then
          calls[#calls + 1] = { "component" }
        end
      end
      core.register(widget)
      login()
      core.on_prerender()
      local order = {}
      for _, call in ipairs(calls) do
        order[#order + 1] = call[1]
      end
      assert.are.same({ "tick", "component" }, order)
    end)

    it("tells the service about a logout", function()
      service_core()
      login()
      core.on_logout()
      assert.are.same({ { "logout" } }, calls)
    end)
  end)

  --[[ `//hud config`: core's third config mode. The window itself has its
       own spec; this is what core does around it - what it lists, where a
       click goes, and how it shares the screen with the other modes. It is
       driven the way a player drives it: by clicking the texts it draws. ]]
  describe("the settings window", function()
    local service

    -- The tuning the real service reads is core's own config, so this one
    -- reads it too: a change made through the window shows up in the panel.
    local function fake_service()
      service = { binders_closed = 0 }
      function service.config_defaults()
        return {
          delay = 5,
        }
      end
      service.travel = {
        delay = function()
          return core.config().delay
        end,
      }
      function service.tick() end
      function service.on_logout() end
      function service.close_edit_all()
        service.binders_closed = service.binders_closed + 1
      end
      return service
    end

    local function service_core()
      deps, env = fakes.core_deps({ actions = fake_service() })
      core = new_core(deps)
    end

    -- A component that declares a panel, and records what reaches it.
    local function gauge(name)
      local widget = fakes.widget(name or "gauge", placed(100, 200))
      widget.settings = { loud = false, size = 3 }
      widget.commands, widget.buff_commands, widget.mice = {}, {}, {}
      function widget.config_panel()
        return {
          rows = {
            { label = "Loud", kind = "toggle", value = widget.settings.loud, command = { "loud" } },
            {
              label = "Size",
              kind = "stepper",
              value = widget.settings.size,
              min = 1,
              max = 5,
              step = 1,
              command = { "size" },
            },
            { label = "Filter", kind = "toggle", value = false, command = { "filter" }, route = "buffs" },
          },
        }
      end
      function widget.handle_command(args)
        widget.commands[#widget.commands + 1] = args
        if args[1] == "loud" then
          widget.settings.loud = args[2] == "on"
        elseif args[1] == "size" then
          widget.settings.size = tonumber(args[2])
        end
        return widget.name .. " " .. table.concat(args, " ")
      end
      function widget.handle_buffs(args)
        widget.buff_commands[#widget.buff_commands + 1] = args
        return { "filter set", "a second line" }
      end
      function widget.on_mouse(...)
        widget.mice[#widget.mice + 1] = { ... }
        return true
      end
      return widget
    end

    local function live_text(label, y)
      for _, prim in ipairs(env.prims.texts) do
        if prim.visible and prim.destroyed == 0 and prim.last.text == label and (y == nil or prim.y == y) then
          return prim
        end
      end
      return nil
    end

    local function click_at(x, y)
      core.on_mouse(LEFT_DOWN, x, y, 0, false)
      return core.on_mouse(LEFT_UP, x, y, 0, false)
    end

    local function click_text(label)
      local prim = assert(live_text(label), label .. " is not on screen")
      return click_at(prim.x + 2, prim.y + 2)
    end

    -- The control drawn level with a row's label.
    local function click_control(row, control)
      local label = assert(live_text(row), row .. " is not on screen")
      local prim = assert(live_text(control, label.y), control .. " is not beside " .. row)
      return click_at(prim.x + 2, prim.y + 2)
    end

    local function live_prims()
      local count = 0
      for _, prim in ipairs(env.prims.all) do
        if prim.destroyed == 0 then
          count = count + 1
        end
      end
      return count
    end

    describe("the verb", function()
      it("needs a character", function()
        core.on_command({ "config" })
        assert.is_not_nil(env.said():lower():find("log in"))
        assert.is_false(core.config_active())
      end)

      it("opens the window, takes the mouse and says how to leave", function()
        login()
        core.on_command({ "config" })
        assert.is_true(core.config_active())
        assert.is_true(env.capture)
        assert.is_not_nil(live_text("XIVHud settings"))
        assert.is_not_nil(env.said():find("//hud config", 1, true))
      end)

      it("closes it again, giving the mouse back and leaving no prim behind", function()
        login()
        core.on_command({ "config" })
        core.on_command({ "config" })
        assert.is_false(core.config_active())
        assert.is_false(env.capture)
        assert.are.equal(0, live_prims())
      end)

      it("closes from the window's own X too", function()
        login()
        core.on_command({ "config" })
        click_text("[ X ]")
        assert.is_false(core.config_active())
        assert.is_false(env.capture)
      end)

      it("is listed in help", function()
        core.on_command({ "help" })
        assert.is_not_nil(env.said():find("//hud config", 1, true))
      end)
    end)

    describe("the menu", function()
      it("lists global first, then the components that declare a panel, and no others", function()
        core.register(bar("plain"))
        core.register(gauge("gauge"))
        core.register(gauge("dial"))
        login()
        core.on_command({ "config" })
        local global, first, second = live_text("> global"), live_text("  gauge"), live_text("  dial")
        assert.is_true(global.y < first.y and first.y < second.y, "in registration order")
        assert.is_nil(live_text("  plain"))
      end)

      it("opens on the panel the command names, by name or alias", function()
        local widget = gauge("gauge")
        widget.alias = "gg"
        core.register(widget)
        login()
        core.on_command({ "config", "gg" })
        assert.is_not_nil(live_text("> gauge"))
        assert.is_not_nil(live_text("Loud"))
      end)

      it("moves an open window to the panel the command names, rather than closing it", function()
        core.register(gauge("gauge"))
        login()
        core.on_command({ "config" })
        core.on_command({ "config", "gauge" })
        assert.is_true(core.config_active())
        assert.is_not_nil(live_text("> gauge"))
        core.on_command({ "config", "global" })
        assert.is_not_nil(live_text("> global"))
      end)

      it("says so for a component with no panel, and opens nothing", function()
        core.register(bar("plain"))
        login()
        core.on_command({ "config", "plain" })
        assert.is_not_nil(env.said():find("plain has no settings in the window", 1, true))
        assert.is_false(core.config_active())
      end)
    end)

    describe("the global panel", function()
      it("carries the cutscene switch alone when the action service did not load", function()
        login()
        core.on_command({ "config" })
        assert.is_not_nil(live_text("Hide in cutscenes"))
        assert.is_nil(live_text("Travel delay (seconds)"))
      end)

      it("carries no gamepad switch where the bridge did not load", function()
        login()
        core.on_command({ "config" })
        assert.is_nil(live_text("Gamepad"))
      end)

      local function pad_core(reader)
        local pad = {}
        function pad.config_defaults()
          return { enabled = false }
        end
        function pad.poll()
          return {}
        end
        function pad.available()
          return reader
        end
        function pad.enabled()
          return core.gamepad_config().enabled == true
        end
        function pad.status()
          return pad.enabled() and "gamepad: on" or "gamepad: off"
        end
        function pad.set_enabled(on)
          core.gamepad_config().enabled = on
        end
        pad.broken = {}
        function pad.problems()
          return pad.broken
        end
        deps, env = fakes.core_deps({ gamepad = pad })
        core = new_core(deps)
        return pad
      end

      it("carries the gamepad switch where the bridge can read a pad, through its own verb", function()
        pad_core(true)
        login()
        core.on_command({ "config" })
        assert.is_true(click_control("Gamepad", "[ off ]"))
        assert.is_true(core.gamepad_config().enabled)
        assert.is_not_nil(live_text("gamepad: on"), "the answer is on the status line")
        assert.is_not_nil(live_text("[ on ]", live_text("Gamepad").y))
      end)

      it("says in chat what is wrong with the map as its switch turns the bridge on", function()
        local pad = pad_core(true)
        pad.broken = { "gamepad: x - no behavior nope" }
        login()
        core.on_command({ "config" })
        click_control("Gamepad", "[ off ]")
        assert.is_not_nil(env.said():find("gamepad: x - no behavior nope", 1, true))
      end)

      it("carries no gamepad switch where the bridge has nothing to read with", function()
        pad_core(false)
        login()
        core.on_command({ "config" })
        assert.is_nil(live_text("Gamepad"))
      end)

      it("carries the keyboard map's switch where there is one, through its own verb", function()
        deps, env = fakes.core_deps({ keyboard_map = true })
        core = new_core(deps)
        login()
        core.on_command({ "config" })
        assert.is_true(click_control("Keyboard map", "[ on ]"), "it ships on")
        assert.is_not_nil(live_text("keyboard: off"), "the answer is on the status line")
        assert.is_not_nil(live_text("[ off ]", live_text("Keyboard map").y))
      end)

      it("carries no keyboard map switch where there is none", function()
        login()
        core.on_command({ "config" })
        assert.is_nil(live_text("Keyboard map"))
      end)

      it("carries the service's tuning beside it", function()
        service_core()
        login()
        core.on_command({ "config" })
        for _, label in ipairs({
          "Travel delay (seconds)",
          "Hide in cutscenes",
        }) do
          assert.is_not_nil(live_text(label), label)
        end
        assert.is_nil(live_text("Cast retry"), "the cast retry is gone")
        assert.is_not_nil(live_text("5", live_text("Travel delay (seconds)").y))
      end)

      it("steps the travel delay through the command's own handler", function()
        service_core()
        login()
        core.on_command({ "config" })
        env.forget()
        assert.is_true(click_control("Travel delay (seconds)", "[-]"))
        assert.are.equal(4, core.config().delay)
        assert.is_not_nil(env.fs.files["data/Azureblood/core.lua"]:find("delay = 4", 1, true))
        assert.is_not_nil(live_text("travel delay: 4 seconds"), "the answer is on the status line")
        assert.are.equal("", env.said(), "and not in chat")
      end)

      describe("the weaponskill gate's row", function()
        local function gate_core()
          service_core()
          service.wsgate = new_wsgate({
            config = function()
              return core.config()
            end,
          })
          login()
          core.on_command({ "config" })
          env.forget()
        end

        it("shows the range in force", function()
          gate_core()
          assert.is_not_nil(live_text("10", live_text("Weaponskill gate (yalms)").y))
        end)

        it("steps the range through the command's own handler", function()
          gate_core()
          assert.is_true(click_control("Weaponskill gate (yalms)", "[+]"))
          assert.are.equal(11, core.config().wsgate)
          assert.is_not_nil(live_text("weaponskill gate: 11 yalms"), "the answer is on the status line")
          assert.are.equal("", env.said(), "and not in chat")
        end)

        it("is absent where the service carries no gate", function()
          service_core()
          login()
          core.on_command({ "config" })
          assert.is_nil(live_text("Weaponskill gate (yalms)"))
        end)
      end)

      describe("the queue row", function()
        local function queue_core()
          service_core()
          service.queue = new_queue({
            now = function()
              return 0
            end,
            config = function()
              return core.config()
            end,
          })
          login()
          core.on_command({ "config" })
          env.forget()
        end

        for _, row in ipairs({
          { label = "Spell lock (seconds)", value = "2.7" },
          { label = "Weaponskill lock (seconds)", value = "2.4" },
          { label = "Ability lock (seconds)", value = "0.5" },
          { label = "Item lock (seconds)", value = "1" },
          { label = "Ranged lock (seconds)", value = "1" },
          { label = "Interrupted lock (seconds)", value = "2.7" },
        }) do
          it("shows " .. row.label .. " in force", function()
            queue_core()
            assert.is_not_nil(live_text(row.value, live_text(row.label).y))
          end)
        end

        it("shows a lock set by hand once the panel is read again", function()
          queue_core()
          core.on_command({ "queue", "lock", "spell", "2.4" })
          assert.is_not_nil(live_text("2.4", live_text("Spell lock (seconds)").y))
        end)

        it("steps a lock by a tenth through the command's own handler", function()
          queue_core()
          assert.is_true(click_control("Spell lock (seconds)", "[-]"))
          assert.are.equal(2.6, core.config().queue_locks.spell)
          assert.is_not_nil(live_text("spell lock: 2.6 seconds"), "the answer is on the status line")
          assert.is_true(click_control("Spell lock (seconds)", "[+]"))
          assert.is_true(click_control("Spell lock (seconds)", "[+]"))
          assert.are.equal(2.8, core.config().queue_locks.spell)
          assert.is_not_nil(live_text("2.8", live_text("Spell lock (seconds)").y))
          assert.are.equal("", env.said(), "and not in chat")
        end)

        it("stops at the top of the range", function()
          queue_core()
          core.on_command({ "queue", "lock", "spell", "5" })
          env.forget()
          click_control("Spell lock (seconds)", "[+]")
          assert.are.equal(5, core.config().queue_locks.spell)
        end)

        it("stops at the bottom of the range", function()
          queue_core()
          core.on_command({ "queue", "lock", "spell", "0" })
          env.forget()
          click_control("Spell lock (seconds)", "[-]")
          assert.are.equal(0, core.config().queue_locks.spell)
        end)

        it("shows the mode in force", function()
          queue_core()
          assert.is_not_nil(live_text("off", live_text("Action queue").y))
        end)

        it("walks the modes through the command's own handler", function()
          queue_core()
          assert.is_true(click_control("Action queue", "[>]"))
          assert.are.equal("on", core.config().queue)
          assert.is_not_nil(live_text("action queue: on"), "the answer is on the status line")
          assert.is_true(click_control("Action queue", "[>]"))
          assert.are.equal("debug", core.config().queue)
          assert.is_true(click_control("Action queue", "[>]"))
          assert.are.equal("off", core.config().queue)
          assert.are.equal("", env.said(), "and not in chat")
        end)
      end)

      it("has no auto spell tier row: that is each binding's own to say", function()
        service_core()
        service.spell_tier = new_spell_tier({})
        login()
        core.on_command({ "config" })
        assert.is_not_nil(live_text("Hide in cutscenes"), "the panel is up")
        assert.is_nil(live_text("Auto spell tier"))
      end)

      it("switches the cutscene hiding, at once", function()
        local widget = core.register(bar())
        login()
        core.on_command({ "config" })
        click_control("Hide in cutscenes", "[ on ]")
        assert.is_false(core.config().hideCutscene)
        core.on_status_change(EVENT_STATUS)
        assert.is_true(widget.shown, "no longer hidden by a cutscene")
      end)
    end)

    describe("a component's panel", function()
      it("sends a click to the component's command handler as the words a player types", function()
        local widget = core.register(gauge())
        login()
        core.on_command({ "config", "gauge" })
        env.forget()
        click_control("Loud", "[ off ]")
        click_control("Size", "[+]")
        assert.are.same({ { "loud", "on" }, { "size", "4" } }, widget.commands)
        assert.is_not_nil(live_text("gauge size 4"), "the handler's answer is the status line")
        assert.is_not_nil(live_text("[ on ]", live_text("Loud").y))
        assert.are.equal("", env.said())
      end)

      it("sends a row routed to the buff verbs to handle_buffs instead", function()
        local widget = core.register(gauge())
        login()
        core.on_command({ "config", "gauge" })
        click_control("Filter", "[ off ]")
        assert.are.same({ { "filter", "on" } }, widget.buff_commands)
        assert.are.same({}, widget.commands)
        assert.is_not_nil(live_text("filter set"))
      end)

      it("says in chat whatever of a longer answer the status line cannot hold", function()
        -- `share <set> on` answers a second line warning that the job's own
        -- bindings go dormant: the window has one line, and it must not be lost.
        core.register(gauge())
        login()
        core.on_command({ "config", "gauge" })
        env.forget()
        click_control("Filter", "[ off ]")
        assert.is_not_nil(live_text("filter set"))
        assert.are.equal("a second line", env.said())
      end)

      it("says so, rather than throwing in the mouse handler, for a panel with no handler behind it", function()
        local widget = gauge()
        widget.handle_command, widget.handle_buffs = nil, nil
        core.register(widget)
        login()
        core.on_command({ "config", "gauge" })
        click_control("Loud", "[ off ]")
        assert.is_not_nil(live_text("gauge takes no commands"))
        click_control("Filter", "[ off ]")
        assert.is_not_nil(live_text("gauge draws no buffs"), "as `//hud buffs gauge` itself answers")
      end)

      it("never hands a row routed to the buff verbs to the command handler instead", function()
        -- A widget with commands and no buff verbs: the words are buff words,
        -- and its command parser would read them as something else.
        local widget = gauge()
        widget.handle_buffs = nil
        core.register(widget)
        login()
        core.on_command({ "config", "gauge" })
        click_control("Filter", "[ off ]")
        assert.are.same({}, widget.commands)
        assert.is_not_nil(live_text("gauge draws no buffs"))
      end)

      it("shows what a typed command changed while it was open", function()
        local widget = core.register(gauge())
        login()
        core.on_command({ "config", "gauge" })
        core.on_command({ "gauge", "loud", "on" })
        assert.is_true(widget.settings.loud)
        assert.is_not_nil(live_text("[ on ]", live_text("Loud").y))
      end)
    end)

    describe("the mouse", function()
      it("is the window's alone while it is open", function()
        local widget = core.register(gauge())
        login()
        core.on_command({ "config" })
        local heard = #widget.mice
        click_text("Hide in cutscenes")
        assert.is_false(click_at(5, 5), "a click outside is still the game's")
        assert.are.equal(heard, #widget.mice, "and no component's")
        assert.is_true(core.config_active(), "nor does it close the window")
        core.on_command({ "config" })
        click_at(5, 5)
        assert.are.equal(heard + 2, #widget.mice, "closed, the components have it back")
      end)

      it("tells every component the cursor has gone as it takes the mouse", function()
        -- One that was mid-hover - the status bar's tooltip - would otherwise
        -- keep its hover up for as long as the window is open.
        local widget = core.register(gauge())
        login()
        core.on_command({ "config" })
        assert.are.same({ { MOVE, -1, -1, 0 } }, widget.mice)
        core.on_command({ "config", "gauge" })
        assert.are.equal(1, #widget.mice, "once, as it opens - not again for a change of panel")
      end)

      it("drags the window by its title and keeps the place in core.lua", function()
        login()
        core.on_command({ "config" })
        local title = live_text("XIVHud settings")
        core.on_mouse(LEFT_DOWN, title.x + 50, title.y, 0, false)
        core.on_mouse(MOVE, title.x - 150, title.y - 100, 0, false)
        core.on_mouse(LEFT_UP, title.x - 150, title.y - 100, 0, false)
        assert.are.same({ x = 300, y = 140 }, core.config().config_pos)
        assert.is_not_nil(env.fs.files["data/Azureblood/core.lua"]:find("config_pos", 1, true))
        core.on_command({ "config" })
        core.on_command({ "config" })
        assert.are.equal(310, live_text("XIVHud settings").x, "it reopens where it was left")
      end)
    end)

    describe("beside the other modes", function()
      it("is refused while layout mode is on", function()
        login()
        core.on_command({ "layout" })
        env.forget()
        core.on_command({ "config" })
        assert.is_false(core.config_active())
        assert.is_true(core.layout_active())
        assert.is_not_nil(env.said():find("not while //hud layout is on", 1, true))
      end)

      it("gives way to layout mode", function()
        login()
        core.on_command({ "config" })
        core.on_command({ "layout" })
        assert.is_false(core.config_active())
        assert.is_true(core.layout_active())
        assert.is_true(env.capture, "layout mode holds the mouse now")
      end)

      it("closes every binder as it opens", function()
        service_core()
        login()
        core.on_command({ "config" })
        assert.are.equal(1, service.binders_closed)
      end)

      it("goes off screen under a cutscene and comes back after it, still open", function()
        login()
        core.on_command({ "config" })
        core.on_status_change(EVENT_STATUS)
        assert.is_nil(live_text("XIVHud settings"))
        assert.is_true(core.config_active())
        core.on_status_change(0)
        assert.is_not_nil(live_text("XIVHud settings"))
      end)

      it("opens off screen when it is opened under a cutscene", function()
        login()
        core.on_status_change(EVENT_STATUS)
        core.on_command({ "config" })
        assert.is_true(core.config_active())
        assert.is_nil(live_text("XIVHud settings"))
      end)

      it("closes on logout, on a change of character and on unload", function()
        login()
        core.on_command({ "config" })
        core.on_logout()
        assert.is_false(core.config_active())
        assert.are.equal(0, live_prims())

        login()
        core.on_command({ "config" })
        env.login("Other")
        core.on_login()
        assert.is_false(core.config_active(), "another character's settings are not this window's")

        core.on_command({ "config" })
        assert.is_true(core.config_active())
        core.on_unload()
        assert.is_false(core.config_active())
        assert.are.equal(0, live_prims())
      end)
    end)
  end)
end)
