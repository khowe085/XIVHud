--[[ The entry point's own wiring, booted under a fake Windower (see
     tests/support/entry_point.lua for what is faked and where it diverges).

     Two things are under test. The `incoming chunk` dispatch: which packet ids
     are pre-parsed, with which parser, how many times, and what reaches the
     components. And the player service: which reads each ctx is handed, which
     are deliberately left raw, and which events drop the read interval. Three
     reads stay raw; the two reachable from a ctx are pinned below, and core's
     own `logged_in` is not.

     Neither is visible from a component spec -- a component is handed whatever
     the entry point decided, and cannot tell what is behind it. ]]

local harness = require("tests/support/entry_point")

local ACTION = 0x028
local ALLIANCE, PARTY_MEMBER, CHAR = 0x0C8, 0x0DD, 0x0DF
-- Read raw by the party list; no field definition to parse it with.
local PARTY_BUFFS = 0x076
local CHAR_UPDATE = 0x063

describe("entry point", function()
  local boot

  before_each(function()
    boot = harness.boot()
  end)

  describe("load", function()
    it("registers the packet dispatch and builds every component", function()
      assert.is_not_nil(boot.handlers["incoming chunk"])
      assert.is_not_nil(boot.ctxs.targetbar)
      assert.is_not_nil(boot.ctxs.crossbar)
      assert.is_not_nil(boot.ctxs.speedcheck)
    end)

    --[[ The party list is ONE registration over three anchors. It was three
         registrations off one factory until 2026-08-30, which is why it could
         carry no alias: all three would have claimed `pl` and the second would
         have aborted the load. Only the entry point can say how many times the
         factory is called, or that nothing picks a variant for it any more. ]]
    -- The status bar reads the player through the service like everyone
    -- else, and decodes its own packet against the wall clock the timestamps
    -- count in - the monotonic `now` the other ctxs carry could not answer.
    it("builds the status bar over the player service and the wall clock", function()
      local built = 0
      for _, name in ipairs(boot.built) do
        if name == "statusbar" then
          built = built + 1
        end
      end
      assert.are.equal(1, built)
      assert.are.equal(boot.ctxs.partylist.get_player, boot.ctxs.statusbar.get_player)
      assert.are.equal(os.time, boot.ctxs.statusbar.time)
      -- The seed at attach: the last 0x063 the client sent, parsed the same
      -- way the chunk handler parses it.
      assert.are.equal(boot.ctxs.expbar.last_incoming, boot.ctxs.statusbar.last_incoming)
      assert.are.equal(boot.ctxs.expbar.parse_packet, boot.ctxs.statusbar.parse_packet)
      -- A right-click on an icon asks the cancel addon to drop the buff.
      assert.is_function(boot.ctxs.statusbar.send_command)
      assert.is_not_nil(boot.ctxs.statusbar.resources)
    end)

    -- `partyorder`: a component cannot reach a sibling, so the order goes
    -- through core, named as the status bar's so it is not handed back, and
    -- core's count of who took it comes back for the reply.
    it("hands the status bar's buff order to core under its own name", function()
      local order = { [15] = 1 }
      boot.buff_order_takers = 2
      assert.are.equal(2, boot.ctxs.statusbar.buff_order_changed(order))
      assert.are.same({ { from = "statusbar", priority = order } }, boot.buff_orders)
    end)

    it("builds the party list once, with no variant to pick", function()
      local built = 0
      for _, name in ipairs(boot.built) do
        if name == "partylist" then
          built = built + 1
        end
      end
      assert.are.equal(1, built)
      assert.is_nil(boot.ctxs.partylist.variant)
      for _, name in ipairs(boot.registered) do
        assert.are_not.equal("alliancelist1", name)
        assert.are_not.equal("alliancelist2", name)
      end
    end)
  end)

  describe("the gamepad bridge", function()
    -- _LuaXInput as it answers with one pad in the first slot holding
    -- `buttons` - until a spec changes `pad_buttons`.
    local pad_buttons
    local function fake_module(buttons)
      pad_buttons = buttons
      return {
        library = function()
          return "xinput1_4.dll"
        end,
        get_state = function(index, out)
          if index ~= 0 then
            return nil, "not_connected", 1167
          end
          out.buttons, out.left_trigger, out.right_trigger = pad_buttons, 0, 0
          return out
        end,
      }
    end

    it("is handed to core, saying why it reads nothing without the module", function()
      assert.are.equal("gamepad: unavailable - _LuaXInput not loaded", boot.core_deps.gamepad.status())
      assert.are.same({}, boot.core_deps.gamepad.poll())
    end)

    it("looks for the module in the addon's own bin/ before anywhere else", function()
      assert.are.equal("addons/XIVHud/bin/?.dll;?.dll", boot.package.cpath)
    end)

    it("puts the addon's path on the cpath in forward slashes, as XIPivot does", function()
      boot = harness.boot({ addon_path = "C:\\Windower4\\addons\\XIVHud\\" })
      assert.are.equal("C:/Windower4/addons/XIVHud/bin/?.dll;?.dll", boot.package.cpath)
    end)

    it("reads the pad through the module where it loads", function()
      boot = harness.boot({ xinput = fake_module(0x1000) })
      boot.gamepad_config = { enabled = true }
      assert.are.same({ { behavior = "accept", down = true } }, boot.core_deps.gamepad.poll())
      assert.are.equal("gamepad: on - pad 1 connected", boot.core_deps.gamepad.status())
      pad_buttons = 0
      assert.are.same({ { behavior = "accept", down = false } }, boot.core_deps.gamepad.poll())
    end)

    it("hands core a behaviour's game key as setkey, down and then up", function()
      boot.core_deps.send_key("enter", true)
      boot.core_deps.send_key("enter", false)
      assert.are.same({ "setkey enter down", "setkey enter up" }, boot.commands)
    end)

    it("hands core bind's own reading of a gesture's action, validated as a slot's is", function()
      local actions = boot.core_deps.behavior_actions
      assert.are.same({ type = "open", action = "map" }, actions.parse({ "open", "map" }))
      local record, why = actions.parse({ "nope", "x" })
      assert.is_nil(record)
      assert.are.equal("unknown action type: nope", why)
      assert.are.equal("open map", actions.describe({ type = "open", action = "map" }))
      assert.is_true(actions.is_type("ma"))
      assert.is_false(actions.is_type("nope"))
      assert.is_true(actions.validate({ type = "ma", action = "Cure" }))
    end)

    it("has a gesture's tier=auto judged by the action service's own tier walk", function()
      local actions = boot.core_deps.behavior_actions
      assert.are.same(
        { type = "ma", action = "Fire V", target = "t", tier = "auto" },
        actions.parse({ "ma", "Fire V", "<t>", "tier=auto" })
      )
      local record, why = actions.parse({ "ma", "Fire", "tier=auto" })
      assert.is_nil(record)
      assert.are.equal("Fire has no tier under it - drop tier=auto", why)
    end)

    it("asks core whether each behaviour can work, to name the map's dead entries", function()
      boot = harness.boot({ xinput = fake_module(0) })
      boot.gamepad_config = { enabled = true, map = { a = "nope" } }
      boot.known_behaviors = {}
      assert.are.same({ "gamepad: a - no behavior nope" }, boot.core_deps.gamepad.problems())
      boot.known_behaviors = { nope = true }
      assert.are.same({}, boot.core_deps.gamepad.problems())
    end)

    it("asks core which behaviours are a component's own, so LB's autorun waits for its release", function()
      boot = harness.boot({ xinput = fake_module(0x0100) })
      boot.gamepad_config = { enabled = true }
      assert.are.same({}, boot.core_deps.gamepad.poll())
      pad_buttons = 0
      assert.are.same({ { behavior = "autorun", down = true } }, boot.core_deps.gamepad.poll())
    end)

    it("pumps the pad every frame through a handler of its own", function()
      boot.handlers["prerender"]()
      assert.are.equal(1, boot.pumps)
      boot.pump_raises = true
      local chatted = #boot.chat
      boot.handlers["prerender"]()
      assert.are.equal(2, boot.prerenders, "a failing pump leaves the frame tick running")
      assert.is_true(#boot.chat > chatted)
      assert.is_not_nil(boot.chat[#boot.chat]:find("gamepad", 1, true))
    end)

    --[[ Switched off, the handler never polls again, so whatever the pad held -
         a raised side, a game key - would stay down until a reload. ]]
    it("has core let go of the pad once, when that handler is switched off", function()
      boot.pump_raises = true
      for _ = 1, 4 do
        boot.handlers["prerender"]()
      end
      assert.are.equal(0, boot.pad_releases)
      boot.handlers["prerender"]()
      boot.handlers["prerender"]()
      assert.are.equal(1, boot.pad_releases)
      assert.are.equal(5, boot.pumps, "and the pad is not polled again")
    end)

    -- The frame tick is what polls the pad, so switched off it strands the pad the same way.
    it("has core let go of the pad once, when the frame tick is switched off", function()
      boot.prerender_raises = true
      for _ = 1, 4 do
        boot.handlers["prerender"]()
      end
      assert.are.equal(0, boot.pad_releases)
      boot.handlers["prerender"]()
      boot.handlers["prerender"]()
      assert.are.equal(1, boot.pad_releases)
      assert.are.equal(5, boot.pumps, "and the pad is not polled again")
    end)

    it("lets core ask the client whether the game has focus", function()
      assert.is_true(boot.core_deps.has_focus())
      boot.focused = false
      assert.is_false(boot.core_deps.has_focus())
    end)

    it("tells core when the game gains and loses focus", function()
      boot.handlers["lose focus"]()
      boot.handlers["gain focus"]()
      assert.are.same({ false, true }, boot.focus)
    end)

    it("takes its settings from core's machine-wide file, and is off without one", function()
      boot = harness.boot({ xinput = fake_module(0x0001) })
      assert.are.same({}, boot.core_deps.gamepad.poll())
      boot.gamepad_config = { enabled = false }
      assert.are.same({}, boot.core_deps.gamepad.poll())
      assert.are.equal("gamepad: off", boot.core_deps.gamepad.status())
    end)

    it("traces which XInput library it found, or why none, with the require's own error", function()
      local trace = boot.files["addons/XIVHud/load.log"]
      assert.is_not_nil(
        trace:find("gamepad unavailable: _LuaXInput not loaded - module '_LuaXInput' not found", 1, true)
      )
      boot = harness.boot({ xinput = fake_module(0) })
      assert.is_not_nil(boot.files["addons/XIVHud/load.log"]:find("gamepad: xinput1_4.dll", 1, true))
    end)

    it("traces that it is loading the module before it does, a native crash being silent", function()
      local trace = boot.files["addons/XIVHud/load.log"]
      local loading = trace:find("loading _LuaXInput", 1, true)
      assert.is_not_nil(loading)
      assert.is_true(loading < trace:find("gamepad unavailable", 1, true))
    end)

    it("is not built in safe mode, where nothing would poll it", function()
      local safe = harness.boot({ xinput = fake_module(0), files = { ["addons/XIVHud/safe_mode"] = "" } })
      assert.is_nil(safe.core_deps.gamepad)
    end)
  end)

  describe("the keyboard map", function()
    it("is built in core, handed the raw chat line to judge keys by", function()
      assert.is_true(boot.core_deps.keyboard_map)
      boot.chat_open = true
      assert.is_true(boot.core_deps.chat_open())
      boot.chat_open = false
      assert.is_false(boot.core_deps.chat_open())
    end)

    it("is not built in safe mode", function()
      local safe = harness.boot({ files = { ["addons/XIVHud/safe_mode"] = "" } })
      assert.is_not_true(safe.core_deps.keyboard_map)
    end)

    --[[ Switched off, the handler hears no key again, so whatever the map held -
         a raised side, a game key - would never get its up. ]]
    it("has core let go of the keys it holds once, when the keyboard handler is switched off", function()
      local SEMICOLON = 39
      boot.core_deps.set_input_capture(true)
      boot.keyboard_raises = true
      for _ = 1, 4 do
        boot.handlers["keyboard"](SEMICOLON, true, 0, false)
      end
      assert.are.equal(0, boot.key_releases)
      boot.handlers["keyboard"](SEMICOLON, true, 0, false)
      boot.handlers["keyboard"](SEMICOLON, true, 0, false)
      assert.are.equal(1, boot.key_releases)
    end)

    it("keeps its actions though the gamepad bridge fails to load", function()
      local failed = harness.boot({ require_fails = { ["lib/gamepad"] = "boom" } })
      assert.is_nil(failed.core_deps.gamepad)
      local actions = failed.core_deps.behavior_actions
      assert.are.same({ type = "open", action = "map" }, actions.parse({ "open", "map" }))
      assert.is_true(actions.validate({ type = "ma", action = "Cure" }))
    end)
  end)

  --[[ The inventory tracker is the only component that reads the WHOLE item
       table, and the only one that reads no packet through the packets
       library: the one field it wants is a byte of the chunk. Neither fact is
       visible from its own spec, which is handed a ctx already built. ]]
  describe("the inventory tracker", function()
    it("is built and registered with the rest", function()
      assert.is_not_nil(boot.ctxs.invtracker)
    end)

    it("reads the client's items itself, since no service caches them", function()
      assert.is_function(boot.ctxs.invtracker.get_items)
      assert.are.same({}, boot.ctxs.invtracker.get_items())
    end)

    it("takes the whole item table, not one bag of it", function()
      -- get_items(bag) answers one bag; the grid draws every bag at once, and
      -- the capacities it sizes blocks from ride the same no-argument read.
      boot.item_reads = {}

      boot.ctxs.invtracker.get_items()

      assert.are.equal(1, #boot.item_reads)
      assert.are.equal(0, #boot.item_reads[1])
    end)

    it("sits out when the packets library did not load", function()
      --[[ Every signal that something moved arrives as a chunk or an item
           event, and BOTH of those handlers are registered behind the same
           library gate. Registered without them it would read once at attach
           and then draw a frozen grid of stale slots for the session, which
           is worse than not being there. ]]
      local without = harness.boot({ require_fails = { packets = "no packets library" } })

      assert.is_nil(without.ctxs.invtracker)
      -- The components that need no library are still there.
      assert.is_not_nil(without.ctxs.targetbar)
    end)

    it("is handed a text constructor for the labels under each block", function()
      assert.are.equal(boot.ctxs.giltracker.new_text, boot.ctxs.invtracker.new_text)
    end)

    it("shares the resources the other components read", function()
      assert.are.equal(boot.ctxs.targetbar.resources, boot.ctxs.invtracker.resources)
    end)

    it("needs no packet parser, reading its one field off the raw chunk", function()
      assert.is_nil(boot.ctxs.invtracker.parse_packet)
    end)
  end)

  describe("the parameter bar", function()
    -- Its accuracy window ages against a clock, so the ctx has to carry one.
    it("is given a clock", function()
      assert.are.equal("function", type(boot.ctxs.parambar.now))
      assert.are.equal("number", type(boot.ctxs.parambar.now()))
    end)
  end)

  --[[ The exp bar reads packets nothing else does, and asks the client for the
       last of two of them at attach. Neither the dep nor its pcall is visible
       from the component's own spec. ]]
  describe("the exp bar", function()
    it("reads the player through the service, like every other component", function()
      assert.are.equal(boot.ctxs.parambar.get_player, boot.ctxs.expbar.get_player)
    end)

    it("shares the one packet parser", function()
      assert.are.equal(boot.ctxs.giltracker.parse_packet, boot.ctxs.expbar.parse_packet)
    end)

    it("hands over the last packet the client sent, without its timestamp", function()
      boot.last_incoming[0x061] = "the char stats bytes"
      assert.are.same({ "the char stats bytes" }, { boot.ctxs.expbar.last_incoming(0x061) })
      assert.are.same({ 0x061 }, boot.last_incoming_asked)
    end)

    it("answers nil rather than throwing where windower.packets is not there", function()
      boot.last_incoming_raises = true
      assert.is_nil(boot.ctxs.expbar.last_incoming(0x061))
    end)

    it("sits out when the packets library did not load", function()
      local without = harness.boot({ require_fails = { packets = "no packets library" } })
      assert.is_nil(without.ctxs.expbar)
      -- The bar that needs no library is still there.
      assert.is_not_nil(without.ctxs.targetbar)
    end)

    -- The status bar stays up without the library and seeds its timers at
    -- attach through parse_packet; that must answer nil there, not index a
    -- nil global on its way into pcall and throw out of an attach core runs
    -- unprotected.
    it("hands the status bar a parse_packet that answers nil without the library", function()
      local without = harness.boot({ require_fails = { packets = "no packets library" } })
      assert.is_not_nil(without.ctxs.statusbar)
      assert.has_no.errors(function()
        assert.is_nil(without.ctxs.statusbar.parse_packet("bytes"))
      end)
    end)
  end)

  --[[ The 0x061 cache (Kevin, 2026-10-12): the client sends character stats
       on a zone and never on request, so the last one per character and main
       job is kept in memory and under cache/packets/, and stands in for a
       live one wherever the entry point hands out `last_incoming(0x061)`. ]]
  describe("the 0x061 cache", function()
    local CHAR_STATS = 0x061
    local FILE = "addons/XIVHud/cache/packets/Tester/0x061_WAR.txt"

    -- A 0x061 whose Main Job byte (offset 0x0C) is `job_id`.
    local function stats(job_id)
      return string.rep(string.char(0), 12) .. string.char(job_id, 99, 4, 49) .. "rest"
    end

    it("files a live 0x061 under the player and the job it names", function()
      boot.chunk(CHAR_STATS, stats(1))
      assert.is_string(boot.files[FILE])
      assert.is_nil(boot.files[FILE]:find("[^%x]"), "as hex")
    end)

    it("answers the exp bar's seed from it when the client has none", function()
      boot.player.main_job = "WAR"
      boot.chunk(CHAR_STATS, stats(1))
      boot.last_incoming[CHAR_STATS] = nil
      assert.equal(stats(1), boot.ctxs.expbar.last_incoming(CHAR_STATS))
    end)

    it("reads it back from disk after a reload", function()
      boot.chunk(CHAR_STATS, stats(1))
      local reloaded = harness.boot()
      reloaded.files[FILE] = boot.files[FILE]
      reloaded.player.main_job = "WAR"
      assert.equal(stats(1), reloaded.ctxs.expbar.last_incoming(CHAR_STATS))
    end)

    it("answers nothing for a job it has no packet for", function()
      boot.player.main_job = "WHM"
      boot.chunk(CHAR_STATS, stats(1))
      boot.last_incoming[CHAR_STATS] = stats(1)
      assert.is_nil(boot.ctxs.expbar.last_incoming(CHAR_STATS), "the live packet is the old job's")
    end)

    -- A packet names no character: one that arrives with the client naming
    -- nobody is held for whoever core scopes next (Kevin, 2026-10-12).
    it("holds a packet that arrives with nobody named, for the character scoped next", function()
      boot.player = nil
      boot.core_deps.on_scope_change(nil)
      boot.chunk(CHAR_STATS, stats(1))
      assert.is_nil(boot.files[FILE])
      boot.core_deps.on_scope_change("Tester")
      assert.is_string(boot.files[FILE])
    end)

    it("trusts the client's own last packet only until the character changes", function()
      boot.player.main_job = "WAR"
      boot.last_incoming[CHAR_STATS] = stats(1)
      boot.core_deps.on_scope_change("Tester")
      assert.equal(stats(1), boot.ctxs.expbar.last_incoming(CHAR_STATS))
      boot.core_deps.on_scope_change(nil)
      boot.core_deps.on_scope_change("Tester")
      boot.last_incoming[CHAR_STATS] = stats(1) .. "someone else's"
      assert.equal(stats(1), boot.ctxs.expbar.last_incoming(CHAR_STATS), "what was filed, not the leftover")
    end)

    it("never trusts the client's last packet when it loaded at the character screen", function()
      local logged_out = harness.boot({ logged_out = true })
      logged_out.player.main_job = "WAR"
      logged_out.last_incoming[CHAR_STATS] = stats(1)
      logged_out.core_deps.on_scope_change("Tester")
      assert.is_nil(logged_out.ctxs.expbar.last_incoming(CHAR_STATS))
    end)

    -- The binder's subjob cap: 49 + one level per five master levels.
    it("hands both bars the master level, read from the same packet", function()
      boot.player.main_job = "WAR"
      boot.chunk(CHAR_STATS, stats(1))
      assert.is_function(boot.ctxs.crossbar.master_level)
      assert.equal(boot.ctxs.crossbar.master_level, boot.ctxs.hotbar.master_level)
      boot.parsed_packets = {}
      boot.parse_answer = { ["Master Level"] = 10 }
      assert.equal(10, boot.ctxs.crossbar.master_level())
      assert.equal(stats(1), boot.parsed_packets[#boot.parsed_packets].data)
    end)

    -- On the inbound-packet path, where a throw counts towards guard
    -- disabling the whole chunk handler. The entry point's own pcall around
    -- the store is a second layer this harness cannot reach: the player
    -- service hands out a copy, so nothing ahead of the cache can be made
    -- to throw from here.
    it("keeps dispatching when the cache cannot write", function()
      local dispatches, chatted = #boot.dispatches, #boot.chat
      boot.files = setmetatable({}, {
        __newindex = function()
          error("disk full")
        end,
      })
      boot.chunk(CHAR_STATS, stats(1))
      assert.is_true(#boot.dispatches > dispatches, "the packet still reached the components")
      assert.equal(chatted, #boot.chat, "and nothing was reported as a handler failure")
    end)
  end)

  --[[ The player service. Which client reads reach the client, and how the
       vitals events reconcile against them, is a decision made here and nowhere
       else -- a component is handed a getter and cannot tell what is behind it. ]]
  describe("the player service", function()
    local function tick()
      boot.handlers["prerender"]()
    end

    it("hands every component one shared set of reads", function()
      assert.are.equal(boot.ctxs.parambar.get_player, boot.ctxs.targetbar.get_player)
      assert.are.equal(boot.ctxs.partylist.get_party, boot.ctxs.targetbar.get_party)
      assert.are.equal(boot.ctxs.partylist.get_mob_by_target, boot.ctxs.crossbar.get_mob_by_target)
      --[[ speedcheck reads the mob table on the TICK, which is only affordable
           because this is the service's memoized lookup rather than a client
           read of its own. ]]
      assert.are.equal(boot.ctxs.targetbar.get_mob_by_target, boot.ctxs.speedcheck.get_mob_by_target)
    end)

    --[[ The two widgets that gate a rebuild on the counter go quiet without it -
         partylist would throw away its packet pushes every frame, targetbar
         would walk eighteen member tables sixty times a second - and no
         component spec can see whether the ctx carried it. ]]
    --[[ The crossbar's weapon layer is keyed off the main hand, and the
         accessor that reads it is the one equipviewer already uses - one
         reading of the equipment table for the addon, not two shapes that
         could disagree about what an empty slot looks like. ]]
    it("hands the crossbar the same equipment read equipviewer takes", function()
      assert.is_function(boot.ctxs.crossbar.get_equipment)
      assert.are.equal(boot.ctxs.equipviewer.get_equipment, boot.ctxs.crossbar.get_equipment)
    end)

    --[[ The icon-layout tripwire's voice: three caches can trip it (the equip
         viewer's and one per action bar) and the player hears it ONCE per load,
         naming the item that tripped it and what its record held instead. ]]
    it("says a moved item layout once, whichever cache trips it", function()
      boot.ctxs.equipviewer.report_icon_layout(20689, 18967)
      boot.ctxs.crossbar.report_icon_layout(4096, 0)
      boot.ctxs.hotbar.report_icon_layout(4096, 0)
      local said = boot.said()
      local _, count = said:gsub("item data has changed", "")
      assert.are.equal(1, count, said)
      assert.is_not_nil(said:find("20689", 1, true))
      assert.is_not_nil(said:find("18967", 1, true))
    end)

    --[[ The game folder is `windower.ffxi_path` and nothing else - the
         reference equipviewer's default (`game_path_default =
         windower.ffxi_path`), without the `//ev gamepath` override it layers
         over it. There was a `game_path` config key over it and a `pol_path`
         fallback under it until 2026-09-27; Kevin's call - a player should
         never have to configure where the game is, and the PlayOnline folder
         has no ROM directory to fall back to anyway. ]]
    it("names the game folder by the reference addon's default alone", function()
      assert.are.equal("FFXI/", boot.ctxs.equipviewer.game_path())
      boot.windower.ffxi_path = nil
      assert.is_nil(boot.ctxs.equipviewer.game_path(), "fell back to the PlayOnline folder")
    end)

    --[[ The reference equipviewer's own call, verbatim: `get_items('equipment')`,
         the equipment bag asked for by NAME. This read took the whole inventory
         and its `.equipment` field until 2026-09-27 - the wiki says the two are
         the same table, and nobody ever confirmed that in a client, while the
         reference's call is the one it is known to work with. The icon trouble
         of that time turned out to be the record size (see lib/icons), not
         this read. ]]
    it("reads the equipment the way the reference addon does", function()
      boot.item_reads = {}
      boot.ctxs.equipviewer.get_equipment()
      assert.are.equal(1, #boot.item_reads)
      assert.are.same({ "equipment" }, boot.item_reads[1])
    end)

    --[[ The crossbar reads the Equip packet itself, to tell a main-hand
         change from the fifteen other slots GearSwap moves on every cast.
         Same decode equipviewer uses on the same packet - an offset of its
         own would be a second reading of one packet. ]]
    it("hands the crossbar the same packet decode equipviewer reads 0x050 with", function()
      assert.is_function(boot.ctxs.crossbar.parse_packet)
      assert.are.equal(boot.ctxs.equipviewer.parse_packet, boot.ctxs.crossbar.parse_packet)
    end)

    it("hands the counter to the components that gate on it", function()
      assert.is_function(boot.ctxs.partylist.generation)
      assert.is_function(boot.ctxs.targetbar.generation)
      assert.is_function(boot.ctxs.crossbar.generation)
      -- speedcheck polls the mob table on its tick and has nothing else to
      -- pace it: without the counter it would read the client every frame.
      assert.is_function(boot.ctxs.speedcheck.generation)
      assert.are.equal(boot.ctxs.partylist.generation, boot.ctxs.targetbar.generation)
      assert.are.equal(boot.ctxs.partylist.generation, boot.ctxs.crossbar.generation)
      assert.is_number(boot.ctxs.targetbar.generation())
    end)

    --[[ Core scopes a character from its own prerender search, not from the
         `login` event - the event can fire before the client can name anybody.
         So the event's invalidation is not enough on its own: between the two,
         the components of the character being LEFT are still attached and still
         ticking, and their per-frame reads refill the cache. The next
         character's first tick would then read the previous one - and the
         crossbar's job scoping is one-shot, so it would load the wrong job's
         bindings and stay there. Core drops the cache as it scopes. ]]
    it("drops the cache when core scopes a character", function()
      boot.ctxs.parambar.get_player()
      local before = boot.client_calls.player
      boot.core_deps.on_scope_change()
      boot.ctxs.parambar.get_player()
      assert.are.equal(before + 1, boot.client_calls.player, "the next character read the previous one")
    end)

    --[[ Core is deliberately NOT behind the cache. It re-reads the player every
         0.05s while a login is under way - LOADING_RETRY_SECONDS, whose comment
         calls that the visible delay before the HUD comes up - and a 200ms TTL
         would answer three of every four of those from the same stale nil. ]]
    -- `//hud buffs active` names a buff through res.buffs; nil when the
    -- library failed, and lib/buffs then says `buff 33`.
    it("hands core the resources for naming buffs", function()
      assert.is_not_nil(boot.core_deps.resources)
    end)

    -- Without it the settings window has no backdrop to draw, and a window
    -- that cannot draw builds no prims at all.
    it("hands core the asset resolver the components draw with, for its settings window", function()
      assert.is_function(boot.core_deps.asset)
      assert.are.equal(boot.ctxs.parambar.asset, boot.core_deps.asset)
    end)

    it("leaves core reading the client directly", function()
      assert.are_not.equal(boot.core_deps.get_player, boot.ctxs.parambar.get_player)

      local before = boot.client_calls.player
      boot.core_deps.get_player()
      boot.core_deps.get_player()
      assert.are.equal(before + 2, boot.client_calls.player, "core's login retry is behind the cache")
    end)

    it("reads the client once however many components ask inside one interval", function()
      boot.ctxs.parambar.get_player()
      boot.ctxs.targetbar.get_player()
      boot.ctxs.partylist.get_player()
      assert.are.equal(1, boot.client_calls.player)
    end)

    -- The harness keys a ctx by its factory, so the three party lists collapse
    -- to one here; they share the getter either way, which is the point.
    it("reads the party once for the party lists and the target bar", function()
      for _ = 1, 3 do
        boot.ctxs.partylist.get_party()
      end
      boot.ctxs.targetbar.get_party()
      assert.are.equal(1, boot.client_calls.party)
    end)

    it("memoizes a mob lookup for the frame and drops it on the next one", function()
      boot.ctxs.partylist.get_mob_by_target("t")
      boot.ctxs.targetbar.get_mob_by_target("t")
      assert.are.equal(1, boot.client_calls.mob)

      tick()
      boot.ctxs.targetbar.get_mob_by_target("t")
      assert.are.equal(2, boot.client_calls.mob, "the memo outlived its frame")
    end)

    --[[ Ordering, not just clearing. A key press arrives outside prerender and
         fills the memo for that frame; if begin_frame ran AFTER core, every
         component in the next frame would resolve its target out of the press
         before it. Both orderings clear the memo once a frame, so only a read
         made outside prerender can tell them apart. ]]
    it("clears the mob memo before the components run, not after", function()
      boot.ctxs.crossbar.get_mob_by_target("t")
      local before = boot.client_calls.mob
      tick()
      assert.are.equal(before + 1, boot.client_calls.mob, "a component saw the previous frame's target")
      assert.are.equal(1, #boot.prerender_targets)
    end)

    -- The focus bar's per-frame read goes through the same memo.
    it("memoizes the target bar's lookup by id for the frame", function()
      boot.ctxs.targetbar.get_mob_by_id(42)
      boot.ctxs.targetbar.get_mob_by_id(42)
      assert.are.equal(1, boot.client_calls.mob)
      tick()
      local before = boot.client_calls.mob
      boot.ctxs.targetbar.get_mob_by_id(42)
      assert.are.equal(before + 1, boot.client_calls.mob, "the memo outlived its frame")
    end)

    it("answers a lookup by id from the client's lookup by id", function()
      assert.are.equal(42, boot.ctxs.targetbar.get_mob_by_id(42).id)
    end)

    -- Read once per `focus` command, so it is the client's own, unmemoized.
    it("hands the target bar the client's mob array", function()
      assert.are.equal(boot.mobs, boot.ctxs.targetbar.get_mob_array())
    end)

    it("answers a mob lookup with what the client gave", function()
      assert.are.equal(7, boot.ctxs.targetbar.get_mob_by_target("t").id)
    end)

    --[[ The events still dispatch to the components; they also re-open the
         player read, so every consumer sees the CLIENT's numbers rather than
         the event's. The event's own value is deliberately dropped here: the
         absolute stream can carry one nothing corrects, and laying it over the
         client made the two take turns. ]]
    it("re-reads the player on a vitals change event", function()
      boot.ctxs.parambar.get_player()
      local before = boot.client_calls.player
      boot.player.vitals.hp = 640

      boot.handlers["hp change"](640, 1000)

      assert.are.equal(640, boot.ctxs.targetbar.get_player().vitals.hp)
      assert.are.equal(before + 1, boot.client_calls.player, "the event did not re-open the read")
    end)

    it("still dispatches a vitals change event to the components", function()
      boot.handlers["hp change"](640, 1000)
      local dispatch = boot.last_dispatch("hp")
      assert.is_not_nil(dispatch, "the components stopped hearing the vitals events")
      assert.are.equal(640, dispatch[1])
      assert.are.equal(1000, dispatch[2])
    end)

    it("re-reads the client at once on a status change", function()
      boot.ctxs.parambar.get_player()
      boot.handlers["status change"](0, 4)
      boot.ctxs.parambar.get_player()
      assert.are.equal(2, boot.client_calls.player)
    end)

    --[[ The crossbar holds a job change until get_player() agrees with the id
         the event announced, retrying per frame. Answering it out of a cache
         read before the change would make that wait an interval longer for no
         reason. ]]
    it("re-reads the client at once on a job change", function()
      boot.ctxs.parambar.get_player()
      boot.handlers["job change"](5, 99)
      boot.ctxs.parambar.get_player()
      assert.are.equal(2, boot.client_calls.player)
    end)

    --[[ The crossbar flips its context layers straight off the event, from a
         pure diff of get_player().buffs: a list read before the buff landed
         does not contain it, the diff sees no change, and nothing re-syncs per
         frame - so the layer would stay wrong until the NEXT buff event, which
         can be minutes. Light Arts is the everyday case. ]]
    it("re-reads the client at once on a buff gain or loss", function()
      for _, event in ipairs({ "gain buff", "lose buff" }) do
        boot.ctxs.parambar.get_player()
        local before = boot.client_calls.player
        boot.handlers[event](43)
        boot.ctxs.parambar.get_player()
        assert.are.equal(before + 1, boot.client_calls.player, event .. " was answered from the cache")
      end
    end)

    --[[ Buff events are much the most frequent invalidation, and a buff makes
         only the player stale. Dropping the whole interval for one would re-read
         the party and the zone too, and move the counter - putting the party
         list through a full roster rebuild and the target bar through an
         eighteen-member walk for a fact neither of them holds. ]]
    it("keeps the party and the zone for a buff gain", function()
      boot.ctxs.targetbar.get_party()
      boot.ctxs.partylist.get_info()
      local party, info = boot.client_calls.party, boot.client_calls.info

      boot.handlers["gain buff"](43)
      boot.ctxs.targetbar.get_party()
      boot.ctxs.partylist.get_info()
      assert.are.equal(party, boot.client_calls.party, "a buff dropped the party read")
      assert.are.equal(info, boot.client_calls.info, "a buff dropped the zone read")
    end)

    it("keeps the counter still for a buff gain, so no roster is rebuilt", function()
      local before = boot.ctxs.partylist.generation()
      boot.handlers["gain buff"](43)
      assert.are.equal(before, boot.ctxs.partylist.generation())
    end)

    --[[ The one read that must NOT be cached: it is asked on every key event to
         decide whether a key belongs to the game's chat box or to the bar, and
         a verdict an interval old would swallow the first keystrokes after a
         chat line opens or closes. ]]
    it("leaves the chat-open check reading the client directly", function()
      local before = boot.client_calls.info
      boot.ctxs.crossbar.chat_open()
      boot.ctxs.crossbar.chat_open()
      assert.are.equal(before + 2, boot.client_calls.info, "chat_open went behind the cache")
    end)

    it("re-reads the client at once on a login", function()
      boot.ctxs.parambar.get_player()
      boot.handlers["login"]()
      boot.ctxs.parambar.get_player()
      assert.are.equal(2, boot.client_calls.player)
    end)

    -- Nothing draws once core detaches, so this is tidiness - but it is the
    -- last hole in the invalidation set, and an untested one would close again.
    --[[ A status change - engaging, resting, a death, a cutscene - moves the
         player and nothing else. Dropping the whole interval for one would
         re-read the party and the zone as well, and move the counter, putting
         the party list through a full roster rebuild for a fact it does not
         hold. Infrequent enough that it hardly matters, and inconsistent enough
         with the buff handler two blocks down that it would read as an
         oversight. ]]
    it("keeps the party and the counter on a status change", function()
      boot.ctxs.parambar.get_player()
      boot.ctxs.targetbar.get_party()
      local player, party = boot.client_calls.player, boot.client_calls.party
      local generation = boot.ctxs.partylist.generation()

      boot.handlers["status change"](0, 4)
      boot.ctxs.parambar.get_player()
      boot.ctxs.targetbar.get_party()
      assert.are.equal(player + 1, boot.client_calls.player, "the player was not re-read")
      assert.are.equal(party, boot.client_calls.party, "a status change dropped the party read")
      assert.are.equal(generation, boot.ctxs.partylist.generation())
    end)

    it("re-reads the client at once on a logout", function()
      boot.ctxs.parambar.get_player()
      boot.handlers["logout"]()
      boot.ctxs.parambar.get_player()
      assert.are.equal(2, boot.client_calls.player)
    end)

    it("re-reads the client at once on a zone change", function()
      boot.ctxs.parambar.get_player()
      boot.handlers["zone change"]()
      boot.ctxs.parambar.get_player()
      assert.are.equal(2, boot.client_calls.player)
    end)
  end)

  --[[ The hotbar reads the client exactly as the crossbar does, member for
       member, off the same service - and is registered after it, so where a
       slot of each lies on one point in edit mode the hotbar owns it
       (`service.slot_above`). Their keys are the keyboard map's. ]]
  describe("the hotbar", function()
    it("is built after the crossbar, over the same service and the same reads", function()
      assert.is_not_nil(boot.ctxs.hotbar)
      local crossbar_at, hotbar_at = nil, nil
      for index, name in ipairs(boot.built) do
        if name == "crossbar" then
          crossbar_at = index
        elseif name == "hotbar" then
          hotbar_at = index
        end
      end
      assert.is_true(crossbar_at ~= nil and hotbar_at ~= nil and crossbar_at < hotbar_at, "order")
      assert.are.equal(boot.service, boot.ctxs.hotbar.actions)
      for _, name in ipairs({
        "get_player",
        "get_mob_by_target",
        "generation",
        "get_items",
        "get_equipment",
        "parse_packet",
        "decode_extdata",
        "get_spells",
        "get_abilities",
        "get_spell_recasts",
        "get_ability_recasts",
        "file_exists",
        "chat_open",
      }) do
        assert.are.equal(boot.ctxs.crossbar[name], boot.ctxs.hotbar[name], name)
      end
    end)

    it("sits out in safe mode with the rest", function()
      local safe = harness.boot({ files = { ["addons/XIVHud/safe_mode"] = "" } })
      assert.is_nil(safe.ctxs.hotbar)
    end)
  end)

  describe("the skillchain indicator", function()
    it("is built over the service's engine, with an image constructor and nothing of the client", function()
      assert.is_not_nil(boot.ctxs.skillchain)
      assert.are.equal(boot.service, boot.ctxs.skillchain.actions)
      assert.are.equal(boot.ctxs.crossbar.new_image, boot.ctxs.skillchain.new_image)
      assert.is_nil(boot.ctxs.skillchain.get_player)
      assert.is_nil(boot.ctxs.skillchain.parse_packet)
      -- Every press goes through the service: no bar sends a command itself.
      assert.is_nil(boot.ctxs.crossbar.send_command)
      assert.is_nil(boot.ctxs.hotbar.send_command)
    end)
  end)

  --[[ The action service (lib/actionbar/service): built once, before core,
       over the same reads the components get, and fed every event before
       core dispatches it - never by a bar, or two bars would feed one engine
       twice. Only the entry point can say any of this. ]]
  describe("the action service", function()
    it("is built once and handed to core and to the crossbar", function()
      assert.is_not_nil(boot.service_deps)
      assert.are.equal(boot.service, boot.core_deps.actions)
      assert.are.equal(boot.service, boot.ctxs.crossbar.actions)
    end)

    it("reads the player and the target through the player service", function()
      assert.are.equal(boot.ctxs.crossbar.get_player, boot.service_deps.get_player)
      assert.are.equal(boot.ctxs.crossbar.get_mob_by_target, boot.service_deps.get_mob_by_target)
      assert.is_nil(boot.core_deps.get_mob_by_target, "core reads no target")
    end)

    -- For the weaponskill range gate's distance and nothing else: the queue
    -- still takes a death from the game's message alone.
    it("hands the action service the mob table through the player service, for the range gate", function()
      assert.are.equal(boot.ctxs.targetbar.get_mob_by_id, boot.service_deps.get_mob_by_id)
    end)

    it("reads its tuning off core's own config", function()
      assert.are.equal(boot.core_config, boot.service_deps.config())
    end)

    it("asks core whether the settings window is open, so a trip can be called off under it", function()
      assert.is_false(boot.service_deps.settings_open())
      boot.settings_open = true
      assert.is_true(boot.service_deps.settings_open())
    end)

    --[[ A screen's command is typed into the chat line, and a press made
         while that line is open is refused. The read is core's own raw one: a
         verdict an interval old would type into a line just opened. ]]
    it("reads the chat line raw, as core does, to refuse a typed opener's press", function()
      assert.are.equal(boot.core_deps.chat_open, boot.service_deps.chat_open)
      boot.chat_open = true
      assert.is_true(boot.service_deps.chat_open())
      boot.chat_open = false
      assert.is_false(boot.service_deps.chat_open())
    end)

    it("takes the members the crossbar no longer reads", function()
      for _, name in ipairs({
        "send_ipc",
        "set_equip",
        "decode_extdata",
        "random",
        "get_key_items",
      }) do
        assert.is_function(boot.service_deps[name], name .. " missing from the service")
      end
      for _, name in ipairs({ "send_ipc", "set_equip", "random", "get_key_items" }) do
        assert.is_nil(boot.ctxs.crossbar[name], name .. " still on the crossbar's ctx")
      end
    end)

    it("can ask the client to move an item into the inventory, and no bar can", function()
      boot.service_deps.get_item(5, 7, 1)
      assert.are.same({ { 5, 7, 1 } }, boot.item_moves)
      assert.is_nil(boot.ctxs.crossbar.get_item)
      assert.is_nil(boot.ctxs.hotbar.get_item)
    end)
    --[[ An assist press made while engaged reads who the assisted player is
         on and puts the cursor there (lib/actionbar/assist). Both reads are
         raw - asked at such a press, the mob's again before each cursor
         packet sent again, never per frame - and the packet is the
         library's to build and the service's to check before it is injected. ]]
    it("reads a mob by name and by index raw, for an assist made while engaged", function()
      boot.mobs_by_name.Zaon = { id = 1001 }
      boot.mobs_by_index[300] = { id = 17000001 }
      local before = boot.client_calls.mob
      assert.are.equal(boot.mobs_by_name.Zaon, boot.service_deps.get_mob_by_name("Zaon"))
      assert.are.equal(boot.mobs_by_index[300], boot.service_deps.get_mob_by_index(300))
      assert.are.equal(before, boot.client_calls.mob, "neither is one of the player service's reads")
      assert.is_nil(boot.ctxs.crossbar.get_mob_by_name)
      assert.is_nil(boot.ctxs.crossbar.get_mob_by_index)
    end)

    it("reads the party through the player service, for whose claim a mob is", function()
      assert.is_function(boot.service_deps.get_party)
      assert.are.equal(boot.ctxs.partylist.get_party, boot.service_deps.get_party)
    end)

    it("has the library build the packet that sets a target, as an incoming 0x058", function()
      assert.are.equal("built incoming 0x058", boot.service_deps.target_packet(777, 17000001, 55))
      local made = boot.packets_made[#boot.packets_made]
      assert.are.equal("incoming", made.direction)
      assert.are.equal(0x058, made.id)
      assert.are.same({ Player = 777, Target = 17000001, ["Player Index"] = 55 }, made.values)
    end)

    it("injects a packet as incoming, which sends the server nothing", function()
      boot.service_deps.inject_incoming(0x058, "raw packet")
      assert.are.same({ { id = 0x058, payload = "raw packet" } }, boot.injections)
    end)

    it("hands the service no packet builder when the libraries failed", function()
      local without = harness.boot({ require_fails = { packets = "no packets library" } })
      assert.is_nil(without.service_deps.target_packet)
    end)

    it("tells the service which chunks were injected", function()
      boot.fire("incoming chunk", 0x058, "raw", "raw", true, false)
      local call = boot.service_calls[#boot.service_calls]
      assert.are.equal("on_chunk", call.name)
      assert.is_true(call[4])
      boot.fire("incoming chunk", 0x058, "raw", "raw", false, false)
      assert.is_false(boot.service_calls[#boot.service_calls][4])
    end)

    it("hears every chunk before the components, with the one parse", function()
      boot.action = { category = 8, param = 144, targets = { { id = 1, actions = {} } } }
      boot.chunk(ACTION, "raw action bytes")
      local call = boot.service_calls[#boot.service_calls]
      assert.are.equal("on_chunk", call.name)
      assert.are.equal(ACTION, call[1])
      assert.are.equal("raw action bytes", call[2])
      assert.are.equal(boot.last_dispatch("chunk")[3], call[3], "the same parsed table, not a second decode")
    end)

    it("hears what the client sends, and answers it nothing", function()
      local answer = boot.fire("outgoing chunk", 0x01A, "raw out", "modified", false, false)
      local call = boot.service_calls[#boot.service_calls]
      assert.are.equal("on_outgoing", call.name)
      assert.are.equal(0x01A, call[1])
      assert.are.equal("raw out", call[2])
      assert.is_nil(answer, "a returned value would replace the packet")
    end)

    it("hears an action GearSwap injected", function()
      boot.fire("outgoing chunk", 0x01A, "injected", "injected", true, false)
      assert.are.equal("injected", boot.service_calls[#boot.service_calls][2])
    end)

    it("does not hear a packet another addon blocked, which never left", function()
      local before = #boot.service_calls
      boot.fire("outgoing chunk", 0x01A, "raw out", "modified", false, true)
      assert.are.equal(before, #boot.service_calls)
    end)

    it("hands it the outgoing text as the upstream addons left it", function()
      boot.fire("outgoing text", "/ta <stpc>", "/ta 12345", false)
      local call = boot.service_calls[#boot.service_calls]
      assert.are.equal("on_text", call.name)
      assert.are.equal("/ta 12345", call[1])
    end)

    it("blocks the text only when the service takes it", function()
      assert.is_nil(boot.fire("outgoing text", "/p hello", "/p hello", false))
      boot.service.on_text = function()
        return true
      end
      assert.is_true(boot.fire("outgoing text", "/ta 12345", "/ta 12345", false))
    end)

    it("tells the service no packets are coming when the libraries failed", function()
      assert.is_false(boot.service_deps.no_packets)
      local without = harness.boot({ require_fails = { packets = "no packets library" } })
      assert.is_true(without.service_deps.no_packets)
    end)

    it("registers nothing on the outgoing text in safe mode", function()
      local safe = harness.boot({ files = { ["addons/XIVHud/safe_mode"] = "" } })
      assert.is_nil(safe.handlers["outgoing text"])
    end)

    it("appends the queue's debug lines to debug.log, dated, beside load.log", function()
      boot.service_deps.debug_log("queue 1.00: start spell")
      boot.service_deps.debug_log("queue 2.00: finish spell, lock 3.00s")
      local written = boot.files["addons/XIVHud/debug.log"]
      assert.is_not_nil(written:find("queue 1.00: start spell\n", 1, true))
      assert.is_not_nil(written:find("queue 2.00: finish spell, lock 3.00s\n", 1, true))
      assert.is_not_nil(written:match("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d queue"))
    end)

    it("carries on when debug.log cannot be written, being inside the chunk handlers", function()
      boot.env.io.open = function()
        error("disk full")
      end
      assert.has_no.errors(function()
        boot.service_deps.debug_log("queue 1.00: start spell")
      end)
      boot.env.io.open = function()
        return nil, "denied"
      end
      assert.has_no.errors(function()
        boot.service_deps.debug_log("queue 1.00: start spell")
      end)
    end)

    describe("the line naming the build", function()
      local QUEUE_SOURCE = "addons/XIVHud/lib/actionbar/queue.lua"
      local STAMP = "%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d"

      local function lines(written)
        local found = {}
        for line in written:gmatch("[^\n]+") do
          found[#found + 1] = line
        end
        return found
      end

      local function version(booted)
        return (booted.env._addon.version:gsub("%p", "%%%0"))
      end

      it("comes ahead of the first debug line, and not again while the file is as it was left", function()
        local loaded = harness.boot({ files = { [QUEUE_SOURCE] = "abc\ndef\n" } })
        loaded.service_deps.debug_log("queue 1.00: start spell")
        loaded.service_deps.debug_log("queue 2.00: finish spell, lock 3.00s")
        local written = lines(loaded.files["addons/XIVHud/debug.log"])
        assert.are.equal(3, #written)
        local named = "^"
          .. STAMP
          .. " queue %d+%.%d%d: loaded XIVHud "
          .. version(loaded)
          .. " at "
          .. STAMP
          .. ", queue%.lua 8 bytes$"
        assert.is_not_nil(written[1]:match(named), written[1])
        assert.is_not_nil(written[2]:match("^" .. STAMP .. " queue 1%.00: start spell$"), written[2])
        assert.is_not_nil(written[3]:match("^" .. STAMP .. " queue 2%.00: finish spell, lock 3%.00s$"), written[3])
      end)

      it("gives the time and the size the load read, not those when it is written", function()
        local loaded = harness.boot({ files = { [QUEUE_SOURCE] = "abc\n" } })
        loaded.files[QUEUE_SOURCE] = "a longer source\n"
        loaded.env.os = setmetatable({
          date = function()
            return "LATER "
          end,
          clock = function()
            return 99999
          end,
        }, { __index = os })
        loaded.service_deps.debug_log("queue 1.00: start spell")
        local written = lines(loaded.files["addons/XIVHud/debug.log"])
        local first = written[1]
        assert.is_not_nil(
          first:match("^LATER queue %d+%.%d%d: loaded XIVHud %S+ at " .. STAMP .. ", queue%.lua 4 bytes$"),
          first
        )
        assert.is_nil(first:find("queue 99999.00", 1, true), first)
        assert.are.equal("LATER queue 1.00: start spell", written[2])
      end)

      it("reads the source as text, so on Windows its size is the one git stores", function()
        local mode
        for _, open in ipairs(boot.opens) do
          if open.path == QUEUE_SOURCE then
            mode = open.mode
          end
        end
        assert.are.equal("r", mode)
      end)

      it("says so where the source cannot be read", function()
        boot.service_deps.debug_log("queue 1.00: start spell")
        local first = lines(boot.files["addons/XIVHud/debug.log"])[1]
        assert.is_not_nil(first:match(" at " .. STAMP .. ", queue%.lua unreadable$"), first)
      end)

      describe("in a file changed since its last line", function()
        local DEBUG_LOG = "addons/XIVHud/debug.log"

        local function with_source()
          return harness.boot({ files = { [QUEUE_SOURCE] = "abc\n" } })
        end

        local function is_build(line)
          local pattern = "^" .. STAMP .. " queue %d+%.%d%d: loaded XIVHud %S+ at " .. STAMP .. ", queue%.lua 4 bytes$"
          return line:match(pattern) ~= nil
        end

        it("names the build again in a file started since", function()
          local loaded = with_source()
          loaded.service_deps.debug_log("queue 1.00: start spell")
          loaded.files[DEBUG_LOG] = "SHA-1: 2870a19\n"
          loaded.service_deps.debug_log("queue 2.00: finish spell, lock 3.00s")
          local written = lines(loaded.files[DEBUG_LOG])
          assert.are.equal(3, #written)
          assert.are.equal("SHA-1: 2870a19", written[1])
          assert.is_true(is_build(written[2]), written[2])
          assert.is_not_nil(written[3]:find("queue 2.00: finish spell, lock 3.00s", 1, true))
        end)

        it("names it again where the file was deleted", function()
          local loaded = with_source()
          loaded.service_deps.debug_log("queue 1.00: start spell")
          loaded.files[DEBUG_LOG] = nil
          loaded.service_deps.debug_log("queue 2.00: finish spell, lock 3.00s")
          local written = lines(loaded.files[DEBUG_LOG])
          assert.are.equal(2, #written)
          assert.is_true(is_build(written[1]), written[1])
        end)

        it("names it again after another client's line", function()
          local loaded = with_source()
          loaded.service_deps.debug_log("queue 1.00: start spell")
          loaded.files[DEBUG_LOG] = loaded.files[DEBUG_LOG] .. "2026-11-28 10:00:00 queue 5.00: start spell\n"
          loaded.service_deps.debug_log("queue 2.00: finish spell, lock 3.00s")
          local written = lines(loaded.files[DEBUG_LOG])
          assert.are.equal(5, #written)
          assert.is_true(is_build(written[4]), written[4])
        end)

        it("names it with the first line it does write, where an earlier one failed", function()
          local loaded = with_source()
          local open = loaded.env.io.open
          loaded.env.io.open = function()
            error("locked")
          end
          loaded.service_deps.debug_log("queue 1.00: start spell")
          loaded.env.io.open = open
          loaded.service_deps.debug_log("queue 2.00: finish spell, lock 3.00s")
          local written = lines(loaded.files[DEBUG_LOG])
          assert.are.equal(2, #written)
          assert.is_true(is_build(written[1]), written[1])
        end)
      end)
    end)

    it("reads the recasts the crossbar reads", function()
      assert.are.equal(boot.ctxs.crossbar.get_spell_recasts, boot.service_deps.get_spell_recasts)
      assert.are.equal(boot.ctxs.crossbar.get_ability_recasts, boot.service_deps.get_ability_recasts)
    end)

    it("registers nothing on the outgoing path in safe mode", function()
      local safe = harness.boot({ files = { ["addons/XIVHud/safe_mode"] = "" } })
      assert.is_nil(safe.handlers["outgoing chunk"])
    end)

    it("hears the status, the job change, the ipc message and the unload", function()
      boot.handlers["status change"](7, 0)
      boot.handlers["job change"](1, 99, 20, 49)
      boot.handlers["ipc message"]("xivhud warp")
      boot.handlers["unload"]()
      local names = {}
      for _, call in ipairs(boot.service_calls) do
        names[#names + 1] = call.name .. ":" .. tostring(call[1])
      end
      assert.are.same({ "on_status:7", "on_job_change:nil", "on_ipc:xivhud warp", "on_unload:nil" }, names)
    end)

    it("sits out in safe mode, and every handler that would reach it copes", function()
      local safe = harness.boot({ files = { ["addons/XIVHud/safe_mode"] = "" } })
      assert.is_nil(safe.service_deps, "built, it would hold a GearSwap slot with nothing to poll it")
      assert.is_nil(safe.core_deps.actions)
      assert.has_no.errors(function()
        safe.handlers["status change"](7, 0)
        safe.handlers["job change"](1, 99, 20, 49)
        safe.handlers["ipc message"]("xivhud warp")
        safe.handlers["unload"]()
      end)
      assert.are.equal("", safe.said():match("error in the") or "")
    end)

    it("takes the whole HUD down with it when it will not load", function()
      local without = harness.boot({ require_fails = { ["lib/actionbar/service"] = "no service" } })
      assert.is_nil(without.ctxs.crossbar)
      assert.is_nil(without.ctxs.parambar)
      -- The failure is reported where a player can ask for it: `//hud`.
      without.fire("addon command")
      assert.is_not_nil(without.said():find("did not load", 1, true))
      assert.is_not_nil(without.said():find("lib/actionbar/service", 1, true))
    end)
  end)

  describe("the incoming chunk dispatch", function()
    it("pre-parses the action packet and dispatches it as `parsed`", function()
      boot.action = { category = 8, param = 144, targets = { { id = 1, actions = {} } } }
      boot.chunk(ACTION, "raw action bytes")

      local dispatch = boot.last_dispatch("chunk")
      assert.are.equal(ACTION, dispatch[1])
      assert.are.equal("raw action bytes", dispatch[2])
      assert.are.same(boot.action, dispatch[3])
    end)

    -- The whole point of the hoist: targetbar's cast bar and the crossbar's
    -- skillchain engine both want this packet, and it is decoded once for
    -- the pair of them rather than once each.
    it("parses the action packet exactly once, however many components want it", function()
      boot.chunk(ACTION, "raw action bytes")

      assert.are.equal(1, #boot.action_parses)
      assert.are.equal("raw action bytes", boot.action_parses[1])
    end)

    it("uses windower.packets.parse_action for the action packet, not packets.parse", function()
      boot.chunk(ACTION, "raw action bytes")

      assert.are.equal(0, #boot.parsed_packets)
    end)

    -- parse_action is pcall'd, so a packet it cannot read costs the frame
    -- nothing: the raw bytes still go out, `parsed` is nil, and a component
    -- treating that as "nothing happened" is the contract it already has.
    it("dispatches a parse failure as a nil `parsed`, without throwing", function()
      boot.action_raises = true

      assert.has_no.errors(function()
        boot.chunk(ACTION, "unreadable")
      end)

      local dispatch = boot.last_dispatch("chunk")
      assert.are.equal(3, dispatch.n)
      assert.is_nil(dispatch[3])
      assert.are.equal("", boot.said():match("error in the incoming chunk handler") or "")
    end)

    it("still pre-parses the three party-list ids through packets.parse", function()
      for _, id in ipairs({ ALLIANCE, PARTY_MEMBER, CHAR }) do
        boot.chunk(id, "party bytes " .. id)

        local dispatch = boot.last_dispatch("chunk")
        assert.are.same({ packet = "party bytes " .. id }, dispatch[3])
      end

      assert.are.equal(3, #boot.parsed_packets)
      assert.are.equal(0, #boot.action_parses)
    end)

    -- Three readers - the crossbar's skillchain engine, expbar and the status
    -- bar - so it is decoded once here rather than once each, through the
    -- same packets.parse the party ids use (its field definition switches on
    -- the order byte, so every order comes through it).
    it("pre-parses the 0x063 character update once, for its three readers", function()
      boot.chunk(CHAR_UPDATE, "char update bytes")

      local dispatch = boot.last_dispatch("chunk")
      assert.are.equal("char update bytes", dispatch[2])
      assert.are.same({ packet = "char update bytes" }, dispatch[3])
      assert.are.equal(1, #boot.parsed_packets)
      assert.are.equal(0, #boot.action_parses)
    end)

    -- Both pre-parses are pcall'd: a packet the library cannot read costs
    -- the frame nothing, the raw bytes still go out, and `parsed` is nil -
    -- the contract every reader is written to. Unprotected, five bad packets
    -- would have guard disable the whole chunk handler for the session.
    it("dispatches a packets.parse failure as a nil `parsed`, without throwing", function()
      boot.parse_raises = true

      assert.has_no.errors(function()
        boot.chunk(CHAR_UPDATE, "unreadable")
        boot.chunk(ALLIANCE, "unreadable")
      end)

      local dispatch = boot.last_dispatch("chunk")
      assert.are.equal(3, dispatch.n)
      assert.are.equal("unreadable", dispatch[2])
      assert.is_nil(dispatch[3])
      assert.are.equal("", boot.said():match("error in the incoming chunk handler") or "")
    end)

    it("parses nothing for an id no component has a definition for", function()
      boot.chunk(PARTY_BUFFS, "buff bytes")

      local dispatch = boot.last_dispatch("chunk")
      assert.are.equal(3, dispatch.n)
      assert.are.equal("buff bytes", dispatch[2])
      assert.is_nil(dispatch[3])
      assert.are.equal(0, #boot.parsed_packets)
      assert.are.equal(0, #boot.action_parses)
    end)

    -- The mutation this kills: a component going back to parsing the packet
    -- itself. Neither can, because neither is handed a parser.
    it("hands no component its own action parser", function()
      assert.is_nil(boot.ctxs.targetbar.parse_action)
      assert.is_nil(boot.ctxs.crossbar.parse_action)
    end)
  end)

  --[[ The load check tells the player their install is incomplete, so a
       path it gets WRONG is worse than no check at all: it condemns a
       correct install and sends them re-copying files that are already
       there. It has been wrong twice - both times because a folder was
       moved and the manifest's prefix was rewritten by hand - and neither
       spelling could fail any test, because nothing had ever asserted the
       manifest describes the files that actually ship. ]]
  describe("the asset manifest", function()
    it("names only textures that ship in src/", function()
      boot.handlers["load"]()

      local checked, seen = {}, {}
      for _, open in ipairs(boot.opens) do
        local relative = open.path:match("(assets/.+)$")
        if relative and not seen[relative] then
          seen[relative] = true
          checked[#checked + 1] = relative
        end
      end

      -- Without this the whole test passes on an empty list, which is
      -- exactly what a renamed manifest or a load that died early leaves.
      assert.is_true(#checked > 40, "the manifest went quiet: " .. #checked .. " textures checked")

      local absent = {}
      for _, relative in ipairs(checked) do
        local file = io.open("src/" .. relative, "r")
        if file then
          file:close()
        else
          absent[#absent + 1] = relative
        end
      end
      assert.are.same({}, absent)
    end)
  end)
end)
