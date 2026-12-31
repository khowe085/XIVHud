local new_service = require("lib/actionbar/service")
local enchanted = require("lib/actionbar/enchanted")

local RING_EXT_WARMING = {
  type = "Enchanted Equipment",
  charges_remaining = 1,
  next_use_time = 1000000 - 18000,
  activation_time = 1000000 - 18000 + 31,
  usable = false,
}

local function resources()
  return {
    spells = {
      [1] = { id = 1, en = "Cure", type = "WhiteMagic", recast_id = 1, mp_cost = 8 },
      [261] = { id = 261, en = "Warp", type = "BlackMagic", recast_id = 261, mp_cost = 100 },
      -- Spells and abilities number their recasts apart: this is not a stratagem.
      [231] = { id = 231, en = "Bio II", type = "BlackMagic", recast_id = 231, mp_cost = 36 },
      -- Windower's table carries an unlearnable twin of Sleepga (363) on a
      -- recast the client never reports. The Sleepga II twin at 64 is made
      -- up, below the real id, so learnability decides rather than the id.
      [273] = { id = 273, en = "Sleepga", type = "BlackMagic", recast_id = 273 },
      [363] = { id = 363, en = "Sleepga", type = "BlackMagic", recast_id = 363, unlearnable = true },
      [274] = { id = 274, en = "Sleepga II", type = "BlackMagic", recast_id = 274 },
      [64] = { id = 64, en = "Sleepga II", type = "BlackMagic", recast_id = 64, unlearnable = true },
      [366] = { id = 366, en = "Graviga", type = "BlackMagic", recast_id = 366, unlearnable = true },
      -- Unlearnable in Windower's table, and cast off the Daybreak club.
      [360] = { id = 360, en = "Dispelga", type = "BlackMagic", recast_id = 360, unlearnable = true },
      -- Learnable twins, made up, so the lower id has to decide: one pair
      -- each way round in id, so pairs order cannot settle both.
      [500] = { id = 500, en = "Twin A", type = "BlackMagic", recast_id = 500 },
      [900] = { id = 900, en = "Twin A", type = "BlackMagic", recast_id = 900 },
      [901] = { id = 901, en = "Twin B", type = "BlackMagic", recast_id = 901 },
      [501] = { id = 501, en = "Twin B", type = "BlackMagic", recast_id = 501 },
      [136] = { id = 136, en = "Invisible", prefix = "/magic", targets = 5, levels = { [4] = 25 }, recast_id = 136 },
      [137] = { id = 137, en = "Sneak", prefix = "/magic", targets = 5, levels = { [4] = 20 }, recast_id = 137 },
    },
    job_abilities = {
      [605] = { id = 605, en = "Provoke", recast_id = 5, tp_cost = 0 },
      [700] = { id = 700, en = "Fight", recast_id = 100 },
      -- One from each family that shares a charged recast.
      [215] = { id = 215, en = "Penury", recast_id = 231 },
      [131] = { id = 131, en = "Fire Shot", recast_id = 195 },
      [688] = { id = 688, en = "Foot Kick", recast_id = 102 },
      [251] = { id = 251, en = "Ready", recast_id = 255 },
    },
    -- `range` 2 is a melee weaponskill's; a bow's or a gun's carries more.
    -- `targets` 32 is an enemy.
    weapon_skills = {
      [42] = { id = 42, en = "Savage Blade", skill = 4, range = 2, targets = 32 },
      [219] = { id = 219, en = "Leaden Salute", skill = 26, range = 12, targets = 32 },
    },
    skills = { [4] = { id = 4, en = "Sword" } },
    items = {
      [4181] = { id = 4181, en = "Instant Warp" },
      [26123] = { id = 26123, en = "Tavnazian Ring", slots = { [13] = true, [14] = true } },
      -- The reraise ladder's consumables and one piece of its gear.
      [5770] = { id = 5770, en = "Super Reraiser" },
      [4173] = { id = 4173, en = "Hi-Reraiser" },
      [4172] = { id = 4172, en = "Reraiser" },
      [4182] = { id = 4182, en = "Instant Reraise" },
      [14790] = { id = 14790, en = "Reraise Earring", slots = { [11] = true, [12] = true } },
    },
    mounts = { [1] = { name = "Chocobo" } },
    key_items = { [3000] = { category = "Mounts", name = "\226\153\170Chocobo" } },
    statuses = { [0] = { en = "Idle" }, [1] = { en = "Engaged" }, [2] = { en = "Dead" }, [7] = { en = "Resting" } },
    bags = {
      [0] = { id = 0, en = "Inventory", equippable = true },
      [3] = { id = 3, en = "Temporary", equippable = false },
      [1] = { id = 1, en = "Safe", equippable = false },
      [5] = { id = 5, en = "Satchel", equippable = false },
      [6] = { id = 6, en = "Sack", equippable = false },
      [7] = { id = 7, en = "Case", equippable = false },
    },
  }
end

local function world(opts)
  opts = opts or {}
  local res = (not opts.no_resources) and resources() or nil
  -- The equip delay the items resource names (`cast_delay`), when a test
  -- gives the ring one.
  if res ~= nil and opts.cast_delay ~= nil then
    res.items[26123].cast_delay = opts.cast_delay
  end
  local env = {
    chat = {},
    debug_log = {},
    commands = {},
    ipc = {},
    equips = {},
    pulls = {},
    -- The client's mobs by name and by index, and every packet injected:
    -- what an assist press reads and does while engaged.
    by_name = {},
    by_index = {},
    party = {},
    injected = {},
    now = 0,
    time = 1000000,
    suppressed = false,
    layout = false,
    player = {
      id = 777,
      main_job = "BLM",
      main_job_id = 4,
      main_job_level = 99,
      sub_job_id = 20,
      vitals = { mp = 200, tp = 1000 },
      buffs = {},
      status = 1,
    },
    known_spells = { [261] = true, [1] = true },
    spell_recasts = {},
    ability_recasts = {},
    items = { [0] = {} },
    ext = nil,
    target = { id = 99 },
    named = {},
    config = {
      delay = 5,
    },
  }
  local service = new_service({
    say = function(line)
      env.chat[#env.chat + 1] = line
    end,
    no_packets = opts.no_packets,
    debug_log = not opts.no_debug_log and function(line)
      env.debug_log[#env.debug_log + 1] = line
    end or nil,
    send_command = function(command)
      env.commands[#env.commands + 1] = command
    end,
    send_ipc = function(message)
      env.ipc[#env.ipc + 1] = message
    end,
    now = function()
      return env.now
    end,
    time = function()
      return env.time
    end,
    get_player = function()
      return env.player
    end,
    -- `target` is what <t> and <bt> hold; `named` gives any word its own mob,
    -- or `false` for nothing under it; a word in `throwing` cannot be read.
    get_mob_by_target = function(token)
      if token == "st" then
        return env.subtarget
      end
      if env.throwing == token then
        error("no such target")
      end
      if env.named[token] ~= nil then
        return env.named[token] or nil
      end
      if token == "t" or token == "bt" then
        env.asked_token = token
        return env.target
      end
      return nil
    end,
    get_mob_by_id = function(id)
      return env.mobs ~= nil and env.mobs[id] or nil
    end,
    -- An assist press made while engaged: off unless a test asks, so that
    -- every other press here is the one it always was.
    get_mob_by_name = opts.assist and function(name)
      return env.by_name[name]
    end or nil,
    get_mob_by_index = opts.assist and function(index)
      return env.by_index[index]
    end or nil,
    get_party = opts.assist and function()
      return env.party
    end or nil,
    -- A raw 0x058: whose target it sets at 0x04 and the target at 0x08.
    target_packet = opts.assist and function(player, target)
      local function u32(value)
        return string.char(
          value % 256,
          math.floor(value / 256) % 256,
          math.floor(value / 65536) % 256,
          math.floor(value / 16777216)
        )
      end
      return string.rep("\0", 4) .. u32(player) .. u32(target) .. string.rep("\0", 4)
    end or nil,
    inject_incoming = opts.assist and function(id, raw)
      env.injected[#env.injected + 1] = { id = id, raw = raw }
    end or nil,
    get_items = function(bag)
      return env.items[bag]
    end,
    get_spells = function()
      return env.known_spells
    end,
    get_abilities = function()
      return { job_abilities = {}, weapon_skills = { 42 } }
    end,
    get_key_items = function()
      return {}
    end,
    get_spell_recasts = function()
      return env.spell_recasts
    end,
    get_ability_recasts = function()
      return env.ability_recasts
    end,
    -- The client puts the piece on: the poll reads that status back. A test
    -- holds it off (a GearSwap swap in flight) with `equip_lands = false`.
    set_equip = function(bag_slot, equip_slot, bag)
      env.equips[#env.equips + 1] = { bag_slot, equip_slot, bag }
      if env.equip_lands == false then
        return
      end
      for _, item in ipairs(env.items[bag] or {}) do
        if item.slot == bag_slot then
          item.status = enchanted.EQUIPPED
        end
      end
    end,
    get_item = not opts.no_get_item and function(bag, slot, count)
      env.pulls[#env.pulls + 1] = { bag, slot, count }
    end or nil,
    -- One ext for every item unless a test gives an item its own.
    decode_extdata = function(item)
      return env.ext_by_id ~= nil and env.ext_by_id[item.id] or env.ext
    end,
    random = function()
      return 1
    end,
    resources = res,
    suppressed = function()
      return env.suppressed
    end,
    layout_active = function()
      return env.layout
    end,
    settings_open = function()
      return env.settings_open
    end,
    -- The chat line, which a typed opener's press is refused under.
    chat_open = not opts.no_chat_open and function()
      return env.chat_open == true
    end or nil,
    config = function()
      return env.config
    end,
  })
  env.res = res
  return service, env
end

local function said(env)
  return table.concat(env.chat, "\n")
end

local function logged(env)
  return table.concat(env.debug_log, "\n")
end

-- A ring in the bag whose enchantment is still warming: the equip -> wait ->
-- use path, exactly as the widget spec drives it.
local function ring_in_bag(env)
  env.items[0] = { enabled = true, { id = 26123, slot = 4, status = 0, count = 1 } }
  env.ext = {}
  for key, value in pairs(RING_EXT_WARMING) do
    env.ext[key] = value
  end
  -- Warp the spell is the top rung; take it away so the ladder reaches the ring.
  env.known_spells = {}
  env.player.vitals.mp = 0
end

describe("the action service", function()
  describe("the reraise ladder", function()
    it("equips the earring once no spell or item can go, and waits out its warm-up", function()
      --[[ None of the four consumables is in the bag, so the ladder reaches
           the gear. The earring warms for thirty seconds and the scheduler
           must not give up on it at the first poll. ]]
      local service, env = world()
      env.items[0] = { enabled = true, { id = 14790, slot = 4, status = 0, count = 1 } }
      env.ext = {}
      for key, value in pairs(RING_EXT_WARMING) do
        env.ext[key] = value
      end
      service.builtin("reraise")
      assert.are.same({ "gs disable ear1" }, env.commands)
      assert.are.same({ { 4, 11, 0 } }, env.equips)
      env.now = 1
      service.tick()
      assert.are.same({ "gs disable ear1" }, env.commands, "still warming, still held")
      env.ext.usable = true
      env.now = 2
      service.tick()
      assert.are.same({ "gs disable ear1", 'input /item "Reraise Earring" <me>', "gs enable ear1" }, env.commands)
    end)

    it("refuses while Reraise is already on and touches nothing", function()
      local service, env = world()
      env.items[0] = { enabled = true, { id = 14790, slot = 4, status = 0, count = 1 } }
      env.player.buffs = { 113 }
      assert.are.equal("Reraise is already active", service.builtin("reraise"))
      assert.are.same({}, env.commands)
      assert.are.same({}, env.equips)
    end)
  end)

  --[[ A ladder item that is only in the satchel, sack or case: one is moved
       into the inventory and used when it lands (Kevin, 2026-12-12). ]]
  describe("a ladder item in another bag", function()
    local HI_RERAISER = 4173
    local USE = 'input /item "Hi-Reraiser" <me>'

    local function stored(bag)
      local service, env = world()
      env.items[0] = { enabled = true, max = 80, count = 0 }
      env.items[bag or 5] = { enabled = true, { id = HI_RERAISER, slot = 7, count = 3, status = 0 } }
      return service, env
    end

    local function lands(env)
      env.items[0][1] = { id = HI_RERAISER, slot = 1, count = 1, status = 0 }
    end

    it("moves one into the inventory and uses it once it is there, saying nothing", function()
      local service, env = stored()
      assert.is_nil(service.builtin("reraise"))
      assert.are.same({ { 5, 7, 1 } }, env.pulls)
      assert.are.same({}, env.commands)
      env.now = 0.25
      service.tick()
      assert.are.same({}, env.commands, "not there yet")
      lands(env)
      env.now = 0.5
      service.tick()
      assert.are.same({ USE }, env.commands)
      assert.are.same({}, env.chat)
      env.now = 1
      service.tick()
      assert.are.same({ USE }, env.commands, "used once")
      assert.are.same({ { 5, 7, 1 } }, env.pulls)
    end)

    it("reads the inventory four times a second, not every frame", function()
      local service, env = stored()
      service.builtin("reraise")
      env.now = 0.25
      service.tick()
      lands(env)
      env.now = 0.3
      service.tick()
      assert.are.same({}, env.commands)
      env.now = 0.5
      service.tick()
      assert.are.same({ USE }, env.commands)
    end)

    it("gives up after five seconds and says so", function()
      local service, env = stored()
      service.builtin("reraise")
      env.now = 4.9
      service.tick()
      assert.are.same({}, env.chat)
      env.now = 5
      service.tick()
      assert.are.same({ "Hi-Reraiser never arrived" }, env.chat)
      lands(env)
      env.now = 6
      service.tick()
      assert.are.same({}, env.commands, "a pull given up on uses nothing later")
    end)

    it("looks in the sack and the case too, and nowhere else", function()
      for _, bag in ipairs({ 6, 7 }) do
        local service, env = stored(bag)
        service.builtin("reraise")
        assert.are.same({ { bag, 7, 1 } }, env.pulls)
      end
      local service, env = stored(1)
      assert.are.equal("no way to reraise right now", service.builtin("reraise"))
      assert.are.same({}, env.pulls)
    end)

    it("leaves a bag the client has switched off alone", function()
      local service, env = stored()
      env.items[5].enabled = false
      assert.are.equal("no way to reraise right now", service.builtin("reraise"))
      assert.are.same({}, env.pulls)
    end)

    it("refuses with a hint when the inventory is full, moving nothing", function()
      local service, env = stored()
      env.items[0] = { enabled = true, max = 1, count = 1, { id = 4181, slot = 1, count = 1, status = 0 } }
      assert.are.equal("Hi-Reraiser is in your satchel - inventory full", service.builtin("reraise"))
      assert.are.same({}, env.pulls)
    end)

    it("counts the occupied slots where the client reports no count", function()
      local service, env = stored()
      env.items[0] = { enabled = true, max = 1, { id = 4181, slot = 1, count = 1, status = 0 } }
      assert.are.equal("Hi-Reraiser is in your satchel - inventory full", service.builtin("reraise"))
    end)

    it("pulls nothing where the client cannot be asked to move an item", function()
      local service, env = world({ no_get_item = true })
      env.items[0] = { enabled = true, max = 80, count = 0 }
      env.items[5] = { enabled = true, { id = HI_RERAISER, slot = 7, count = 3, status = 0 } }
      assert.are.equal("no way to reraise right now", service.builtin("reraise"))
    end)

    it("is one wait at a time, like a warm-up", function()
      local service, env = stored()
      service.builtin("reraise")
      service.builtin("reraise")
      assert.are.same({ { 5, 7, 1 } }, env.pulls)
      assert.are.same({ "item already in progress - Hi-Reraiser" }, env.chat)
    end)

    it("goes from a bar slot as it does from the verb", function()
      local service, env = stored()
      env.config.queue = "on"
      service.fire({ type = "reraise" }, {})
      assert.are.same({ { 5, 7, 1 } }, env.pulls)
      lands(env)
      env.now = 0.25
      service.tick()
      assert.are.same({ USE }, env.commands)
    end)

    local function act(category)
      return { actor_id = 777, category = category, param = category == 8 and 24931 or 1, targets = {} }
    end

    it("sends a typed verb's use at once, cast or no: typed commands are never held", function()
      local service, env = stored()
      env.config.queue = "on"
      service.builtin("reraise")
      service.on_chunk(0x028, "raw", act(8))
      lands(env)
      env.now = 0.25
      service.tick()
      assert.are.same({ USE }, env.commands)
    end)

    it("answers a ladder pressed again while the pull is out, landed or not, and uses it once", function()
      for _, press in ipairs({
        function(service)
          service.builtin("reraise")
        end,
        function(service)
          service.fire({ type = "reraise" }, {})
        end,
      }) do
        local service, env = stored()
        press(service)
        lands(env)
        press(service)
        assert.are.same({ "item already in progress - Hi-Reraiser" }, env.chat)
        assert.are.same({}, env.commands)
        env.now = 0.25
        service.tick()
        assert.are.same({ USE }, env.commands)
      end
    end)

    it("leaves every other press alone while a pull is out", function()
      local service, env = stored()
      service.builtin("reraise")
      service.fire({ type = "ma", action = "Cure", target = "t" }, {})
      assert.are.same({ 'input /ma "Cure" <t>' }, env.commands)
    end)

    it("holds a bar slot's use through a cast and its lock when the item lands in one", function()
      local service, env = stored()
      env.config.queue = "on"
      service.fire({ type = "reraise" }, {})
      service.on_chunk(0x028, "raw", act(8))
      lands(env)
      env.now = 0.25
      service.tick()
      assert.are.same({}, env.commands, "held: sent now, the game would refuse it")
      service.on_chunk(0x028, "raw", act(4))
      env.now = env.now + 3.01
      service.tick()
      assert.are.same({ USE }, env.commands)
    end)

    it("tries the pull where the client does not say how large the inventory is", function()
      local service, env = stored()
      env.items[0] = { enabled = true }
      service.builtin("reraise")
      assert.are.same({ { 5, 7, 1 } }, env.pulls)
    end)

    it("is dropped by suppression, as a warm-up is", function()
      local service, env = stored()
      service.builtin("reraise")
      env.suppressed = true
      env.now = 0.25
      service.tick()
      env.suppressed = false
      lands(env)
      env.now = 0.5
      service.tick()
      assert.are.same({}, env.commands)
    end)
  end)

  describe("weapon state", function()
    it("starts sheathed and flips on the draw built-in", function()
      local service, env = world()
      assert.are.equal("sheathed", service.weapon_state())
      service.builtin("draw")
      assert.are.equal("drawn", service.weapon_state())
      assert.is_true(service.draw_state().weapon_drawn)
      assert.are.same({}, env.commands, "entering drawn sends nothing")
      service.builtin("draw")
      assert.are.equal("sheathed", service.weapon_state())
      assert.are.same({ "input /attack off" }, env.commands, "leaving drawn sheathes in game")
    end)

    it("enters drawn on an engage and stays there when the game disengages", function()
      local service = world()
      service.on_status(1)
      assert.are.equal("drawn", service.weapon_state())
      service.on_status(0)
      assert.are.equal("drawn", service.weapon_state())
    end)
  end)

  --[[ Whether a command can be sent later than its press, and what it is
       pinned to: the id a word that moves stood for at the press, and nothing
       for a word that cannot move. Anything else cannot be pinned. ]]
  describe("the target pin", function()
    it("pins the battle target to the id under it", function()
      local service, env = world()
      local pinned, id = service.pin_target('input /item "Ring" <bt>', "bt")
      assert.is_true(pinned)
      assert.are.equal(99, id)
      assert.are.equal("bt", env.asked_token)
    end)

    it("pins a word that cannot move to no id", function()
      local service = world()
      for _, word in ipairs({ "me", "pet" }) do
        local pinned, id = service.pin_target('input /item "Ring" <' .. word .. ">", word)
        assert.is_true(pinned, word)
        assert.is_nil(id, word)
      end
    end)

    it("folds a hand-edited upper-case token before pinning it", function()
      local service = world()
      local pinned, id = service.pin_target('input /item "Ring" <T>', "T")
      assert.is_true(pinned)
      assert.are.equal(99, id)
    end)

    it("refuses a token it cannot pin", function()
      local service = world()
      assert.is_false(service.pin_target('input /item "Ring" <st>', "st"))
    end)

    it("refuses a word with nothing under it", function()
      local service, env = world()
      env.target = nil
      assert.is_false(service.pin_target('input /item "Ring" <t>', "t"))
    end)

    it("refuses a command that does not end in the token it names", function()
      local service = world()
      assert.is_false(service.pin_target('input /item "Ring" <me>', "t"))
    end)

    it("refuses what is no command", function()
      local service = world()
      assert.is_false(service.pin_target(nil, "t"))
    end)
  end)

  --[[ What a pinned command is sent as. The game reads no id: `/ws "Slice"
       17555873` drew "A command error occurred" four times of four on a job
       GearSwap was not handling (Kevin, 2026-11-25), since it is GearSwap
       that reads one. So the mob goes under a word of the game's own. ]]
  describe("the aim", function()
    local RING = 'input /item "Ring" <t>'
    local PICKED = 'input /ma "Cure" <stpc>'
    local MOB = 4242

    it("leaves a command as it was typed while that word still names the mob", function()
      local service = world()
      local command, word = service.aimed_command(RING, 99)
      assert.are.equal(RING, command)
      assert.are.equal("t", word)
    end)

    it("leaves <bt> as typed while it still names the mob", function()
      local service, env = world()
      env.named.t = false
      local command, word = service.aimed_command('input /item "Ring" <bt>', 99)
      assert.are.equal('input /item "Ring" <bt>', command)
      assert.are.equal("bt", word)
    end)

    it("leaves a hand-edited upper-case token as it was typed", function()
      local service = world()
      local command, word = service.aimed_command('input /item "Ring" <T>', 99)
      assert.are.equal('input /item "Ring" <T>', command)
      assert.are.equal("t", word)
    end)

    it("goes under another word once the one typed has moved on", function()
      local service, env = world()
      env.target = { id = 5 }
      env.named.p2 = { id = 99 }
      local command, word = service.aimed_command(RING, 99)
      assert.are.equal('input /item "Ring" <p2>', command)
      assert.are.equal("p2", word)
    end)

    it("names a cursor's pick, whose own token names nothing once it is made", function()
      local service, env = world()
      env.named.lastst = { id = MOB }
      assert.are.equal('input /ma "Cure" <lastst>', (service.aimed_command(PICKED, MOB)))
    end)

    for _, word in ipairs({
      "me",
      "lastst",
      "t",
      "pet",
      "p1",
      "p2",
      "p3",
      "p4",
      "p5",
      "a10",
      "a11",
      "a12",
      "a13",
      "a14",
      "a15",
      "a20",
      "a21",
      "a22",
      "a23",
      "a24",
      "a25",
    }) do
      it("can name a mob by <" .. word .. ">", function()
        local service, env = world()
        env.target = nil
        env.named[word] = { id = MOB }
        local command, named = service.aimed_command(PICKED, MOB)
        assert.are.equal('input /ma "Cure" <' .. word .. ">", command)
        assert.are.equal(word, named)
      end)
    end

    it("takes <me> ahead of <lastst>, and <lastst> ahead of <t>", function()
      local service, env = world()
      env.target = { id = MOB }
      env.named.lastst = { id = MOB }
      env.named.me = { id = MOB }
      assert.are.equal('input /ma "Cure" <me>', (service.aimed_command(PICKED, MOB)))
      env.named.me = nil
      assert.are.equal('input /ma "Cure" <lastst>', (service.aimed_command(PICKED, MOB)))
      env.named.lastst = nil
      assert.are.equal('input /ma "Cure" <t>', (service.aimed_command(PICKED, MOB)))
    end)

    -- Windower's is "not guaranteed to return the same mob as <bt>" (the
    -- wiki's FFXI Functions page), so only a slot typed with it goes under it.
    it("never puts a mob under <bt> that was not typed with it", function()
      local service, env = world()
      env.named.t = false
      env.named.bt = { id = MOB }
      assert.is_nil(service.aimed_command(PICKED, MOB))
      assert.is_nil(service.aimed_command(RING, MOB))
    end)

    it("answers nothing where no word names the mob", function()
      local service = world()
      assert.is_nil(service.aimed_command(RING, MOB))
    end)

    it("takes a word with a mob of no id under it for one that names nothing", function()
      local service, env = world()
      env.named.lastst = {}
      env.named.p1 = { id = MOB }
      assert.are.equal('input /ma "Cure" <p1>', (service.aimed_command(PICKED, MOB)))
    end)

    --[[ Asked under the frame tick's guard and the text handler's, where
         five errors switch the handler off, and of words no live client has
         been asked for. ]]
    it("takes a word that cannot be read for one that names nothing", function()
      local service, env = world()
      env.throwing = "lastst"
      env.named.p1 = { id = MOB }
      assert.are.equal('input /ma "Cure" <p1>', (service.aimed_command(PICKED, MOB)))
    end)

    it("answers nothing for a command that ends in no token", function()
      local service, env = world()
      env.named.lastst = { id = MOB }
      assert.is_nil(service.aimed_command('input /ma "Cure"', MOB))
    end)

    it("answers nothing for no id, or for what is no command", function()
      local service = world()
      assert.is_nil(service.aimed_command(RING, nil))
      assert.is_nil(service.aimed_command(nil, 99))
    end)
  end)

  describe("a slot press", function()
    it("sends the record's command and flashes", function()
      local service, env = world()
      local flashed = 0
      service.fire({ type = "ma", action = "Cure", target = "t" }, {
        flash = function()
          flashed = flashed + 1
        end,
      })
      assert.are.same({ 'input /ma "Cure" <t>' }, env.commands)
      assert.are.equal(1, flashed)
    end)

    it("is silent for an empty slot", function()
      local service, env = world()
      service.fire(nil, {})
      assert.are.same({}, env.commands)
      assert.are.equal("", said(env))
    end)
  end)

  --[[ Whom a press assists is the session's: `//hud assist <target>` leaves
       the game's own /assist of that target with the service, which sends it
       at every press. No Windower alias is made for it (Kevin, 2026-11-25). ]]
  describe("assist", function()
    local SLOT = { type = "assist" }
    local UNSET = "assist has no target yet - //hud assist <target>"

    it("takes a target and answers whom, sending nothing yet and making no alias", function()
      local service, env = world()
      assert.are.equal("assist: Bob", service.assist("Bob"))
      assert.are.same({}, env.commands)
    end)

    it("sends the game's /assist of that target from a slot", function()
      local service, env = world()
      service.assist("Bob")
      service.fire(SLOT, {})
      assert.are.same({ "input /assist Bob" }, env.commands)
    end)

    it("sends it from the console too, with nothing to say", function()
      local service, env = world()
      service.assist("Bob")
      assert.is_nil(service.builtin("assist"))
      assert.are.same({ "input /assist Bob" }, env.commands)
      assert.are.equal("", said(env))
    end)

    it("sends it at every press, and the newest target's once another is given", function()
      local service, env = world()
      service.assist("Bob")
      service.fire(SLOT, {})
      service.fire(SLOT, {})
      service.assist("<p1>")
      service.fire(SLOT, {})
      assert.are.same({ "input /assist Bob", "input /assist Bob", "input /assist <p1>" }, env.commands)
    end)

    it("sends nothing for a slot pressed before any target was given, and says how to give one", function()
      local service, env = world()
      service.fire(SLOT, {})
      assert.are.same({}, env.commands)
      assert.are.equal(UNSET, said(env))
    end)

    it("answers the same to the console's press", function()
      local service, env = world()
      assert.are.equal(UNSET, service.builtin("assist"))
      assert.are.same({}, env.commands)
    end)

    it("sends nothing for a target it refuses, and answers the form", function()
      local service, env = world()
      assert.are.equal("assist <target> - one name, or one target like <p1>", service.assist("Bob;quit"))
      assert.are.same({}, env.commands)
    end)

    it("keeps the target it had through one it refuses", function()
      local service, env = world()
      service.assist("Bob")
      service.assist("Bob;quit")
      service.fire(SLOT, {})
      assert.are.same({ "input /assist Bob" }, env.commands)
    end)

    it("keeps a target to itself: another service has none", function()
      local service = world()
      service.assist("Bob")
      local other, env = world()
      other.fire(SLOT, {})
      assert.are.same({}, env.commands)
    end)

    --[[ A press with no target to go at leaves no packet for the queue to
         write, so the press is written itself. ]]
    describe("in the queue's debug log", function()
      local function debugging()
        local service, env = world()
        env.config.queue = "debug"
        return service, env
      end

      it("writes each press, and where it came from when it is told", function()
        local service, env = debugging()
        service.fire({ type = "assist" }, { from = "hotbar 3:7" })
        service.fire({ type = "assist" }, {})
        service.assist("Bob")
        service.builtin("assist")
        assert.are.same({
          "queue 0.00: assist pressed, hotbar 3:7",
          "queue 0.00: assist pressed",
          "queue 0.00: assist target set: /assist Bob",
          "queue 0.00: assist pressed, //hud assist",
        }, env.debug_log)
      end)

      it("writes a press that had no target to go at, whatever pressed it", function()
        local service, env = debugging()
        service.fire({ type = "assist" }, { from = "hotbar 3:7" })
        service.builtin("assist")
        assert.are.same({
          "queue 0.00: assist pressed, hotbar 3:7",
          "queue 0.00: assist pressed, //hud assist",
        }, env.debug_log)
      end)

      it("writes the target it was given", function()
        local service, env = debugging()
        service.assist("<p1>")
        assert.are.same({ "queue 0.00: assist target set: /assist <p1>" }, env.debug_log)
      end)

      it("writes nothing of a target it refused", function()
        local service, env = debugging()
        service.assist("Bob;quit")
        assert.are.same({}, env.debug_log)
      end)

      it("writes no press of any other action", function()
        local service, env = debugging()
        service.fire({ type = "ex", action = "exec x.txt" }, { from = "hotbar 3:7" })
        service.builtin("draw")
        assert.are.same({}, env.debug_log)
      end)

      it("writes nothing outside debug", function()
        local service, env = world()
        env.config.queue = "on"
        service.fire({ type = "assist" }, { from = "hotbar 3:7" })
        service.assist("Bob")
        assert.are.same({}, env.debug_log)
      end)
    end)

    --[[ Engaged, the game ignores /assist, so the press does the switch itself
         (lib/actionbar/assist, whose own spec has the rules). The wiring alone
         is under test here: what a press, the typed verb and the tick reach. ]]
    describe("while engaged", function()
      local MOB = 17000001

      -- A live monster Bob, of your party, has claimed.
      local function monster(id, index)
        local mob = { id = id, index = index, is_npc = true, spawn_type = 16, hpp = 80, valid_target = true }
        mob.claim_id = 1001
        return mob
      end

      local function engaged()
        local service, env = world({ assist = true })
        env.config.queue = "debug"
        env.player.index = 55
        env.party = { p1 = { name = "Bob", mob = { id = 1001 } } }
        env.by_name.Bob = { id = 1001, is_npc = false, target_index = 300 }
        env.by_index[300] = monster(MOB, 300)
        service.assist("Bob")
        env.debug_log = {}
        return service, env
      end

      it("sets the cursor on the assisted player's mob in place of the /assist", function()
        local service, env = engaged()
        service.fire(SLOT, {})
        assert.are.same({}, env.commands)
        assert.are.equal(1, #env.injected)
        assert.are.equal(0x058, env.injected[1].id)
      end)

      it("attacks on the tick that finds the cursor there", function()
        local service, env = engaged()
        service.fire(SLOT, {})
        service.tick()
        assert.are.same({}, env.commands)
        env.target = { id = MOB }
        service.tick()
        assert.are.same({ "input /attack <t>" }, env.commands)
      end)

      it("does the same for the typed verb", function()
        local service, env = engaged()
        assert.is_nil(service.builtin("assist"))
        assert.are.equal(1, #env.injected)
        assert.are.same({}, env.commands)
      end)

      it("reads whoever the verb last named", function()
        local service, env = engaged()
        env.by_name.Amy = { id = 1002, is_npc = false, target_index = 301 }
        env.by_index[301] = monster(MOB + 1, 301)
        service.assist("Amy")
        env.debug_log = {}
        service.fire(SLOT, {})
        assert.are.same({
          "queue 0.00: assist pressed",
          "queue 0.00: assist while engaged: <t> set to " .. (MOB + 1),
        }, env.debug_log)
      end)

      it("sends the /assist as it was where the player's mob cannot be read", function()
        local service, env = engaged()
        env.by_name = {}
        service.fire(SLOT, {})
        assert.are.same({ "input /assist Bob" }, env.commands)
        assert.are.same({}, env.injected)
      end)

      -- The mob you are fighting is known by your own packets, which the
      -- service passes on: a press there brings the cursor back and no more.
      it("tells it of your swings, so that the mob already fought is never attacked", function()
        local service, env = engaged()
        service.on_chunk(0x028, "raw", { actor_id = 777, category = 1, targets = { { id = MOB } } })
        service.fire(SLOT, {})
        assert.are.equal(1, #env.injected)
        env.target = { id = MOB }
        service.tick()
        assert.are.same({}, env.commands)
      end)

      it("tells it of the mob you asked to engage", function()
        local service, env = engaged()
        -- A raw outgoing 0x01A: an engage, category 2 at 0x0A, of MOB at 0x04.
        local engage = string.rep("\0", 4)
          .. string.char(0x41, 0x66, 0x03, 0x01)
          .. string.rep("\0", 2)
          .. string.char(2, 0)
          .. string.rep("\0", 4)
        service.on_outgoing(0x01A, engage)
        service.fire(SLOT, {})
        env.target = { id = MOB }
        service.tick()
        assert.are.same({}, env.commands)
      end)

      it("tells it when the fight ends", function()
        local service, env = engaged()
        service.on_chunk(0x028, "raw", { actor_id = 777, category = 1, targets = { { id = MOB } } })
        service.on_status(0)
        service.on_status(1)
        service.fire(SLOT, {})
        env.target = { id = MOB }
        service.tick()
        assert.are.same({ "input /attack <t>" }, env.commands)
      end)

      it("tells it of the mob the game auto-targets you to", function()
        local service, env = engaged()
        -- A raw 0x029: you at 0x04, MOB at 0x08 and message 234 at 0x18.
        local auto_target = string.rep("\0", 4)
          .. string.char(0x09, 0x03, 0, 0)
          .. string.char(0x41, 0x66, 0x03, 0x01)
          .. string.rep("\0", 12)
          .. string.char(234, 0, 0, 0)
        service.on_chunk(0x029, auto_target, nil)
        service.fire(SLOT, {})
        assert.are.equal(1, #env.injected)
        env.target = { id = MOB }
        service.tick()
        assert.are.same({}, env.commands)
      end)

      -- Only an assist is the module's: with a target set and its mob in
      -- reach, any other press goes as it always did.
      it("leaves every other press as it was", function()
        local service, env = engaged()
        service.fire({ type = "ma", action = "Cure", target = "me" }, {})
        assert.are.same({ 'input /ma "Cure" <me>' }, env.commands)
        service.builtin("draw")
        service.builtin("draw")
        assert.are.same({ 'input /ma "Cure" <me>', "input /attack off" }, env.commands)
        assert.are.same({}, env.injected)
      end)

      -- The mob you are fighting is the module's to keep, whatever the queue
      -- is set to: its packets reach it with the queue off.
      it("keeps the mob you are fighting with the queue off", function()
        local service, env = engaged()
        env.config.queue = "off"
        service.on_chunk(0x028, "raw", { actor_id = 777, category = 1, targets = { { id = MOB } } })
        service.fire(SLOT, {})
        assert.are.equal(1, #env.injected)
        env.target = { id = MOB }
        service.tick()
        assert.are.same({}, env.commands)
      end)

      it("sets the cursor again on its own frame clock, where the first packet did not take", function()
        local service, env = engaged()
        service.fire(SLOT, {})
        env.now = 0.24
        service.tick()
        assert.are.equal(1, #env.injected)
        env.now = 0.25
        service.tick()
        assert.are.equal(2, #env.injected)
      end)

      it("reads the party for whose claim the mob is", function()
        local service, env = engaged()
        env.party = {}
        service.fire(SLOT, {})
        assert.are.same({ "input /assist Bob" }, env.commands, "nobody of yours has claimed it")
        assert.are.same({}, env.injected)
      end)

      it("sends the /assist as it was while idle", function()
        local service, env = engaged()
        env.player.status = 0
        service.fire(SLOT, {})
        assert.are.same({ "input /assist Bob" }, env.commands)
        assert.are.same({}, env.injected)
      end)

      it("says what it did in the queue's debug log", function()
        local service, env = engaged()
        service.fire(SLOT, { from = "hotbar 3:7" })
        assert.are.same({
          "queue 0.00: assist pressed, hotbar 3:7",
          "queue 0.00: assist while engaged: <t> set to " .. MOB,
        }, env.debug_log)
      end)
    end)
  end)

  describe("a warp", function()
    it("counts the spell rung down and fires it when the delay runs out", function()
      local service, env = world()
      service.warp(false)
      assert.is_not_nil(said(env):find("Warp in 5 seconds"), "said: " .. said(env))
      assert.are.same({}, env.commands, "held for the countdown")
      env.now = 5
      service.tick()
      assert.are.same({ 'input /ma "Warp" <me>' }, env.commands)
    end)

    it("broadcasts `warp all` only where the local warp commits", function()
      local service, env = world()
      service.warp(true)
      assert.are.same({}, env.ipc, "not at the press")
      env.now = 5
      service.tick()
      assert.are.same({ service.ipc_warp_message }, env.ipc)
    end)

    it("warps locally on the broadcast and never re-broadcasts", function()
      local service, env = world()
      env.config.delay = 0
      service.on_ipc(service.ipc_warp_message)
      assert.are.same({ 'input /ma "Warp" <me>' }, env.commands)
      assert.are.same({}, env.ipc)
    end)

    it("holds GearSwap, equips the ring, waits out the warmup, uses it and releases", function()
      local service, env = world()
      ring_in_bag(env)
      service.warp(false)
      assert.are.same({ "gs disable ring1" }, env.commands)
      assert.are.same({ { 4, 13, 0 } }, env.equips)
      env.now = 1
      service.tick()
      assert.are.equal(1, #env.commands, "still warming")
      env.ext.usable = true
      -- Warm, and held to the five-second travel delay from the press.
      env.now = 5
      service.tick()
      assert.are.equal('input /item "Tavnazian Ring" <me>', env.commands[2])
      assert.are.equal("gs enable ring1", env.commands[3])
    end)

    --[[ The ladder notes every rung it walks past, and those notes are the
         whole answer when nothing fires. When a lower rung DOES go they are
         noise - a Warp Ring's recast read out while the Tavnazian Ring
         warms up (Kevin, live client, 2026-09-13). ]]
    it("says nothing about the rungs it walked past when a lower one goes", function()
      local service, env = world()
      ring_in_bag(env)
      table.insert(env.items[0], 1, { id = 28540, slot = 2, status = 0, count = 1 })
      env.ext_by_id = {
        [28540] = {
          type = "Enchanted Equipment",
          charges_remaining = 1,
          next_use_time = env.time - 18000 + 42,
          activation_time = env.time - 18000,
          usable = false,
        },
      }
      service.warp(false)
      assert.are.same({ { 4, 13, 0 } }, env.equips, "the Tavnazian Ring goes")
      assert.is_nil(said(env):find("recast", 1, true), "said: " .. said(env))
      assert.is_nil(said(env):find("You don't have", 1, true), "said: " .. said(env))
    end)

    it("still says why when no rung goes", function()
      local service, env = world()
      env.known_spells = {}
      env.player.vitals.mp = 0
      env.items[0] = { enabled = true, { id = 28540, slot = 2, status = 0, count = 1 } }
      env.ext = {
        type = "Enchanted Equipment",
        charges_remaining = 1,
        next_use_time = env.time - 18000 + 42,
        activation_time = env.time - 18000,
        usable = false,
      }
      service.warp(false)
      assert.is_not_nil(said(env):find("Warp Ring: 42 sec recast.", 1, true), "said: " .. said(env))
    end)

    --[[ A rung that must be equipped skips the travel countdown, its own
         warm-up being the window - but a short warm-up made that window
         three seconds (Kevin, live client, 2026-09-13). The warm-up still
         sets the pace, and the travel delay is its floor. ]]
    describe("a warm-up rung's window", function()
      local function quick_ring(env)
        ring_in_bag(env)
        env.ext.activation_time = env.time - 18000 + 2
      end

      it("never fires sooner than the travel delay after the press", function()
        local service, env = world()
        quick_ring(env)
        service.warp(false)
        env.now = 1
        service.tick()
        env.time = env.time + 2
        env.ext.usable = true
        env.now = 2
        service.tick()
        env.now = 4
        service.tick()
        assert.are.same({ "gs disable ring1" }, env.commands, "warmed, and still held")
        env.now = 5
        service.tick()
        assert.are.same({ "gs disable ring1", 'input /item "Tavnazian Ring" <me>', "gs enable ring1" }, env.commands)
      end)

      it("counts the longer of the two down", function()
        local service, env = world()
        quick_ring(env)
        service.warp(false)
        env.now = 1
        service.tick()
        assert.is_not_nil(
          said(env):find("Tavnazian Ring ready in 4 seconds. /heal to cancel.", 1, true),
          "the hold outlasts a two-second warm-up: " .. said(env)
        )
      end)

      it("leaves a warm-up longer than the delay to set the pace", function()
        local service, env = world()
        ring_in_bag(env)
        service.warp(false)
        env.now = 1
        service.tick()
        assert.is_not_nil(said(env):find("Tavnazian Ring ready in 31 seconds", 1, true), said(env))
      end)

      it("fires the moment it is warm when the delay is off", function()
        local service, env = world()
        env.config.delay = 0
        quick_ring(env)
        service.warp(false)
        env.ext.usable = true
        env.now = 1
        service.tick()
        assert.are.equal('input /item "Tavnazian Ring" <me>', env.commands[2])
      end)

      it("does not give up on a delay longer than the item's own bound", function()
        local service, env = world()
        env.config.delay = 60
        quick_ring(env)
        service.warp(false)
        env.ext.usable = true
        for second = 1, 59 do
          env.time = env.time + 1
          env.now = second
          service.tick()
        end
        assert.is_nil(said(env):find("abandoned", 1, true), "said: " .. said(env))
        assert.are.same({ "gs disable ring1" }, env.commands, "held for the whole minute")
        env.now = 60
        service.tick()
        assert.are.equal('input /item "Tavnazian Ring" <me>', env.commands[2])
      end)

      --[[ The count started a second late - "ready in 4 seconds" for a
           five-second window - because nothing could be said until the
           ring was on and its extdata read (Kevin, live client,
           2026-09-13). The items resource names the equip delay itself,
           so the wait is known the moment the item is picked. ]]
      it("announces the wait at the press when the item names its equip delay", function()
        local service, env = world({ cast_delay = 3 })
        quick_ring(env)
        service.warp(false)
        assert.are.equal("Tavnazian Ring ready in 5 seconds. /heal to cancel.", env.chat[#env.chat])
        env.now = 1
        service.tick()
        env.now = 2
        service.tick()
        local _, announced = said(env):gsub("ready in", "")
        assert.are.equal(1, announced, "announced once, at the press")
        assert.are.equal("3...", env.chat[#env.chat])
      end)

      it("announces the item's own delay at the press when it outlasts the floor", function()
        local service, env = world({ cast_delay = 30 })
        ring_in_bag(env)
        service.warp(false)
        assert.are.equal("Tavnazian Ring ready in 30 seconds. /heal to cancel.", env.chat[#env.chat])
      end)

      it("says the wait again when the ring goes on late", function()
        local service, env = world({ cast_delay = 30 })
        ring_in_bag(env)
        env.equip_lands = false
        service.warp(false)
        local pressed = env.time
        for second = 1, 3 do
          env.time = pressed + second
          env.now = second
          service.tick()
        end
        -- It lands on the fourth second's re-equip, and warms from there.
        env.equip_lands = true
        env.time = pressed + 4
        env.now = 4
        service.tick()
        env.ext.activation_time = pressed + 4 + 30 - 18000
        env.time = pressed + 5
        env.now = 5
        service.tick()
        local _, announced = said(env):gsub("ready in", "")
        assert.are.equal(2, announced, "the press, then the correction: " .. said(env))
        assert.are.equal("Tavnazian Ring ready in 29 seconds. /heal to cancel.", env.chat[#env.chat])
      end)

      it("lets the wall clock lag a poll behind without saying the wait twice", function()
        -- The warm-up is read off the game's whole-second clock and the
        -- polls off the frame clock, so one poll can land before the wall
        -- second ticks over and read a second high.
        local service, env = world()
        ring_in_bag(env)
        service.warp(false)
        env.now = 0
        service.tick()
        env.now = 1
        service.tick()
        env.time = env.time + 2
        env.now = 2
        service.tick()
        local _, announced = said(env):gsub("ready in", "")
        assert.are.equal(1, announced, said(env))
      end)

      it("lets the first reading after the press run a second over in silence", function()
        local service, env = world({ cast_delay = 30 })
        ring_in_bag(env)
        env.ext.activation_time = env.time - 18000 + 30
        service.warp(false)
        env.now = 1
        service.tick()
        local _, announced = said(env):gsub("ready in", "")
        assert.are.equal(1, announced, said(env))
      end)

      it("does not repeat the wait for a ring that goes on in the ordinary time", function()
        --[[ The press-time figure starts counting before the ring is on,
             and the game stamps its warm-up in whole seconds: pressed late
             in one wall-clock second, landed early in the next, and read
             off a clock that has not ticked over, an ordinary equip reads
             a second over the promise before any rounding. ]]
        local service, env = world({ cast_delay = 30 })
        ring_in_bag(env)
        env.equip_lands = false
        local pressed = env.time
        service.warp(false)
        env.equip_lands = true
        env.now = 0.05
        service.tick()
        env.ext.activation_time = pressed + 1 + 30 - 18000
        env.time = pressed + 1
        env.now = 1.05
        service.tick()
        local _, announced = said(env):gsub("ready in", "")
        assert.are.equal(1, announced, said(env))
      end)

      it("leaves a ring already on to its own clock, whatever the resource says", function()
        -- Worn, the warm-up is already under way: the equip delay is the
        -- whole of it, not what is left of it.
        local service, env = world({ cast_delay = 30 })
        quick_ring(env)
        env.items[0][1].status = enchanted.EQUIPPED
        env.ext.activation_time = env.time - 18000 + 3
        service.warp(false)
        assert.is_nil(said(env):find("ready in", 1, true), "nothing promised at the press: " .. said(env))
        service.tick()
        assert.are.equal("Tavnazian Ring ready in 5 seconds. /heal to cancel.", env.chat[#env.chat])
      end)

      it("holds nothing on an alt sent home by `warp all`", function()
        -- The floor is the presser's window to call a trip off, and nobody
        -- pressed anything here - exactly why the alt's spell rung fires
        -- with no countdown either.
        local service, env = world()
        quick_ring(env)
        service.on_ipc(service.ipc_warp_message)
        env.ext.usable = true
        env.now = 1
        service.tick()
        assert.are.equal('input /item "Tavnazian Ring" <me>', env.commands[2])
      end)

      it("holds only a warp - an enchanted item is not a trip", function()
        local service, env = world()
        quick_ring(env)
        service.fire({ type = "enchanteditem", action = "Tavnazian Ring", target = "me" })
        env.ext.usable = true
        env.now = 1
        service.tick()
        assert.are.equal('input /item "Tavnazian Ring" <me>', env.commands[2])
      end)

      --[[ The use goes when the enchantment comes up, as much as a minute
           after the press, and only GearSwap reads an id (Kevin, 2026-11-25):
           it goes under a word that names the mob it was pressed at. ]]
      describe("an enchanted item aimed at a target", function()
        local AIMED_RING = { type = "enchanteditem", action = "Tavnazian Ring", target = "t" }

        -- Pressed at 99, with the ring on and still warming.
        local function pressed_at_99()
          local service, env = world()
          quick_ring(env)
          service.fire(AIMED_RING)
          return service, env
        end

        local function warmed_up(service, env)
          env.ext.usable = true
          env.now = 1
          service.tick()
        end

        it("is used as it was typed while its target stands", function()
          local service, env = pressed_at_99()
          warmed_up(service, env)
          assert.are.equal('input /item "Tavnazian Ring" <t>', env.commands[2])
        end)

        it("is used under another word that names its target once <t> has moved on", function()
          local service, env = pressed_at_99()
          env.target = { id = 5 }
          env.named.p1 = { id = 99 }
          warmed_up(service, env)
          assert.are.equal('input /item "Tavnazian Ring" <p1>', env.commands[2])
        end)

        it("is abandoned, releasing its hold, once no word names its target", function()
          local service, env = pressed_at_99()
          env.target = { id = 5 }
          warmed_up(service, env)
          assert.are.same({ "gs disable ring1", "gs enable ring1" }, env.commands)
          assert.is_not_nil(
            said(env):find("enchanted item abandoned - Tavnazian Ring lost its target", 1, true),
            said(env)
          )
        end)
      end)
    end)

    --[[ The use went the moment the warm-up ended, whatever was busy. Twice in
         one week a Warp Ring's left inside the lock after a spell GearSwap had
         cast in the warm-up: the game answered "Unable to use item." and each
         trip took a second press (Kevin's logs of 2026-12-13 and 12-16). With
         the queue on it waits for the bar to be free (Kevin, 2026-12-18). ]]
    describe("a warmed-up piece's use and the queue", function()
      local ACTION = 0x028
      local USE = 'input /item "Tavnazian Ring" <me>'

      local function act(category, param)
        return { actor_id = 777, category = category, param = param or 0, targets = {} }
      end

      -- A spell from outside the bar that finishes now: 2.7s of lock.
      local function outside_cast(service)
        service.on_chunk(ACTION, "raw", act(8, 24931))
        service.on_chunk(ACTION, "raw", act(4, 1))
      end

      -- The ring pressed at 0 and warm from its first poll, so that its use
      -- is due at 5, the travel delay. `press` is what was pressed.
      local function ring_warming(mode, press)
        local service, env = world()
        env.config.queue = mode or "on"
        ring_in_bag(env)
        if press ~= nil then
          press(service)
        else
          service.warp(false)
        end
        env.now = 1
        service.tick()
        env.ext.usable = true
        return service, env
      end

      -- The same, with a lock running until 6.7 when the use comes due.
      local function due_in_a_lock(mode, press)
        local service, env = ring_warming(mode, press)
        env.now = 4
        outside_cast(service)
        env.now = 5
        service.tick()
        return service, env
      end

      it("goes as the warm-up ends with nothing busy, as ever", function()
        local service, env = ring_warming()
        env.now = 5
        service.tick()
        assert.are.same({ "gs disable ring1", USE, "gs enable ring1" }, env.commands)
      end)

      it("waits out a lock running as the warm-up ends, and goes the frame it clears", function()
        local service, env = due_in_a_lock()
        assert.are.same({ "gs disable ring1" }, env.commands, "due, with 1.7s of the lock left")
        env.now = 6.69
        service.tick()
        assert.are.same({ "gs disable ring1" }, env.commands, "and the piece stays held from GearSwap")
        env.now = 6.71
        service.tick()
        assert.are.same({ "gs disable ring1", USE, "gs enable ring1" }, env.commands)
      end)

      it("waits out a cast still running, and then its lock", function()
        local service, env = ring_warming()
        env.now = 4.5
        service.on_chunk(ACTION, "raw", act(8, 24931))
        env.now = 5
        service.tick()
        env.now = 7
        service.on_chunk(ACTION, "raw", act(4, 1))
        service.tick()
        env.now = 9.69
        service.tick()
        assert.are.same({ "gs disable ring1" }, env.commands)
        env.now = 9.71
        service.tick()
        assert.are.equal(USE, env.commands[2])
      end)

      it("says so in the debug log alone, once", function()
        local service, env = ring_warming("debug")
        env.now = 4
        outside_cast(service)
        local lines = #env.chat
        env.now = 5
        service.tick()
        env.now = 6
        service.tick()
        env.now = 6.71
        service.tick()
        assert.are.equal(lines, #env.chat, "nothing in chat: " .. said(env))
        assert.is_not_nil(logged(env):find("Tavnazian Ring's use waits: lock 1.70s", 1, true), logged(env))
        local _, waits = logged(env):gsub("use waits", "")
        assert.are.equal(1, waits, "not at every poll: " .. logged(env))
        assert.is_not_nil(logged(env):find("Tavnazian Ring's use goes after 1.71s", 1, true), logged(env))
      end)

      it("gives up in words of its own when the bar never frees", function()
        local service, env = due_in_a_lock()
        env.time = env.time + 60
        env.now = 6
        service.tick()
        assert.are.same({ "gs disable ring1", "gs enable ring1" }, env.commands)
        assert.is_not_nil(
          said(env):find("warp abandoned - Tavnazian Ring never found the bar free", 1, true),
          said(env)
        )
      end)

      it("goes, late as it is, where the bar frees on the frame it would be given up", function()
        local service, env = due_in_a_lock()
        env.time = env.time + 60
        env.now = 6.71
        service.tick()
        assert.are.same({ "gs disable ring1", USE, "gs enable ring1" }, env.commands)
        assert.is_nil(said(env):find("abandoned", 1, true), said(env))
      end)

      it("still gives up as taking too long where the use never came due", function()
        local service, env = ring_warming()
        env.ext.usable = false
        env.time = env.time + 60
        env.now = 2
        service.tick()
        assert.is_not_nil(said(env):find("warp abandoned - Tavnazian Ring took too long", 1, true), said(env))
      end)

      --[[ The poll that found the use due can be a second old by the frame
           the queue frees, so the piece is read again on that frame, and on
           no other (from review). ]]
      it("does not use a piece that has come off since it was last read", function()
        local service, env = due_in_a_lock()
        env.items[0][1].status = 0
        env.equip_lands = false
        env.now = 6.71
        service.tick()
        assert.are.same({ "gs disable ring1" }, env.commands, "the bar is free and the ring is not on")
        assert.are.equal(2, #env.equips, "it is put back on instead")
      end)

      -- Answers how many times a bag has been read since.
      local function counting_reads(env)
        local reads, bags = 0, env.items
        env.items = setmetatable({}, {
          __index = function(_, bag)
            reads = reads + 1
            return bags[bag]
          end,
        })
        return function()
          return reads
        end
      end

      it("reads the bag no more often for waiting", function()
        local service, env = due_in_a_lock()
        local reads = counting_reads(env)
        for _, frame in ipairs({ 5.1, 5.5, 5.9 }) do
          env.now = frame
          service.tick()
        end
        assert.are.equal(0, reads(), "between polls, with the bar still busy")
      end)

      it("reads the bag for the bar freeing on that frame alone", function()
        local service, env = ring_warming()
        env.now = 1.5
        outside_cast(service)
        for _, second in ipairs({ 2, 3, 4 }) do
          env.now = second
          service.tick()
        end
        local reads = counting_reads(env)
        env.now = 4.21
        service.tick()
        local as_it_freed = reads()
        assert.is_true(as_it_freed > 0, "the frame the lock clears")
        for _, frame in ipairs({ 4.3, 4.6, 4.9 }) do
          env.now = frame
          service.tick()
        end
        assert.are.equal(as_it_freed, reads(), "and on none after it, until the poll's own second")
      end)

      it("goes ahead of a press the queue holds, which waits out the ring's lock behind it", function()
        local service, env = due_in_a_lock()
        service.fire({ type = "ma", action = "Cure", target = "me" })
        env.now = 6.71
        service.tick()
        assert.are.same({ "gs disable ring1", USE, "gs enable ring1" }, env.commands, "the ring's use alone")
        service.on_outgoing(0x037, "item use")
        local start = act(9, 24931)
        start.targets = { { actions = { { param = 26123 } } } }
        service.on_chunk(ACTION, "raw", start)
        service.on_chunk(ACTION, "raw", act(5, 26123))
        env.now = 9.4
        service.tick()
        assert.are.equal(3, #env.commands, "held through the lock a piece of gear's use leaves")
        env.now = 9.42
        service.tick()
        assert.are.equal('input /ma "Cure" <me>', env.commands[4])
      end)

      --[[ The poll runs once a second, so a lock can clear before any poll has
           found the use due. Left to the next poll, the queue's release went
           first and the ring waited behind that press's cast and lock (from
           review): a pending piece is polled on the frame the queue frees. ]]
      it("goes ahead of a held press where the lock clears before a poll has found it due", function()
        local service, env = ring_warming()
        env.now = 2.5
        outside_cast(service)
        env.now = 4.5
        service.tick()
        service.fire({ type = "ma", action = "Cure", target = "me" })
        env.now = 5.1
        service.tick()
        assert.are.same({ "gs disable ring1" }, env.commands, "warm, the delay over, and the lock still running")
        env.now = 5.21
        service.tick()
        assert.are.same({ "gs disable ring1", USE, "gs enable ring1" }, env.commands)
      end)

      it("reads the piece afresh where the bar frees between two polls", function()
        local service, env = ring_warming()
        env.now = 3
        outside_cast(service)
        env.now = 5
        service.tick()
        env.items[0][1].status = 0
        env.equip_lands = false
        env.now = 5.71
        service.tick()
        assert.are.same({ "gs disable ring1" }, env.commands, "found due at 5, and off by the frame the lock clears")
        assert.are.equal(2, #env.equips, "it is put back on instead")
      end)

      --[[ The queue ends some waits in its own step, which runs later in the
           frame than the use is judged: a send its target's death left
           unanswered still read as busy here, and the queue's release went
           first (from review). ]]
      it("goes ahead of a held press where the bar frees at a target's death", function()
        -- A raw outgoing 0x01A for a weaponskill at a mob, its id at 0x04, and
        -- a raw 0x029 saying that mob fell: its id at 0x08, message 6 at 0x18.
        local mob = string.char(0x41, 0x66, 0x03, 0x01)
        local weaponskill = string.rep("\0", 4)
          .. mob
          .. string.rep("\0", 2)
          .. string.char(7, 0)
          .. string.rep("\0", 16)
        local fell = string.rep("\0", 4)
          .. string.char(0x78, 0x03, 0, 0)
          .. mob
          .. string.rep("\0", 12)
          .. string.char(6, 0, 0, 0)
        local service, env = ring_warming()
        env.now = 4.5
        service.on_outgoing(0x01A, weaponskill)
        service.fire({ type = "ma", action = "Cure", target = "me" })
        env.now = 5
        service.tick()
        assert.are.same({ "gs disable ring1" }, env.commands, "due, with the weaponskill unanswered")
        service.on_chunk(0x029, fell, nil)
        env.now = 5.3
        service.tick()
        assert.are.same({ "gs disable ring1", USE, "gs enable ring1" }, env.commands)
      end)

      it("leaves the queue its line for a send nothing answered, the use going as that wait ends", function()
        local service, env = ring_warming("debug")
        env.now = 4.9
        service.on_outgoing(0x01A, string.rep("\0", 10) .. string.char(9, 0) .. string.rep("\0", 16))
        env.now = 5
        service.tick()
        env.now = 6.91
        service.tick()
        local log = logged(env)
        local unanswered = log:find("no answer to the last send", 1, true)
        local goes = log:find("Tavnazian Ring's use goes after", 1, true)
        assert.is_not_nil(unanswered, log)
        assert.is_not_nil(goes, log)
        assert.is_true(unanswered < goes, log)
      end)

      it("keeps the poll's own clock through a poll made as the queue frees", function()
        local service, env = ring_warming()
        env.now = 1.5
        outside_cast(service)
        for _, second in ipairs({ 2, 3, 4 }) do
          env.now = second
          service.tick()
        end
        env.now = 4.21
        service.tick()
        assert.are.same({ "gs disable ring1" }, env.commands, "the lock is over, the travel delay is not")
        env.now = 5
        service.tick()
        assert.are.equal(USE, env.commands[2], "at the delay's end, as with nothing cast")
      end)

      it("waits out a send nothing has answered yet", function()
        local service, env = ring_warming("debug")
        env.now = 4.9
        -- A raw outgoing 0x01A for a job ability: its category at 0x0A.
        service.on_outgoing(0x01A, string.rep("\0", 10) .. string.char(9, 0) .. string.rep("\0", 16))
        env.now = 5
        service.tick()
        env.now = 6.89
        service.tick()
        assert.are.same({ "gs disable ring1" }, env.commands)
        assert.is_not_nil(logged(env):find("Tavnazian Ring's use waits: unanswered", 1, true), logged(env))
        env.now = 6.91
        service.tick()
        assert.are.equal(USE, env.commands[2])
      end)

      it("gives up as taking too long where the piece had come off again", function()
        local service, env = due_in_a_lock()
        env.items[0][1].status = 0
        env.equip_lands = false
        env.now = 6
        service.tick()
        env.time = env.time + 60
        env.now = 6.5
        service.tick()
        assert.is_not_nil(said(env):find("warp abandoned - Tavnazian Ring took too long", 1, true), said(env))
      end)

      it("is the bar's own send: nothing stands aside for its packet", function()
        local service, env = ring_warming("debug")
        env.now = 5
        service.tick()
        service.on_outgoing(0x037, "item use")
        assert.is_not_nil(logged(env):find("out item", 1, true), logged(env))
        assert.is_nil(logged(env):find("standing aside", 1, true), logged(env))
      end)

      it("broadcasts `warp all` with the use, not while it waits", function()
        local service, env = due_in_a_lock(nil, function(service)
          service.warp(true)
        end)
        assert.are.same({}, env.ipc)
        env.now = 6.71
        service.tick()
        assert.are.same({ service.ipc_warp_message }, env.ipc)
      end)

      it("holds an enchanted item's use the same way, and gives it up under its own name", function()
        local service, env = due_in_a_lock(nil, function(service)
          service.fire({ type = "enchanteditem", action = "Tavnazian Ring", target = "me" })
        end)
        assert.are.same({ "gs disable ring1" }, env.commands)
        env.time = env.time + 60
        env.now = 6
        service.tick()
        assert.is_not_nil(
          said(env):find("enchanted item abandoned - Tavnazian Ring never found the bar free", 1, true),
          said(env)
        )
      end)

      it("goes as the warm-up ends whatever is busy, with the queue off", function()
        local _, env = due_in_a_lock("off")
        assert.are.equal(USE, env.commands[2])
      end)
    end)

    it("abandons a wait under suppression and releases the hold", function()
      local service, env = world()
      ring_in_bag(env)
      service.warp(false)
      env.suppressed = true
      env.now = 1
      service.tick()
      assert.are.equal("gs enable ring1", env.commands[#env.commands])
      assert.is_not_nil(said(env):find("warp abandoned"), "said: " .. said(env))
    end)

    it("refuses to arm while a config mode is open", function()
      local service, env = world()
      service.set_edit_mode("crossbar", true)
      service.warp(false)
      assert.is_not_nil(said(env):find("not while edit mode is open"), "said: " .. said(env))
      assert.is_false(service.travel.armed())
      service.set_edit_mode("crossbar", false)
      env.layout = true
      service.warp(false)
      assert.is_not_nil(said(env):find("not while //hud layout is open"), "said: " .. said(env))
    end)

    it("calls a countdown off when a config mode opens under it", function()
      local service, env = world()
      service.warp(false)
      service.set_edit_mode("hotbar", true)
      service.tick()
      assert.is_false(service.travel.armed())
      env.now = 6
      service.tick()
      assert.are.same({}, env.commands)
    end)

    it("counts the settings window as a config mode, by its own name", function()
      local service, env = world()
      assert.is_nil(service.mode())
      env.settings_open = true
      assert.are.equal("//hud config", service.mode())
      service.warp(false)
      assert.is_not_nil(said(env):find("not while //hud config is open"), "said: " .. said(env))
      assert.is_false(service.travel.armed())
      env.layout = true
      assert.are.equal("//hud layout", service.mode(), "layout mode is asked first: entering it closes the window")
    end)

    it("calls a countdown off when the settings window opens under it", function()
      local service, env = world()
      service.warp(false)
      assert.is_true(service.travel.armed())
      env.settings_open = true
      service.tick()
      assert.is_false(service.travel.armed())
    end)

    it("says whether the settings window is open, for a bar deciding whether its binder may be", function()
      local service, env = world()
      assert.is_false(service.settings_open())
      env.settings_open = true
      assert.is_true(service.settings_open())
      local unwired = require("lib/actionbar/service")({})
      assert.is_false(unwired.settings_open(), "a service nobody told about the window has none open")
    end)

    it("does not dress the bars for the settings window", function()
      local service, env = world()
      env.settings_open = true
      assert.is_nil(service.edit_owner(), "a bar asks this to know whether a binder is up")
    end)
  end)

  describe("the transitions that end a trip", function()
    it("drops a countdown and a warm-up on a job change, saying so", function()
      local service, env = world()
      ring_in_bag(env)
      service.warp(false)
      service.on_job_change()
      assert.are.equal("gs enable ring1", env.commands[#env.commands])
      assert.is_not_nil(said(env):find("warp cancelled"), "said: " .. said(env))
    end)

    it("lets resting call a warm-up off", function()
      local service, env = world()
      ring_in_bag(env)
      service.warp(false)
      service.on_status(7)
      assert.are.equal("gs enable ring1", env.commands[#env.commands])
    end)

    it("sheathes on a job change, the way a bar's own bindings do", function()
      local service = world()
      service.builtin("draw")
      assert.are.equal("drawn", service.weapon_state())
      service.on_job_change()
      assert.are.equal("sheathed", service.weapon_state())
    end)

    it("drops a countdown only under suppression", function()
      local service, env = world()
      service.warp(false)
      assert.is_true(service.travel.armed())
      service.bar_hidden()
      assert.is_true(service.travel.armed(), "a user hide is not a change of mind about a warp")
      env.suppressed = true
      service.bar_hidden()
      assert.is_false(service.travel.armed(), "a cutscene is the moment gone")
      assert.is_not_nil(said(env):find("cancelled", 1, true))
    end)

    it("names the bar whose binder is open", function()
      local service = world()
      assert.is_nil(service.edit_owner())
      service.set_edit_mode("hotbar", true)
      assert.are.equal("hotbar", service.edit_owner())
      service.set_edit_mode("hotbar", false)
      assert.is_nil(service.edit_owner())
    end)

    it("drops everything on logout and names the warp it let go", function()
      local service, env = world()
      ring_in_bag(env)
      service.warp(false)
      service.on_logout()
      assert.are.equal("gs enable ring1", env.commands[#env.commands])
      assert.is_not_nil(said(env):find("warp dropped"), "said: " .. said(env))
      assert.are.equal("sheathed", service.weapon_state())
    end)

    it("ends a trip on the zone-out chunk and on a death", function()
      local service = world()
      service.warp(false)
      service.on_chunk(0x0B, "")
      assert.is_false(service.travel.armed())
      service.warp(false)
      service.on_status(2)
      assert.is_false(service.travel.armed())
    end)
  end)

  describe("the bars as each other's drop targets", function()
    local function bar_hooks(log, name, rect)
      return {
        slot_at = function(x, y)
          log[#log + 1] = name .. " asked"
          return x == 10 and y == 20 and rect or nil
        end,
        bindings = function()
          return name .. " model"
        end,
        repaint = function()
          log[#log + 1] = name .. " repainted"
        end,
      }
    end

    it("answers the OTHER bar's slot under a point, never the asker's own", function()
      local service = world()
      local log = {}
      local rect = { set = 3, side = "row", slot = 7, x = 0, y = 0, width = 40, height = 40 }
      service.register_bar("crossbar", bar_hooks(log, "crossbar", { set = 1, side = "left", slot = 1 }))
      service.register_bar("hotbar", bar_hooks(log, "hotbar", rect))
      local target = service.drop_target_at("crossbar", 10, 20)
      assert.are.equal("hotbar", target.bar)
      assert.are.equal(3, target.set)
      assert.are.equal("row", target.side)
      assert.are.equal(7, target.slot)
      assert.are.equal(rect, target.rect)
      assert.are.equal("hotbar model", target.bindings)
      assert.are.same({ "hotbar asked" }, log, "the asker's own slots are its binder's to hit-test")
      target.repaint()
      assert.are.equal("hotbar repainted", log[#log])
    end)

    it("answers nothing where no other bar has a slot", function()
      local service = world()
      local log = {}
      assert.is_nil(service.drop_target_at("crossbar", 10, 20), "with no bar registered at all")
      service.register_bar("crossbar", bar_hooks(log, "crossbar", { set = 1, side = "left", slot = 1 }))
      service.register_bar("hotbar", bar_hooks(log, "hotbar", { set = 3, side = "row", slot = 7 }))
      assert.is_nil(service.drop_target_at("crossbar", 11, 20))
    end)

    it("replaces a bar registered twice rather than asking it twice", function()
      local service = world()
      local log = {}
      service.register_bar("hotbar", bar_hooks(log, "hotbar", nil))
      service.register_bar("hotbar", bar_hooks(log, "hotbar", { set = 3, side = "row", slot = 7 }))
      assert.is_not_nil(service.drop_target_at("crossbar", 10, 20))
      assert.are.same({ "hotbar asked" }, log)
    end)

    it("names the bar a point falls on, the asker's own as much as another", function()
      -- A drop that lands on a bar but on no slot of it is a miss, and
      -- whose bar it was makes no difference to that.
      local service = world()
      assert.is_nil(service.bar_at(10, 20), "with no bar registered at all")
      for _, name in ipairs({ "crossbar", "hotbar" }) do
        local hooks = bar_hooks({}, name)
        hooks.covers = function(x)
          return name == "hotbar" and x == 10
        end
        service.register_bar(name, hooks)
      end
      assert.are.equal("hotbar", service.bar_at(10, 20))
      assert.is_nil(service.bar_at(11, 20))
    end)

    it("repaints every other bar when a binder opens or closes", function()
      -- The others dress as drop targets for as long as it is open, and
      -- nothing else tells them it has.
      local service = world()
      local log = {}
      service.register_bar("crossbar", bar_hooks(log, "crossbar"))
      service.register_bar("hotbar", bar_hooks(log, "hotbar"))
      service.set_edit_mode("crossbar", true)
      assert.are.same({ "hotbar repainted" }, log, "the owner repaints itself")
      service.set_edit_mode("crossbar", false)
      assert.are.same({ "hotbar repainted", "hotbar repainted" }, log)
    end)
  end)

  describe("one edit mode over every bar", function()
    -- A bar as the service sees it for this: a binder it can open or close,
    -- and the window that binder has on screen.
    local function editable(log, name, opts)
      opts = opts or {}
      return {
        slot_at = function() end,
        bindings = function() end,
        repaint = function() end,
        open_edit = function()
          log[#log + 1] = name .. " asked to open"
          return opts.opens ~= false
        end,
        close_edit = function()
          log[#log + 1] = name .. " closed"
        end,
        window = function()
          return opts.window
        end,
      }
    end

    it("opens every OTHER bar's binder beside the asker's and names the ones that came up", function()
      local service = world()
      local log = {}
      service.register_bar("crossbar", editable(log, "crossbar"))
      service.register_bar("hotbar", editable(log, "hotbar"))
      service.register_bar("third", editable(log, "third", { opens = false }))
      assert.are.same({ "hotbar" }, service.open_edit_with("crossbar"))
      assert.are.same({ "hotbar asked to open", "third asked to open" }, log, "the asker opens its own")
    end)

    it("closes every bar's binder, the asker's included", function()
      local service = world()
      local log = {}
      service.register_bar("crossbar", editable(log, "crossbar"))
      service.register_bar("hotbar", editable(log, "hotbar"))
      service.close_edit_all()
      assert.are.same({ "crossbar closed", "hotbar closed" }, log)
    end)

    it("names the OTHER bar whose window is over a point", function()
      -- Two binders each hit-test their own window and nobody else's, so a
      -- click on one bar's window would be the other's click on the slot
      -- beneath it.
      local service = world()
      local window = { x = 500, y = 240, width = 920, height = 600 }
      service.register_bar("crossbar", editable({}, "crossbar", { window = window }))
      service.register_bar("hotbar", editable({}, "hotbar"))
      assert.are.equal("crossbar", service.window_at("hotbar", 900, 516))
      assert.is_nil(service.window_at("hotbar", 499, 516), "clear of it")
      assert.is_nil(service.window_at("hotbar", 1420, 516), "the far edge is outside")
      assert.is_nil(service.window_at("crossbar", 900, 516), "its own window is its binder's to hit-test")
    end)

    describe("where two bars' slots overlap", function()
      -- One point, a slot of each bar on it. The bar registered LATER is
      -- the one built later and so drawn on top, and what is on top is
      -- what the player is pointing at - core's own rule for anchors.
      local function overlapping(names)
        local service = world()
        local asked = {}
        for _, name in ipairs(names) do
          local hooks = editable({}, name)
          hooks.slot_at = function(x, y)
            asked[#asked + 1] = name
            return x == 10 and y == 20 and { set = 1, side = name, slot = 1 } or nil
          end
          service.register_bar(name, hooks)
        end
        return service, asked
      end

      it("names the bar drawn over the asker's slot, and none for the bar on top", function()
        local service = overlapping({ "crossbar", "hotbar" })
        assert.are.equal("hotbar", service.slot_above("crossbar", 10, 20))
        assert.is_nil(service.slot_above("hotbar", 10, 20), "nothing is drawn over the last bar")
        assert.is_nil(service.slot_above("crossbar", 11, 20), "nor over a point the other has no slot on")
      end)

      it("counts only bars in edit mode when asked to", function()
        -- A press is only worth yielding to a binder that can take it.
        local service = overlapping({ "crossbar", "hotbar" })
        assert.is_nil(service.slot_above("crossbar", 10, 20, true))
        service.set_edit_mode("hotbar", true)
        assert.are.equal("hotbar", service.slot_above("crossbar", 10, 20, true))
      end)

      it("answers a drop with the topmost of the other bars", function()
        local service, asked = overlapping({ "crossbar", "hotbar", "third" })
        assert.are.equal("third", service.drop_target_at("crossbar", 10, 20).bar)
        assert.are.same({ "third" }, asked)
        assert.are.equal("hotbar", service.drop_target_at("third", 10, 20).bar)
      end)
    end)

    it("stands every OTHER bar's binder down when one opens its window", function()
      -- One window, by construction rather than by every path to a second
      -- one happening to be closed.
      local service = world()
      local log = {}
      for _, name in ipairs({ "crossbar", "hotbar", "third" }) do
        local hooks = editable(log, name)
        hooks.stand_down = function()
          log[#log + 1] = name .. " stood down"
        end
        service.register_bar(name, hooks)
      end
      service.window_opened("hotbar")
      assert.are.same({ "crossbar stood down", "third stood down" }, log)
    end)

    it("takes a bar that registered none of this as a bar with nothing to open", function()
      local service = world()
      service.register_bar("crossbar", { slot_at = function() end, repaint = function() end })
      assert.are.same({}, service.open_edit_with("hotbar"))
      assert.has_no.errors(service.close_edit_all)
      assert.is_nil(service.window_at("hotbar", 900, 516))
      assert.has_no.errors(function()
        service.window_opened("hotbar")
      end)
    end)
  end)

  describe("the rest of its surface", function()
    it("sheathes in game on the sword's click, one way", function()
      local service, env = world()
      service.sheathe()
      assert.are.same({ "input /attack off" }, env.commands)
      assert.are.equal("sheathed", service.weapon_state())
    end)

    it("draws on the sword's click, one way and sending nothing", function()
      -- Mounted would make the draw toggle dismount; this reads no state.
      local service, env = world()
      env.player.buffs = { 252 }
      service.draw()
      assert.are.same({}, env.commands)
      assert.are.equal("drawn", service.weapon_state())
    end)

    it("releases a held slot silently on unload", function()
      local service, env = world()
      ring_in_bag(env)
      service.warp(false)
      local lines = #env.chat
      service.on_unload()
      assert.are.equal("gs enable ring1", env.commands[#env.commands])
      assert.are.equal(lines, #env.chat)
    end)

    it("finds no resource for a name only an unlearnable entry carries", function()
      local service = world()
      assert.is_nil(service.find_resource("spells", "Graviga"))
      assert.are.equal(273, service.find_resource("spells", "Sleepga").id)
    end)

    it("still finds Dispelga, which Windower marks unlearnable", function()
      assert.are.equal(360, world().find_resource("spells", "Dispelga").id)
    end)

    it("takes the lower id where two learnable entries share a name", function()
      -- The proof needs pairs to reach a higher id last for at least one
      -- name, or last-write-wins would pass it by luck.
      local last = {}
      for id, entry in pairs(resources().spells) do
        if entry.en == "Twin A" or entry.en == "Twin B" then
          last[entry.en] = id
        end
      end
      assert.is_true(last["Twin A"] == 900 or last["Twin B"] == 901, "the fixture can tell the rule from luck")
      local service = world()
      assert.are.equal(500, service.find_resource("spells", "Twin A").id)
      assert.are.equal(501, service.find_resource("spells", "Twin B").id)
    end)

    it("names the tuning core seeds from the modules that own it", function()
      local service = world()
      local defaults = service.config_defaults()
      assert.are.equal(5, defaults.delay)
      assert.is_nil(defaults.retry, "the cast retry is gone")
      assert.is_nil(defaults.wsgate, "the weaponskill gate's range is unseeded, so the shipped one can move")
    end)
  end)

  describe("the action queue", function()
    local ACTION, ZONE_OUT, MESSAGE = 0x028, 0x0B, 0x029
    local CURE = { type = "ma", action = "Cure", target = "me" }
    local CURE_COMMAND = 'input /ma "Cure" <me>'

    local function queued(mode)
      local service, env = world()
      env.config.queue = mode or "on"
      return service, env
    end

    local function act(category, param)
      return { actor_id = 777, category = category, param = param or 0, targets = {} }
    end

    local function start_cast(service)
      service.on_chunk(ACTION, "raw", act(8, 24931))
    end

    -- A cast's finish, with the start the game always sends ahead of one.
    local function finish_cast(service)
      start_cast(service)
      service.on_chunk(ACTION, "raw", act(4, 1))
    end

    -- Past what a spell locks for.
    local function past_the_lock(service, env)
      env.now = env.now + 3.01
      service.tick()
    end

    it("waits on a spell's finish for its cast time out of the spells resource, and 2 beats, then its lock", function()
      local service, env = queued()
      local start = act(8, 24931)
      start.targets = { { actions = { { param = 1 } } } }
      env.res.spells[1].cast_time = 2
      service.on_chunk(ACTION, "raw", start)
      env.now = env.now + 5.49
      service.tick()
      assert.is_true(service.queue.busy())
      env.now = env.now + 0.02
      service.tick()
      assert.is_false(service.queue.busy())
    end)

    it("waits on an item's finish for its cast time out of the items resource, then its lock", function()
      local service, env = queued()
      local start = act(9, 24931)
      start.targets = { { actions = { { param = 4181 } } } }
      env.res.items[4181].cast_time = 2
      service.on_chunk(ACTION, "raw", start)
      env.now = env.now + 3.99
      service.tick()
      assert.is_true(service.queue.busy())
      env.now = env.now + 0.02
      service.tick()
      assert.is_false(service.queue.busy())
    end)

    it("locks as after a spell once an item the items resource gives slots is used", function()
      local service, env = queued()
      service.on_chunk(ACTION, "raw", act(5, 26123))
      env.now = env.now + 2.69
      service.tick()
      assert.is_true(service.queue.busy())
      env.now = env.now + 0.02
      service.tick()
      assert.is_false(service.queue.busy())
    end)

    it("locks for the item's second once an item with no slots there is used", function()
      local service, env = queued()
      service.on_chunk(ACTION, "raw", act(5, 4181))
      env.now = env.now + 0.99
      service.tick()
      assert.is_true(service.queue.busy())
      env.now = env.now + 0.02
      service.tick()
      assert.is_false(service.queue.busy())
    end)

    describe("a weaponskill's target", function()
      local MOB = 17000001
      -- A raw outgoing 0x01A for a weaponskill at MOB, its id at 0x04.
      local WEAPONSKILL_AT_MOB = string.rep("\0", 4)
        .. string.char(0x41, 0x66, 0x03, 0x01)
        .. string.rep("\0", 2)
        .. string.char(7, 0)
        .. string.rep("\0", 16)

      -- The client shows a mob dead before the packets of the blow that killed
      -- it (Kevin, 2026-11-16), so its table says nothing here.
      it("lives however the client's mob table shows it, until the game says it fell", function()
        for _, shown in ipairs({ { hpp = 0, status = 1 }, { hpp = 3, status = 2 }, { hpp = 3, status = 3 } }) do
          local service, env = queued()
          env.mobs = { [MOB] = shown }
          service.on_outgoing(0x01A, WEAPONSKILL_AT_MOB)
          service.tick()
          assert.is_true(service.queue.busy(), "status " .. shown.status)
        end
      end)

      it("is dead once the action message says it fell, whatever the client's mob shows", function()
        local service, env = queued()
        env.mobs = { [MOB] = { id = MOB, hpp = 40, status = 1 } }
        service.on_outgoing(0x01A, WEAPONSKILL_AT_MOB)
        service.tick()
        assert.is_true(service.queue.busy())
        -- A raw 0x029: someone at 0x04, MOB at 0x08, message 6 at 0x18.
        local fell = string.rep("\0", 4)
          .. string.char(0x78, 0x03, 0, 0)
          .. string.char(0x41, 0x66, 0x03, 0x01)
          .. string.rep("\0", 12)
          .. string.char(6, 0, 0, 0)
        service.on_chunk(MESSAGE, fell, nil)
        service.tick()
        assert.is_false(service.queue.busy())
      end)
    end)

    --[[ The weaponskill range gate (lib/actionbar/wsgate): a melee weaponskill
         fired at a target further off than core.lua's `wsgate` is not sent,
         and chat says so once for that target (Kevin, 2026-12-28). ]]
    describe("a weaponskill at a target out of range", function()
      local BLADE = { type = "ws", action = "Savage Blade", target = "t" }
      local BLADE_COMMAND = 'input /ws "Savage Blade" <t>'
      local MOB = 17000001

      -- A service whose target is MOB, `yalms` off by the client's mob table,
      -- which gives the square of a distance.
      local function facing(yalms)
        local service, env = queued()
        env.target = { id = MOB }
        env.mobs = { [MOB] = { id = MOB, name = "Biune Umbril", distance = yalms * yalms } }
        return service, env
      end

      it("is not sent, and chat says why", function()
        local service, env = facing(12)
        service.fire(BLADE, {})
        assert.are.same({}, env.commands)
        assert.are.same({ "Savage Blade cancelled - Biune Umbril is 12.00 yalms away (wsgate 10)" }, env.chat)
      end)

      it("says so once however the slot is mashed", function()
        local service, env = facing(12)
        for _ = 1, 4 do
          service.fire(BLADE, {})
        end
        assert.are.same({}, env.commands)
        assert.are.equal(1, #env.chat)
      end)

      it("is sent inside the range, and nothing is said", function()
        local service, env = facing(9)
        service.fire(BLADE, {})
        assert.are.same({ BLADE_COMMAND }, env.commands)
        assert.are.same({}, env.chat)
      end)

      it("is measured by the range in core's config", function()
        local service, env = facing(12)
        env.config.wsgate = 15
        service.fire(BLADE, {})
        assert.are.same({ BLADE_COMMAND }, env.commands)
      end)

      it("is sent whatever the distance with the gate at zero", function()
        local service, env = facing(40)
        env.config.wsgate = 0
        service.fire(BLADE, {})
        assert.are.same({ BLADE_COMMAND }, env.commands)
      end)

      it("is sent where the resources give the weaponskill more than melee's range", function()
        local service, env = facing(18)
        service.fire({ type = "ws", action = "Leaden Salute", target = "t" }, {})
        assert.are.same({ 'input /ws "Leaden Salute" <t>' }, env.commands)
      end)

      it("names its range for core's tuning", function()
        local service, env = queued()
        assert.are.equal(10, service.wsgate.range())
        env.config.wsgate = 7
        assert.are.equal(7, service.wsgate.range())
      end)

      -- The binder's default row binds no target, and the game aims such a
      -- weaponskill at <t> (Kevin, 2026-12-30: "Measure <t>").
      it("is measured against <t> where it is bound with no target", function()
        local service, env = facing(12)
        service.fire({ type = "ws", action = "Savage Blade" }, {})
        assert.are.same({}, env.commands)
        assert.are.same({ "Savage Blade cancelled - Biune Umbril is 12.00 yalms away (wsgate 10)" }, env.chat)
      end)

      it("is sent with no target bound and <t> inside the range", function()
        local service, env = facing(9)
        service.fire({ type = "ws", action = "Savage Blade" }, {})
        assert.are.same({ 'input /ws "Savage Blade"' }, env.commands)
      end)

      -- Starlight, Moonlight, Dagan and Myrkr: a melee one's range in the
      -- resources, and nobody to be near.
      it("is sent whatever the distance where the resources aim it at yourself alone", function()
        local service, env = facing(40)
        env.res.weapon_skills[187] = { id = 187, en = "Myrkr", skill = 12, range = 2, targets = 1 }
        service.fire({ type = "ws", action = "Myrkr", target = "t" }, {})
        assert.are.same({ 'input /ws "Myrkr" <t>' }, env.commands)
        assert.are.same({}, env.chat)
      end)

      --[[ A mash kept up while the mob comes nearer would fire the moment it
           was inside the range, still out of reach (Kevin, 2026-12-30: "Until
           a hit or a pause"). ]]
      describe("mashed on after the gate has cancelled it", function()
        -- A service that has just cancelled a tap at MOB, now six yalms off.
        local function cancelled()
          local service, env = facing(12)
          service.fire(BLADE, {})
          env.mobs[MOB].distance = 6 * 6
          return service, env
        end

        it("stays cancelled though the mob has come inside the range", function()
          local service, env = cancelled()
          env.now = env.now + 0.2
          service.fire(BLADE, {})
          assert.are.same({}, env.commands)
          assert.are.equal(1, #env.chat)
        end)

        it("is sent once the taps have stopped for half a second, by the frame clock", function()
          local service, env = cancelled()
          env.now = env.now + 0.5
          service.fire(BLADE, {})
          assert.are.same({ BLADE_COMMAND }, env.commands)
        end)

        it("is sent once a melee round of yours has landed on that mob", function()
          local service, env = cancelled()
          service.on_chunk(0x028, "raw", { actor_id = 777, category = 1, targets = { { id = MOB } } })
          env.now = env.now + 0.2
          service.fire(BLADE, {})
          assert.are.same({ BLADE_COMMAND }, env.commands)
        end)

        it("is not sent for a round of someone else's at that mob", function()
          local service, env = cancelled()
          service.on_chunk(0x028, "raw", { actor_id = 888, category = 1, targets = { { id = MOB } } })
          env.now = env.now + 0.2
          service.fire(BLADE, {})
          assert.are.same({}, env.commands)
        end)
      end)

      -- For the debug log: how far off a weaponskill's target is as it leaves
      -- (Kevin, 2026-12-30: "Yes, log distances").
      it("gives the queue the gate's distance for a weaponskill that leaves", function()
        local service, env = facing(4.5)
        env.config.queue = "debug"
        service.on_outgoing(
          0x01A,
          string.rep("\0", 4)
            .. string.char(0x41, 0x66, 0x03, 0x01)
            .. string.rep("\0", 2)
            .. string.char(7, 0)
            .. string.rep("\0", 16)
        )
        assert.is_not_nil(logged(env):find("weaponskill at 17000001, 4.50 yalms off", 1, true), logged(env))
      end)
    end)

    describe("a weaponskill under a status", function()
      local CHAR_UPDATE = 0x063
      local BLADE = { type = "ws", action = "Savage Blade", target = "t" }
      local BLADE_COMMAND = 'input /ws "Savage Blade" <t>'

      -- The entry point's one parse of a 0x063 of the ninth order, with one
      -- buff on you.
      local function parsed_buffs(id)
        local parsed = { Order = 9, ["Buffs 1"] = id }
        for slot = 2, 32 do
          parsed["Buffs " .. slot] = 255
        end
        return parsed
      end

      it("is judged by the buffs the character update lists, off its one parse", function()
        local service = queued()
        service.on_chunk(CHAR_UPDATE, "raw", parsed_buffs(10))
        assert.is_true(service.queue.press(BLADE, BLADE_COMMAND))
      end)

      it("goes while that update lists nothing that stops one", function()
        local service = queued()
        service.on_chunk(CHAR_UPDATE, "raw", parsed_buffs(33))
        assert.is_false(service.queue.press(BLADE, BLADE_COMMAND))
      end)

      it("is judged by the client's list where the update did not parse", function()
        local service, env = queued()
        env.player.buffs = { 10 }
        service.on_chunk(CHAR_UPDATE, "raw", nil)
        assert.is_true(service.queue.press(BLADE, BLADE_COMMAND))
      end)
    end)

    it("hears the system message that refuses a Trust cast, and stops waiting on that cast", function()
      local service, env = queued("debug")
      -- A raw 0x01A: a spell, category 3 at 0x0A, with its id, 900, at 0x0C.
      service.on_outgoing(0x01A, string.rep("\0", 10) .. string.char(3, 0, 132, 3) .. string.rep("\0", 14))
      assert.is_true(service.queue.busy())
      -- A raw 0x053: message 298 at 0x0C.
      service.on_chunk(0x053, string.rep("\0", 12) .. string.char(42, 1, 0, 0), nil)
      assert.is_false(service.queue.busy())
      assert.truthy(logged(env):find("refused, system message 298", 1, true))
    end)

    it("names its mode among the tuning core seeds, shipping on", function()
      local service = world()
      assert.are.equal("on", service.config_defaults().queue)
    end)

    it("stays off with no packets coming, so a cursor slot goes as bound", function()
      local service, env = world({ no_packets = true })
      env.config.queue = "on"
      assert.are.equal("off", service.queue.mode())
      service.fire({ type = "ma", action = "Cure", target = "stpc" }, {})
      assert.are.same({ 'input /ma "Cure" <stpc>' }, env.commands)
    end)

    it("reads its mode off the config core keeps", function()
      local service, env = world()
      assert.are.equal("off", service.queue.mode())
      env.config.queue = "debug"
      assert.are.equal("debug", service.queue.mode())
    end)

    for _, named in ipairs({
      { category = 3, id = 1, name = "Cure", kind = "spell" },
      { category = 7, id = 42, name = "Savage Blade", kind = "weaponskill" },
      { category = 9, id = 605, name = "Provoke", kind = "ability" },
    }) do
      it("names a " .. named.kind .. " going out in its debug line", function()
        local service, env = queued("debug")
        local param = string.char(named.id % 256, math.floor(named.id / 256))
        service.on_outgoing(
          0x01A,
          string.rep("\0", 10) .. string.char(named.category, 0) .. param .. string.rep("\0", 14)
        )
        assert.is_not_nil(logged(env):find("out " .. named.kind .. " " .. named.name, 1, true))
      end)
    end

    it("hands its debug lines to the log and never to chat", function()
      local service, env = queued("debug")
      start_cast(service)
      assert.is_not_nil(logged(env):find("start spell", 1, true))
      assert.are.equal("", said(env))
    end)

    it("has the queue say each change of status in its debug log", function()
      local service, env = queued("debug")
      service.on_status(0)
      assert.is_not_nil(logged(env):find("status 0", 1, true))
    end)

    it("has the queue say a press aimed at <t> with nothing under it, off the client's own target", function()
      local service, env = queued("debug")
      service.fire({ type = "ma", action = "Cure", target = "t" }, {})
      assert.is_nil(logged(env):find(", status ", 1, true))
      env.target = nil
      service.fire({ type = "ma", action = "Cure", target = "t" }, {})
      assert.is_not_nil(logged(env):find("no target for Cure, status 1", 1, true))
    end)

    it("hands the queue the server's target packet, for its debug log to say whom it names", function()
      local service, env = queued("debug")
      -- A raw 0x058: nobody the client knows at 0x04, and the target, 513, at 0x08.
      service.on_chunk(0x058, string.rep("\0", 8) .. string.char(1, 2, 0, 0) .. string.rep("\0", 4), nil)
      assert.is_not_nil(logged(env):find("server target 513", 1, true))
    end)
    it("tells the queue which target packets were injected, as the entry point says", function()
      local service, env = queued("debug")
      service.on_chunk(0x058, string.rep("\0", 8) .. string.char(1, 2, 0, 0) .. string.rep("\0", 4), nil, true)
      assert.is_not_nil(logged(env):find("injected target 513", 1, true), logged(env))
      assert.is_nil(logged(env):find("server target", 1, true))
    end)

    it("copes with no log, as a spec's ctx has none", function()
      local service, env = world({ no_debug_log = true })
      env.config.queue = "debug"
      assert.has_no.errors(function()
        start_cast(service)
      end)
    end)

    it("sends a press at once while off, whatever is casting", function()
      local service, env = world()
      start_cast(service)
      service.fire(CURE, {})
      assert.are.same({ CURE_COMMAND }, env.commands)
    end)

    it("sends a press at once while nothing is busy", function()
      local service, env = queued()
      service.fire(CURE, {})
      assert.are.same({ CURE_COMMAND }, env.commands)
    end)

    it("holds a press through the cast and sends it the tick the lock clears", function()
      local service, env = queued()
      start_cast(service)
      service.fire(CURE, {})
      assert.are.same({}, env.commands)
      finish_cast(service)
      service.tick()
      assert.are.same({}, env.commands, "the lock is still running")
      past_the_lock(service, env)
      assert.are.same({ CURE_COMMAND }, env.commands)
    end)

    it("flashes a held press, which is the only sign it was taken", function()
      local service = queued()
      start_cast(service)
      local flashed = false
      service.fire(CURE, {
        flash = function()
          flashed = true
        end,
      })
      assert.is_true(flashed)
    end)

    --[[ An id in <t>'s place is GearSwap's alone to read (Kevin, 2026-11-25),
         so what is held goes under a word the game reads itself. ]]
    describe("a press held for a target", function()
      local AT_TARGET = { type = "ma", action = "Cure", target = "t" }

      -- Pressed at 99 in a cast, with that cast finished since.
      local function held_at_99()
        local service, env = queued()
        env.target = { id = 99 }
        start_cast(service)
        service.fire(AT_TARGET, {})
        finish_cast(service)
        return service, env
      end

      it("goes as it was typed while its target stands", function()
        local service, env = held_at_99()
        past_the_lock(service, env)
        assert.are.same({ 'input /ma "Cure" <t>' }, env.commands)
      end)

      it("goes under another word that names its target once <t> has moved on", function()
        local service, env = held_at_99()
        env.target = { id = 5 }
        env.named.p1 = { id = 99 }
        past_the_lock(service, env)
        assert.are.same({ 'input /ma "Cure" <p1>' }, env.commands)
      end)

      it("goes nowhere once no word names its target", function()
        local service, env = held_at_99()
        env.target = { id = 5 }
        past_the_lock(service, env)
        assert.are.same({}, env.commands)
        assert.is_nil(service.queue.held())
      end)
    end)

    it("holds a slot with no target and sends it verbatim", function()
      local service, env = queued()
      start_cast(service)
      service.fire({ type = "ma", action = "Cure" }, {})
      finish_cast(service)
      past_the_lock(service, env)
      assert.are.same({ 'input /ma "Cure"' }, env.commands)
    end)

    it("sends a target it cannot pin as it always did", function()
      local service, env = queued()
      start_cast(service)
      service.fire({ type = "ma", action = "Cure", target = "ft" }, {})
      assert.are.same({ 'input /ma "Cure" <ft>' }, env.commands)
    end)

    describe("a cursor slot", function()
      local SHELL = { type = "ma", action = "Cure", target = "stpc" }

      it("opens over /ta while nothing is busy too", function()
        local service, env = queued()
        service.fire(SHELL, {})
        assert.are.same({ "input /ta <stpc>" }, env.commands)
      end)

      it("sends nothing for a press with the arrow up, reading it off <st>", function()
        local service, env = queued()
        service.fire(SHELL, {})
        env.subtarget = { id = 5 }
        service.fire(SHELL, {})
        assert.are.same({ "input /ta <stpc>" }, env.commands)
      end)

      it("goes as it always did with the queue off", function()
        local service, env = world()
        service.fire(SHELL, {})
        assert.are.same({ 'input /ma "Cure" <stpc>' }, env.commands)
      end)

      it("opens over /ta while busy, holds at OK and casts when the lock clears", function()
        local service, env = queued()
        env.named.lastst = { id = 12345 }
        finish_cast(service)
        service.fire(SHELL, {})
        assert.are.same({ "input /ta <stpc>" }, env.commands)
        assert.is_falsy(service.on_text("/ta <stpc>"))
        assert.is_falsy(service.on_text("/ta 777"))
        assert.is_true(service.on_text("/ta 12345"), "OK never reaches the game")
        assert.are.same({ "input /ta <stpc>" }, env.commands, "held")
        past_the_lock(service, env)
        assert.are.same({ "input /ta <stpc>", 'input /ma "Cure" <lastst>' }, env.commands)
      end)

      it("sends at OK when the lock cleared first", function()
        local service, env = queued()
        env.named.lastst = { id = 12345 }
        finish_cast(service)
        service.fire(SHELL, {})
        service.on_text("/ta 777")
        past_the_lock(service, env)
        assert.is_true(service.on_text("/ta 12345"))
        assert.are.same({ "input /ta <stpc>", 'input /ma "Cure" <lastst>' }, env.commands)
      end)

      it("casts on a party member under their own word", function()
        local service, env = queued()
        env.named.p3 = { id = 12345 }
        service.fire(SHELL, {})
        service.on_text("/ta 777")
        service.on_text("/ta 12345")
        assert.are.same({ "input /ta <stpc>", 'input /ma "Cure" <p3>' }, env.commands)
      end)

      it("casts a frame after OK where a word names the pick only by then", function()
        local service, env = queued()
        service.fire(SHELL, {})
        service.on_text("/ta 777")
        assert.is_true(service.on_text("/ta 12345"), "OK never reaches the game")
        assert.are.same({ "input /ta <stpc>" }, env.commands)
        env.named.lastst = { id = 12345 }
        service.tick()
        assert.are.same({ "input /ta <stpc>", 'input /ma "Cure" <lastst>' }, env.commands)
      end)

      it("casts nothing at a pick no word names", function()
        local service, env = queued()
        service.fire(SHELL, {})
        service.on_text("/ta 777")
        assert.is_true(service.on_text("/ta 12345"), "OK never reaches the game")
        service.tick()
        service.tick()
        assert.are.same({ "input /ta <stpc>" }, env.commands)
      end)

      it("still flashes, the only sign the press was taken", function()
        local service = queued()
        finish_cast(service)
        local flashed = false
        service.fire(SHELL, {
          flash = function()
            flashed = true
          end,
        })
        assert.is_true(flashed)
      end)
    end)

    it("leaves a spell on its own recast to the game", function()
      local service, env = queued()
      env.spell_recasts[1] = 180
      start_cast(service)
      service.fire(CURE, {})
      assert.are.same({ CURE_COMMAND }, env.commands)
    end)

    it("reads a spell's recast in seconds, from the frames the client reports", function()
      local service, env = queued()
      finish_cast(service)
      env.spell_recasts[1] = 120
      service.fire(CURE, {})
      assert.are.same({}, env.commands, "two seconds ends inside the lock")
      assert.are.equal(CURE_COMMAND, service.queue.held().command)
    end)

    it("leaves a spell whose recast outlasts the lock by more than 2.5 seconds to the game", function()
      local service, env = queued()
      finish_cast(service)
      env.spell_recasts[1] = 330
      service.fire(CURE, {})
      assert.are.same({ CURE_COMMAND }, env.commands)
    end)

    it("reads an ability's recast in seconds as it comes", function()
      local service, env = queued()
      finish_cast(service)
      env.ability_recasts[5] = 2
      service.fire({ type = "ja", action = "Provoke", target = "t" }, {})
      assert.are.same({}, env.commands, "held")
      assert.is_not_nil(service.queue.held())
    end)

    it("leaves an ability whose recast outlasts the lock by more than 2.5 seconds to the game", function()
      local service, env = queued()
      finish_cast(service)
      env.ability_recasts[5] = 5.5
      service.fire({ type = "ja", action = "Provoke", target = "t" }, {})
      assert.are.same({ 'input /ja "Provoke" <t>' }, env.commands)
    end)

    it("holds an ability 2.5 seconds or less from ready with nothing busy, and sends it when it is", function()
      local service, env = queued()
      env.ability_recasts[5] = 2.5
      service.fire({ type = "ja", action = "Provoke", target = "t" }, {})
      assert.are.same({}, env.commands)
      assert.is_not_nil(service.queue.held())
      env.ability_recasts[5] = 0
      service.tick()
      assert.are.same({ 'input /ja "Provoke" <t>' }, env.commands)
    end)

    it("sends the next press at once after one on its own recast, which GearSwap may have cancelled", function()
      local service, env = queued()
      env.spell_recasts[1] = 180
      service.fire(CURE, {})
      env.commands = {}
      service.fire({ type = "ja", action = "Provoke", target = "t" }, {})
      assert.are.same({ 'input /ja "Provoke" <t>' }, env.commands)
    end)

    it("reads a recast table the client did not answer as no recast", function()
      local service, env = queued()
      env.spell_recasts = nil
      start_cast(service)
      service.fire(CURE, {})
      assert.are.same({}, env.commands)
      assert.are.equal(CURE_COMMAND, service.queue.held().command)
    end)

    it("reads an ability's recast from the ability table", function()
      local service, env = queued()
      env.ability_recasts[5] = 30
      start_cast(service)
      service.fire({ type = "ja", action = "Provoke", target = "t" }, {})
      assert.are.same({ 'input /ja "Provoke" <t>' }, env.commands)
    end)

    --[[ These share one recast across a family with charges, so the timer
         running says a charge was spent, not that none is left: the slot stays
         bright under it, and a chain of them is what the queue is for. ]]
    for _, charged in ipairs({
      { type = "ja", name = "Penury", recast_id = 231 },
      { type = "ja", name = "Fire Shot", recast_id = 195 },
      { type = "pet", name = "Foot Kick", recast_id = 102 },
      { type = "pet", name = "Ready", recast_id = 255 },
    }) do
      it("holds " .. charged.name .. " under its shared recast, and sends it", function()
        local service, env = queued()
        env.ability_recasts[charged.recast_id] = 48
        start_cast(service)
        service.fire({ type = charged.type, action = charged.name, target = "me" }, {})
        assert.are.same({}, env.commands)
        finish_cast(service)
        past_the_lock(service, env)
        assert.are.same({ "input /" .. charged.type .. ' "' .. charged.name .. '" <me>' }, env.commands)
      end)
    end

    it("keeps that to abilities: a spell on the same number is on its own recast", function()
      local service, env = queued()
      env.spell_recasts[231] = 180
      start_cast(service)
      service.fire(CURE, {})
      service.fire({ type = "ma", action = "Bio II", target = "me" }, {})
      assert.are.same({ 'input /ma "Bio II" <me>' }, env.commands)
      assert.are.equal(CURE_COMMAND, service.queue.held().command, "and what was held survives it")
    end)

    it("reads a pet command's recast from the ability table", function()
      local service, env = queued()
      env.ability_recasts[100] = 10
      start_cast(service)
      service.fire({ type = "pet", action = "Fight", target = "t" }, {})
      assert.are.same({ 'input /pet "Fight" <t>' }, env.commands)
    end)

    it("drops a held press whose recast is running when the lock clears", function()
      local service, env = queued()
      start_cast(service)
      service.fire(CURE, {})
      finish_cast(service)
      env.spell_recasts[1] = 180
      past_the_lock(service, env)
      env.spell_recasts[1] = 0
      env.now = env.now + 5
      service.tick()
      assert.are.same({}, env.commands)
    end)

    for _, name in ipairs({ "Sleepga", "Sleepga II" }) do
      it("reads " .. name .. "'s recast off the learnable entry, not its unlearnable twin", function()
        local service, env = queued()
        local recast_id = name == "Sleepga" and 273 or 274
        start_cast(service)
        service.fire({ type = "ma", action = name, target = "me" }, {})
        finish_cast(service)
        env.spell_recasts[recast_id] = 180
        past_the_lock(service, env)
        assert.are.same({}, env.commands)
      end)
    end

    it("reads no recast for a weaponskill, which has none", function()
      local service, env = queued()
      start_cast(service)
      service.fire({ type = "ws", action = "Savage Blade", target = "t" }, {})
      assert.are.same({}, env.commands)
    end)

    it("holds a spell the resources do not know, having no recast to read", function()
      local service, env = queued()
      start_cast(service)
      service.fire({ type = "ma", action = "Nonesuch", target = "me" }, {})
      assert.are.same({}, env.commands)
    end)

    it("leaves a travel press to the countdown", function()
      local service, env = queued()
      start_cast(service)
      service.fire({ type = "mount", action = "Chocobo" }, {})
      assert.is_true(service.travel.armed())
      assert.is_nil(service.queue.held())
      assert.are.same({}, env.commands)
    end)

    it("hears what goes out, whoever sent it", function()
      local service, env = queued()
      service.on_outgoing(0x01A, string.rep("\0", 10) .. string.char(3, 0) .. string.rep("\0", 16))
      service.fire(CURE, {})
      assert.are.same({}, env.commands)
    end)

    it("hears a refusal off the action message", function()
      local service, env = queued()
      service.on_outgoing(0x037, "item use")
      local actor = string.char(777 % 256, math.floor(777 / 256), 0, 0)
      service.on_chunk(MESSAGE, string.rep("\0", 4) .. actor .. string.rep("\0", 16) .. string.char(17, 0, 0, 0), nil)
      service.fire(CURE, {})
      assert.are.same({ CURE_COMMAND }, env.commands)
    end)

    it("still feeds the skillchain engine the action message", function()
      local service, env = queued()
      local fed = {}
      service.skillchain.on_chunk = function(id)
        fed[#fed + 1] = id
      end
      service.on_chunk(MESSAGE, "short", nil)
      assert.are.same({ MESSAGE }, fed)
      assert.are.same({}, env.commands)
    end)

    describe("a ladder slot", function()
      local INVISIBLE = { type = "invisible" }
      local INVISIBLE_LINE = 'input /magic "Invisible" <me>'

      local function knows_invisible(env)
        env.known_spells[136] = true
      end

      it("holds the rung it picked through a lock, and sends it when the lock clears", function()
        local service, env = queued()
        knows_invisible(env)
        finish_cast(service)
        service.fire(INVISIBLE)
        assert.are.same({}, env.commands)
        past_the_lock(service, env)
        assert.are.same({ INVISIBLE_LINE }, env.commands)
      end)

      it("goes at once with nothing busy", function()
        local service, env = queued()
        knows_invisible(env)
        service.fire(INVISIBLE)
        assert.are.same({ INVISIBLE_LINE }, env.commands)
      end)

      it("names the rung, not the slot", function()
        local service, env = queued("debug")
        knows_invisible(env)
        finish_cast(service)
        service.fire(INVISIBLE)
        assert.is_not_nil(logged(env):find("hold Invisible", 1, true))
      end)

      it("leaves a rung on its recast to the game, as any slot of it", function()
        local service, env = queued()
        knows_invisible(env)
        env.spell_recasts[136] = 330
        finish_cast(service)
        service.fire(INVISIBLE)
        assert.are.same({ INVISIBLE_LINE }, env.commands)
      end)

      it("pins a party member it aims at, as any held press", function()
        local service, env = queued()
        knows_invisible(env)
        env.target = { id = 99, in_party = true }
        finish_cast(service)
        service.fire(INVISIBLE)
        assert.are.equal(99, service.queue.held().target)
        past_the_lock(service, env)
        assert.are.same({ 'input /magic "Invisible" <t>' }, env.commands)
      end)

      it("holds a consumable the ladder fell through to", function()
        local service, env = queued()
        finish_cast(service)
        service.fire(INVISIBLE)
        assert.are.same({}, env.commands)
        past_the_lock(service, env)
        assert.are.same({ 'input /item "Prism Powder" <me>' }, env.commands)
      end)

      it("says the ladder's hint at once when it finds nothing", function()
        local service, env = queued()
        env.player.buffs = { 113 }
        finish_cast(service)
        service.fire({ type = "reraise" })
        assert.is_not_nil(said(env):find("Reraise is already active", 1, true))
      end)

      it("goes as it always did with the queue off", function()
        local service, env = queued("off")
        knows_invisible(env)
        finish_cast(service)
        service.fire(INVISIBLE)
        assert.are.same({ INVISIBLE_LINE }, env.commands)
      end)

      it("leaves the typed verb alone, as every typed command is", function()
        local service, env = queued()
        knows_invisible(env)
        finish_cast(service)
        service.builtin("invisible")
        assert.are.same({ INVISIBLE_LINE }, env.commands)
      end)
    end)

    describe("what ends a held press", function()
      local function holding()
        local service, env = queued()
        finish_cast(service)
        service.fire(CURE, {})
        return service, env
      end

      local function nothing_goes(service, env)
        past_the_lock(service, env)
        assert.are.same({}, env.commands)
      end

      it("a zone", function()
        local service, env = holding()
        service.on_chunk(ZONE_OUT, "raw", nil)
        assert.is_false(service.queue.busy(), "the lock goes with it")
        nothing_goes(service, env)
      end)

      it("a death", function()
        local service, env = holding()
        service.on_status(2)
        assert.is_false(service.queue.busy(), "the lock goes with it")
        nothing_goes(service, env)
      end)

      it("a job change", function()
        local service, env = holding()
        service.on_job_change()
        assert.is_false(service.queue.busy(), "the lock goes with it")
        nothing_goes(service, env)
      end)

      it("a logout", function()
        local service, env = holding()
        service.on_logout()
        assert.is_false(service.queue.busy(), "the lock goes with it")
        nothing_goes(service, env)
      end)

      it("an unload", function()
        local service, env = holding()
        service.on_unload()
        assert.is_false(service.queue.busy(), "the lock goes with it")
        nothing_goes(service, env)
      end)

      it("a bar's re-attach, which replaced what it was bound to", function()
        local service, env = holding()
        service.drop_trip()
        assert.is_true(service.queue.busy(), "the lock is the player's")
        nothing_goes(service, env)
      end)

      it("layout mode", function()
        local service, env = holding()
        env.layout = true
        service.tick()
        env.layout = false
        nothing_goes(service, env)
      end)

      it("the settings window", function()
        local service, env = holding()
        env.settings_open = true
        service.tick()
        env.settings_open = false
        nothing_goes(service, env)
      end)

      it("suppression", function()
        local service, env = holding()
        env.suppressed = true
        service.tick()
        env.suppressed = false
        nothing_goes(service, env)
      end)

      it("the queue being switched off", function()
        local service, env = holding()
        env.config.queue = "off"
        nothing_goes(service, env)
      end)
    end)

    it("does not hold a press under a config mode, which goes out as it always did", function()
      local service, env = queued()
      env.layout = true
      start_cast(service)
      service.fire(CURE, {})
      assert.are.same({ CURE_COMMAND }, env.commands)
    end)

    describe("AutoSpellTier", function()
      -- Bindings flagged to step down: the flag is the binding's own.
      local FIRE_V = { type = "ma", action = "Fire V", target = "t", tier = "auto" }
      local SLEEP_II = { type = "ma", action = "Sleep II", target = "stnpc", tier = "auto" }
      local SECONDS = 60

      -- A black mage who knows Fire I to V and both Sleeps.
      local function tiered(mode)
        local service, env = queued(mode or "off")
        for id, spell in pairs({
          [144] = { en = "Fire", levels = { [4] = 13 } },
          [145] = { en = "Fire II", levels = { [4] = 38 } },
          [146] = { en = "Fire III", levels = { [4] = 62 } },
          [147] = { en = "Fire IV", levels = { [4] = 73 } },
          [148] = { en = "Fire V", levels = { [4] = 86 } },
          [253] = { en = "Sleep", levels = { [4] = 20 } },
          [259] = { en = "Sleep II", levels = { [4] = 41 } },
        }) do
          spell.id, spell.type, spell.recast_id = id, "BlackMagic", id
          env.res.spells[id] = spell
          env.known_spells[id] = true
        end
        return service, env
      end

      it("is no setting of the service's", function()
        local service = world()
        assert.is_nil(service.config_defaults().autospelltier)
      end)

      it("leaves a binding without the flag to the game, whatever its recast", function()
        local service, env = tiered()
        env.spell_recasts[148] = 10 * SECONDS
        service.fire({ type = "ma", action = "Fire V", target = "t" }, {})
        assert.are.same({ 'input /ma "Fire V" <t>' }, env.commands)
      end)

      it("reads no switch but the binding's", function()
        local service, env = tiered()
        env.config.autospelltier = false
        env.spell_recasts[148] = 10 * SECONDS
        service.fire(FIRE_V, {})
        assert.are.same({ 'input /ma "Fire IV" <t>' }, env.commands)
      end)

      it("sends a spell that can go as it was pressed", function()
        local service, env = tiered()
        service.fire(FIRE_V, {})
        assert.are.same({ 'input /ma "Fire V" <t>' }, env.commands)
      end)

      it("sends the next tier down for a spell on its recast", function()
        local service, env = tiered()
        env.spell_recasts[148] = 10 * SECONDS
        service.fire(FIRE_V, {})
        assert.are.same({ 'input /ma "Fire IV" <t>' }, env.commands)
      end)

      it("sends a spell 2.5 seconds or less from ready as it was pressed, with the queue off", function()
        local service, env = tiered("off")
        env.spell_recasts[148] = 2.5 * SECONDS
        service.fire(FIRE_V, {})
        assert.are.same({ 'input /ma "Fire V" <t>' }, env.commands)
      end)

      it("holds a spell 2.5 seconds or less from ready for its recast, and sends it as pressed", function()
        local service, env = tiered("on")
        env.spell_recasts[148] = 2.5 * SECONDS
        service.fire(FIRE_V, {})
        assert.are.same({}, env.commands)
        assert.are.equal('input /ma "Fire V" <t>', service.queue.held().command)
        env.spell_recasts[148] = 0
        service.tick()
        assert.are.same({ 'input /ma "Fire V" <t>' }, env.commands)
      end)

      it("walks past a tier on its own recast, and one not learned", function()
        local service, env = tiered()
        env.spell_recasts[148], env.spell_recasts[147] = 10 * SECONDS, 3 * SECONDS
        env.known_spells[146] = nil
        service.fire(FIRE_V, {})
        assert.are.same({ 'input /ma "Fire II" <t>' }, env.commands)
      end)

      it("steps down from a spell the job has not reached, as under a level sync", function()
        local service, env = tiered()
        env.player.main_job_level = 70
        service.fire(FIRE_V, {})
        assert.are.same({ 'input /ma "Fire III" <t>' }, env.commands)
      end)

      it("sends the spell as pressed when no tier under it can go", function()
        local service, env = tiered()
        for id = 144, 148 do
          env.spell_recasts[id] = 10 * SECONDS
        end
        service.fire(FIRE_V, {})
        assert.are.same({ 'input /ma "Fire V" <t>' }, env.commands)
      end)

      it("never steps up from a lower tier", function()
        local service, env = tiered()
        env.spell_recasts[144] = 10 * SECONDS
        service.fire({ type = "ma", action = "Fire", target = "t", tier = "auto" }, {})
        assert.are.same({ 'input /ma "Fire" <t>' }, env.commands)
      end)

      describe("in the debug log", function()
        local function wrote(env, line)
          assert.is_not_nil(logged(env):find(line, 1, true), "logged: " .. logged(env))
        end

        it("says a step down made at the press, with what the recast had left", function()
          local service, env = tiered("debug")
          env.spell_recasts[148] = 10 * SECONDS
          service.fire(FIRE_V, {})
          wrote(env, "at the press: Fire V on recast 10.00s, free; down to Fire IV")
        end)

        it("says what the lock had left when the press came in one", function()
          local service, env = tiered("debug")
          finish_cast(service)
          env.now = env.now + 1
          env.spell_recasts[148] = 10 * SECONDS
          service.fire(FIRE_V, {})
          wrote(env, "at the press: Fire V on recast 10.00s, lock 1.70s; down to Fire IV")
        end)

        it("says a press made while another spell is still casting", function()
          local service, env = tiered("debug")
          start_cast(service)
          env.spell_recasts[148] = 10 * SECONDS
          service.fire(FIRE_V, {})
          wrote(env, "at the press: Fire V on recast 10.00s, casting; down to Fire IV")
        end)

        it("says each tier it passed by, and why", function()
          local service, env = tiered("debug")
          env.spell_recasts[148], env.spell_recasts[147] = 10 * SECONDS, 3 * SECONDS
          env.known_spells[146] = nil
          service.fire(FIRE_V, {})
          wrote(
            env,
            "at the press: Fire V on recast 10.00s, free; Fire IV on recast 3.00s; "
              .. "Fire III not learned; down to Fire II"
          )
        end)

        it("says why a spell out of the job's reach could not go", function()
          local service, env = tiered("debug")
          env.player.main_job_level, env.player.sub_job_id = 70, nil
          service.fire(FIRE_V, {})
          wrote(
            env,
            "at the press: Fire V needs BLM 86 (on BLM 70); Fire IV needs BLM 73 (on BLM 70); down to Fire III"
          )
        end)

        it("says a step down made at a cursor's OK", function()
          local service, env = tiered("debug")
          env.named.lastst = { id = 12345 }
          service.fire(SLEEP_II, {})
          env.spell_recasts[259] = 20 * SECONDS
          service.on_text("/ta <stnpc>")
          service.on_text("/ta 777")
          service.on_text("/ta 12345")
          wrote(env, "at OK: Sleep II on recast 20.00s, free; down to Sleep")
        end)

        it("says a step down made at a held press's release", function()
          local service, env = tiered("debug")
          start_cast(service)
          service.fire(FIRE_V, {})
          service.on_chunk(ACTION, "raw", act(4, 1))
          env.spell_recasts[148] = 8 * SECONDS
          past_the_lock(service, env)
          wrote(env, "at the release: Fire V on recast 8.00s, free; down to Fire IV")
        end)

        it("says a spell it kept, being near enough ready", function()
          local service, env = tiered("debug")
          env.spell_recasts[148] = 2 * SECONDS
          service.fire(FIRE_V, {})
          wrote(env, "at the press: Fire V on recast 2.00s, free; near enough ready, kept")
        end)
      end)

      describe("with the queue on", function()
        it("holds the lower tier through a lock, pinned to the target of the press", function()
          local service, env = tiered("on")
          finish_cast(service)
          env.spell_recasts[148] = 10 * SECONDS
          service.fire(FIRE_V, {})
          assert.are.same({}, env.commands)
          assert.are.equal('input /ma "Fire IV" <t>', service.queue.held().command)
          assert.are.equal(99, service.queue.held().target)
          past_the_lock(service, env)
          assert.are.same({ 'input /ma "Fire IV" <t>' }, env.commands)
        end)

        it("waits for the spell that was pressed where its recast ends within the grace", function()
          local service, env = tiered("on")
          finish_cast(service)
          env.spell_recasts[148] = 4 * SECONDS
          service.fire(FIRE_V, {})
          assert.are.equal('input /ma "Fire V" <t>', service.queue.held().command)
        end)

        it("puts a lower tier in the place of a held spell whose recast runs as the lock clears", function()
          local service, env = tiered("on")
          start_cast(service)
          service.fire(FIRE_V, {})
          assert.are.equal('input /ma "Fire V" <t>', service.queue.held().command)
          service.on_chunk(ACTION, "raw", act(4, 1))
          env.spell_recasts[148] = 8 * SECONDS
          past_the_lock(service, env)
          assert.are.same({ 'input /ma "Fire IV" <t>' }, env.commands)
        end)

        it("steps a lower tier it held down again at the release, where that one is far off by then", function()
          local service, env = tiered("on")
          finish_cast(service)
          env.spell_recasts[148] = 10 * SECONDS
          service.fire(FIRE_V, {})
          assert.are.equal('input /ma "Fire IV" <t>', service.queue.held().command)
          env.spell_recasts[147] = 8 * SECONDS
          past_the_lock(service, env)
          assert.are.same({ 'input /ma "Fire III" <t>' }, env.commands)
        end)

        it("waits at the release for a lower tier that is nearly ready, rather than pass it by", function()
          local service, env = tiered("on")
          start_cast(service)
          service.fire(FIRE_V, {})
          service.on_chunk(ACTION, "raw", act(4, 1))
          env.spell_recasts[148], env.spell_recasts[147] = 8 * SECONDS, 1.5 * SECONDS
          past_the_lock(service, env)
          assert.are.same({}, env.commands)
          assert.are.equal('input /ma "Fire IV" <t>', service.queue.held().command)
          env.spell_recasts[147] = 0
          service.tick()
          assert.are.same({ 'input /ma "Fire IV" <t>' }, env.commands)
        end)

        it("judges a cursor slot at OK, when its recast is known", function()
          local service, env = tiered("on")
          env.named.lastst = { id = 12345 }
          service.fire(SLEEP_II, {})
          assert.are.same({ "input /ta <stnpc>" }, env.commands)
          env.spell_recasts[259] = 20 * SECONDS
          service.on_text("/ta <stnpc>")
          service.on_text("/ta 777")
          assert.is_true(service.on_text("/ta 12345"))
          assert.are.same({ "input /ta <stnpc>", 'input /ma "Sleep" <lastst>' }, env.commands)
        end)
      end)

      it("leaves a cursor slot alone at the press, whatever its recast is then", function()
        local service, env = tiered("debug")
        env.named.lastst = { id = 12345 }
        env.spell_recasts[259] = 20 * SECONDS
        service.fire(SLEEP_II, {})
        assert.are.same({ "input /ta <stnpc>" }, env.commands)
        env.spell_recasts[259] = 0
        service.on_text("/ta <stnpc>")
        service.on_text("/ta 777")
        service.on_text("/ta 12345")
        assert.are.same({ "input /ta <stnpc>", 'input /ma "Sleep II" <lastst>' }, env.commands)
        assert.is_nil(logged(env):find("down to", 1, true))
      end)

      it("holds a cursor's spell OK'd just short of its recast with nothing busy, and sends it as pressed", function()
        local service, env = tiered("on")
        env.named.lastst = { id = 12345 }
        service.fire(SLEEP_II, {})
        env.spell_recasts[259] = 1 * SECONDS
        service.on_text("/ta <stnpc>")
        service.on_text("/ta 777")
        service.on_text("/ta 12345")
        assert.are.same({ "input /ta <stnpc>" }, env.commands)
        env.spell_recasts[259] = 0
        service.tick()
        assert.are.same({ "input /ta <stnpc>", 'input /ma "Sleep II" <lastst>' }, env.commands)
      end)

      it("keeps the target OK chose when a lower tier stands in at the release", function()
        local service, env = tiered("on")
        env.named.lastst = { id = 12345 }
        start_cast(service)
        service.fire(SLEEP_II, {})
        service.on_text("/ta <stnpc>")
        service.on_text("/ta 777")
        service.on_text("/ta 12345")
        assert.are.equal('input /ma "Sleep II" <stnpc>', service.queue.held().command)
        assert.are.equal(12345, service.queue.held().target)
        service.on_chunk(ACTION, "raw", act(4, 1))
        env.spell_recasts[259] = 20 * SECONDS
        env.commands = {}
        past_the_lock(service, env)
        assert.are.same({ 'input /ma "Sleep" <lastst>' }, env.commands)
      end)

      it("never steps a ladder's pick down, whatever its binding says", function()
        local service, env = tiered()
        env.player.main_job_id = 3
        for id, spell in pairs({
          [135] = { en = "Reraise", levels = { [3] = 25 } },
          [141] = { en = "Reraise II", levels = { [3] = 56 } },
        }) do
          spell.id, spell.type, spell.prefix, spell.targets, spell.recast_id = id, "WhiteMagic", "/magic", 1, id
          env.res.spells[id] = spell
          env.known_spells[id] = true
        end
        env.spell_recasts[141] = 30 * SECONDS
        service.fire({ type = "reraise", tier = "auto" }, {})
        assert.are.same({ 'input /magic "Reraise II" <me>' }, env.commands)
      end)

      it("judges a cursor slot at the press with the queue off, where no OK comes back", function()
        local service, env = tiered()
        env.spell_recasts[259] = 20 * SECONDS
        service.fire(SLEEP_II, {})
        assert.are.same({ 'input /ma "Sleep" <stnpc>' }, env.commands)
      end)
    end)

    it("sends an assist pressed in a lock at once, and leaves what is held alone", function()
      local service, env = queued()
      service.assist("Bob")
      finish_cast(service)
      service.fire(CURE, {})
      service.fire({ type = "assist" }, {})
      assert.are.same({ "input /assist Bob" }, env.commands)
      assert.are.equal(CURE_COMMAND, service.queue.held().command)
    end)

    it("does not end a trip for a held press, or the reverse", function()
      local service, env = queued()
      start_cast(service)
      service.fire(CURE, {})
      service.warp(false)
      assert.is_true(service.travel.armed())
      service.on_chunk(ACTION, "raw", act(4, 1))
      assert.is_true(service.travel.armed())
      assert.are.equal(CURE_COMMAND, service.queue.held().command)
      assert.are.same({}, env.commands)
    end)
  end)

  --[[ A screen's command is typed into the chat line and sent with Enter
       (actions.lua). Typed keys are added to whatever an open chat line
       already holds, and the Enter would send the lot as chat, so a PRESS made
       with the chat line open sends nothing and says nothing (Kevin,
       2026-12-06: "I don't want this to accidentally get sent in game chat
       .... add a silent refusal if the the chat input is already open"). The
       typed verb is refused the same way (Kevin, 2026-12-09, "Refuse at
       once"): run from the console with a draft in the chat line, it sent
       the draft with /map on its end. ]]
  describe("a screen's opener and the chat line", function()
    local MAP = { type = "open", action = "map" }
    local MAP_TYPED = "type /map;wait 0.1;setkey enter down;wait 0.1;setkey enter up"
    local INVENTORY_CHORD = "setkey ctrl down;setkey i down;wait 0.25;setkey i up;setkey ctrl up"

    it("types the screen's command on a press", function()
      local service, env = world()
      service.fire(MAP, {})
      assert.are.same({ MAP_TYPED }, env.commands)
      assert.are.same({}, env.chat)
    end)

    it("sends nothing and says nothing for a press made with the chat line open", function()
      local service, env = world()
      env.chat_open = true
      service.fire(MAP, {})
      assert.are.same({}, env.commands)
      assert.are.same({}, env.chat)
    end)

    it("says so in the debug log alone, as every swallowed press does", function()
      local service, env = world()
      env.config.queue = "debug"
      env.chat_open = true
      service.fire(MAP, {})
      service.fire({ type = "ct", action = "satchel" }, {})
      assert.is_truthy(logged(env):find("swallowed open map, the chat line is open", 1, true))
      assert.is_truthy(logged(env):find("swallowed ct satchel, the chat line is open", 1, true))
      assert.are.same({}, env.chat)
    end)

    it("types it again once the chat line has closed", function()
      local service, env = world()
      env.chat_open = true
      service.fire(MAP, {})
      env.chat_open = false
      service.fire(MAP, {})
      assert.are.same({ MAP_TYPED }, env.commands)
    end)

    it("refuses a ct line that is a screen's command the same way", function()
      local service, env = world()
      env.chat_open = true
      service.fire({ type = "ct", action = "satchel" }, {})
      assert.are.same({}, env.commands)
      assert.are.same({}, env.chat)
    end)

    it("still flashes the slot of a press it refuses", function()
      local service, env = world()
      env.chat_open = true
      local flashed = 0
      service.fire(MAP, {
        flash = function()
          flashed = flashed + 1
        end,
      })
      assert.are.equal(1, flashed)
    end)

    it("leaves a chorded screen's keys alone with the chat line open", function()
      local service, env = world()
      env.chat_open = true
      service.fire({ type = "open", action = "inventory" }, {})
      assert.are.same({ INVENTORY_CHORD }, env.commands)
    end)

    it("leaves any other chat line alone with the chat line open", function()
      local service, env = world()
      env.chat_open = true
      service.fire({ type = "ct", action = "wave" }, {})
      assert.are.same({ "input /wave" }, env.commands)
    end)

    it("types the screen's command for the typed verb", function()
      local service, env = world()
      assert.is_nil(service.builtin("open", "map"))
      assert.are.same({ MAP_TYPED }, env.commands)
      assert.are.same({}, env.chat)
    end)

    it("sends nothing and answers nothing for the typed verb with the chat line open", function()
      local service, env = world()
      env.chat_open = true
      assert.is_nil(service.builtin("open", "map"))
      assert.are.same({}, env.commands)
      assert.are.same({}, env.chat)
    end)

    it("says so for the typed verb in the debug log alone", function()
      local service, env = world()
      env.config.queue = "debug"
      env.chat_open = true
      service.builtin("open", "map")
      assert.is_truthy(logged(env):find("swallowed open map, the chat line is open", 1, true))
      assert.are.same({}, env.chat)
    end)

    it("leaves the typed verb's chorded screens alone with the chat line open", function()
      local service, env = world()
      env.chat_open = true
      assert.is_nil(service.builtin("open", "inventory"))
      assert.are.same({ INVENTORY_CHORD }, env.commands)
    end)

    it("types the verb where nothing can say whether the chat line is open", function()
      local service, env = world({ no_chat_open = true })
      env.chat_open = true
      assert.is_nil(service.builtin("open", "map"))
      assert.are.same({ MAP_TYPED }, env.commands)
    end)

    it("types it where nothing can say whether the chat line is open", function()
      local service, env = world({ no_chat_open = true })
      env.chat_open = true
      service.fire(MAP, {})
      assert.are.same({ MAP_TYPED }, env.commands)
    end)

    --[[ An action packet inside two seconds of a bar send reads as the bar's
         own, and any other stands the bar aside: a press that sent nothing
         must not start that clock. ]]
    describe("in the queue's reckoning", function()
      local CURE_GOING_OUT = string.rep("\0", 10) .. string.char(3, 0, 1, 0) .. string.rep("\0", 14)

      local function stood_aside(chat_open)
        local service, env = world()
        env.config.queue = "debug"
        env.chat_open = chat_open
        service.fire(MAP, {})
        service.on_outgoing(0x01A, CURE_GOING_OUT)
        return logged(env):find("standing aside for spell Cure", 1, true) ~= nil
      end

      it("counts a typed opener as a bar send", function()
        assert.is_false(stood_aside(false))
      end)

      it("counts a refused press as nothing sent", function()
        assert.is_true(stood_aside(true))
      end)
    end)
  end)

  describe("degraded", function()
    it("builds without the resources library and still answers a press", function()
      local service, env = world({ no_resources = true })
      service.fire({ type = "ma", action = "Cure", target = "t" }, {})
      assert.are.same({ 'input /ma "Cure" <t>' }, env.commands)
      assert.is_nil(service.roulette, "no mounts without the resource tables")
    end)
  end)
end)
