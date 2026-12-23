local new_assist = require("lib/actionbar/assist")

local ME, MY_INDEX = 777, 55
local ZAON = 1001
local MOB, MOB_INDEX = 17000001, 300
local SECOND, SECOND_INDEX = 17000002, 301
local ELSEWHERE = 17000009
local TARGET_PACKET = 0x058
local ATTACK = "input /attack <t>"

local function u32(value)
  return string.char(
    value % 256,
    math.floor(value / 256) % 256,
    math.floor(value / 65536) % 256,
    math.floor(value / 16777216)
  )
end

-- A raw 0x058 as the game sends one: four bytes of header, whose target it
-- sets at 0x04, the target at 0x08 and the player's index at 0x0C.
local function target_packet(player, target, index)
  return string.char(0x58, 0x08, 0, 0)
    .. u32(player)
    .. u32(target)
    .. string.char(index % 256, math.floor(index / 256), 0, 0)
end

local function id_at(raw, offset)
  local a, b, c, d = raw:byte(offset, offset + 3)
  return a + b * 256 + c * 65536 + d * 16777216
end

-- A live monster Zaon has claimed.
local function monster(id, index)
  return { id = id, index = index, is_npc = true, spawn_type = 16, hpp = 80, valid_target = true, claim_id = ZAON }
end

--[[ You, engaged with your cursor on one mob, and Zaon, of your party, on
     another. `by_name`, `by_index`, `by_target` and `party` are what the
     client answers; `packet` stands in for the library's builder where a test
     gives one. ]]
local function world(opts)
  opts = opts or {}
  local env = {
    now = 100,
    player = { id = ME, index = MY_INDEX, status = 1 },
    by_name = { Zaon = { id = ZAON, name = "Zaon", is_npc = false, target_index = MOB_INDEX } },
    by_index = { [MOB_INDEX] = monster(MOB, MOB_INDEX), [SECOND_INDEX] = monster(SECOND, SECOND_INDEX) },
    by_target = { t = { id = ELSEWHERE } },
    party = { p0 = { name = "Me", mob = { id = ME } }, p1 = { name = "Zaon", mob = { id = ZAON } } },
    asked_names = {},
    commands = {},
    injected = {},
    log = {},
  }
  local assist = new_assist({
    get_player = function()
      return env.player
    end,
    get_mob_by_target = function(token)
      if env.throwing == "target" then
        error("no such target")
      end
      return env.by_target[token]
    end,
    get_mob_by_name = function(name)
      if env.throwing == "name" then
        error("no such name")
      end
      env.asked_names[#env.asked_names + 1] = name
      return env.by_name[name]
    end,
    get_mob_by_index = function(index)
      return env.by_index[index]
    end,
    get_party = function()
      if env.throwing == "party" then
        error("no party")
      end
      return env.party
    end,
    target_packet = not opts.no_packet and function(player, target, index)
      return (env.packet or target_packet)(player, target, index)
    end or nil,
    inject_incoming = function(id, raw)
      if env.throwing == "inject" then
        error("cannot inject")
      end
      env.injected[#env.injected + 1] = { id = id, raw = raw }
    end,
    send_command = function(command)
      env.commands[#env.commands + 1] = command
    end,
    now = function()
      return env.now
    end,
    note = function(line)
      env.log[#env.log + 1] = line
    end,
  })
  return assist, env
end

local function logged(env)
  return table.concat(env.log, "\n")
end

--[[ Engaged, the game ignores /assist: a mash of 16 presses in three seconds
     left no packet and drew no line of chat (Kevin's log of 2026-12-15). So
     there the press reads the mob the assisted player is on off the client,
     puts the cursor on it with the packet the server answers an /assist with,
     and sends /attack <t> once the cursor is there (Kevin, 2026-12-19). ]]
describe("an assist press while engaged", function()
  it("is left to the game's own /assist while not engaged", function()
    local assist, env = world()
    env.player.status = 0
    assert.is_false(assist.press("Zaon"))
    assert.are.same({}, env.injected)
    assert.are.same({}, env.commands)
    assert.are.same({}, env.log)
  end)

  it("puts the cursor on the mob the assisted player is on", function()
    local assist, env = world()
    assert.is_true(assist.press("Zaon"))
    assert.are.equal(1, #env.injected)
    assert.are.equal(TARGET_PACKET, env.injected[1].id)
    assert.are.equal(ME, id_at(env.injected[1].raw, 5), "whose target it sets")
    assert.are.equal(MOB, id_at(env.injected[1].raw, 9), "the target")
    assert.are.same({}, env.commands, "nothing is attacked until the cursor is there")
  end)

  it("builds the packet with your id, the mob's and your index", function()
    local assist, env = world()
    local built
    env.packet = function(player, target, index)
      built = { player, target, index }
      return target_packet(player, target, index)
    end
    assist.press("Zaon")
    assert.are.same({ ME, MOB, MY_INDEX }, built)
  end)

  it("attacks once the cursor reads as that mob", function()
    local assist, env = world()
    assist.press("Zaon")
    assist.tick()
    assert.are.same({}, env.commands, "the cursor has not moved yet")
    env.by_target.t = { id = MOB }
    assist.tick()
    assert.are.same({ ATTACK }, env.commands)
    assist.tick()
    assert.are.same({ ATTACK }, env.commands, "once")
  end)

  it("gives the cursor a second to move, and no longer", function()
    local assist, env = world()
    assist.press("Zaon")
    env.now = env.now + 0.99
    assist.tick()
    env.now = env.now + 0.02
    assist.tick()
    env.by_target.t = { id = MOB }
    assist.tick()
    assert.are.same({}, env.commands)
    assert.is_not_nil(logged(env):find("<t> never came to " .. MOB, 1, true), logged(env))
  end)

  --[[ What is under the cursor is not always what is being fought. Asked,
       Kevin had the press send nothing there (2026-12-19): what /attack <t>
       does at the mob already fought is untested, and a mash would repeat
       it. Where your own packets say the fight is on another mob the press
       finishes the switch (below); here nothing says which mob it is on. ]]
  it("sends nothing where the cursor is on that mob already", function()
    local assist, env = world()
    env.by_target.t = { id = MOB }
    assert.is_true(assist.press("Zaon"), "nor the /assist, which the game ignores")
    assert.are.same({}, env.injected)
    assert.are.same({}, env.commands)
  end)

  it("attacks where nothing is under the cursor, once it is set", function()
    local assist, env = world()
    env.by_target.t = nil
    assert.is_true(assist.press("Zaon"))
    assert.are.equal(1, #env.injected)
    env.by_target.t = { id = MOB }
    assist.tick()
    assert.are.same({ ATTACK }, env.commands)
  end)

  describe("mashed", function()
    it("sets the cursor once where it is only brought back, too", function()
      local assist, env = world()
      assist.on_action({ actor_id = ME, category = 1, targets = { { id = MOB } } })
      for _ = 1, 3 do
        assert.is_true(assist.press("Zaon"))
        env.now = env.now + 0.1
      end
      assert.are.equal(1, #env.injected)
    end)

    it("sets nothing again for a press made while it waits", function()
      local assist, env = world()
      for _ = 1, 3 do
        assert.is_true(assist.press("Zaon"))
        env.now = env.now + 0.1
      end
      assert.are.equal(1, #env.injected)
    end)

    it("sends nothing more once the cursor is there and the attack has gone", function()
      local assist, env = world()
      assist.press("Zaon")
      env.by_target.t = { id = MOB }
      assist.tick()
      for _ = 1, 5 do
        env.now = env.now + 0.4
        assert.is_true(assist.press("Zaon"))
        assist.tick()
      end
      assert.are.same({ ATTACK }, env.commands)
      assert.are.equal(1, #env.injected)
    end)
  end)

  --[[ The first packet does not always take: in the switch's first live use
       it moved nothing in a second, and the one sent 1.17s later moved the
       cursor in 0.17s (Kevin's log of 2026-12-21). So while the cursor has
       not come the packet is injected again every quarter second, inside the
       same second (Kevin, 2026-12-22: "Yes, retry"). ]]
  describe("while the cursor has not come", function()
    local function at(env, assist, seconds)
      env.now = 100 + seconds
      assist.tick()
    end

    it("sets it again every quarter second", function()
      local assist, env = world()
      assist.press("Zaon")
      at(env, assist, 0.24)
      assert.are.equal(1, #env.injected)
      at(env, assist, 0.25)
      assert.are.equal(2, #env.injected)
      assert.are.equal(env.injected[1].raw, env.injected[2].raw, "the same packet")
      at(env, assist, 0.49)
      assert.are.equal(2, #env.injected)
      at(env, assist, 0.5)
      at(env, assist, 0.75)
      assert.are.equal(4, #env.injected)
      assert.are.same({}, env.commands)
    end)

    it("stops once the cursor reads as that mob, and attacks", function()
      local assist, env = world()
      assist.press("Zaon")
      at(env, assist, 0.25)
      env.by_target.t = { id = MOB }
      at(env, assist, 0.42)
      assert.are.same({ ATTACK }, env.commands)
      at(env, assist, 0.75)
      at(env, assist, 1.5)
      assert.are.equal(2, #env.injected)
    end)

    it("gives up at the second as before, and sets nothing after it", function()
      local assist, env = world()
      assist.press("Zaon")
      for _, seconds in ipairs({ 0.25, 0.5, 0.75, 1.01, 1.25, 1.5 }) do
        at(env, assist, seconds)
      end
      assert.are.equal(4, #env.injected)
      assert.is_not_nil(logged(env):find("<t> never came to " .. MOB, 1, true), logged(env))
      env.by_target.t = { id = MOB }
      assist.tick()
      assert.are.same({}, env.commands)
    end)

    it("keeps its own clock through a mash", function()
      local assist, env = world()
      assist.press("Zaon")
      env.now = 100.125
      assert.is_true(assist.press("Zaon"))
      assert.are.equal(1, #env.injected)
      at(env, assist, 0.25)
      assert.are.equal(2, #env.injected, "a quarter second from the packet, not from the press")
    end)

    it("sets the newer mob again where the assisted player has moved on", function()
      local assist, env = world()
      assist.press("Zaon")
      env.now = 100.25
      env.by_name.Zaon.target_index = SECOND_INDEX
      assist.press("Zaon")
      at(env, assist, 0.49)
      assert.are.equal(2, #env.injected)
      at(env, assist, 0.5)
      assert.are.equal(3, #env.injected)
      assert.are.equal(SECOND, id_at(env.injected[3].raw, 9))
    end)

    it("brings the cursor back the same way, with no attack owed", function()
      local assist, env = world()
      assist.on_action({ actor_id = ME, category = 1, targets = { { id = MOB } } })
      assist.press("Zaon")
      at(env, assist, 0.25)
      assert.are.equal(2, #env.injected)
      env.by_target.t = { id = MOB }
      at(env, assist, 0.3)
      assert.are.same({}, env.commands)
    end)

    it("sets nothing again once the fight is over", function()
      local assist, env = world()
      assist.press("Zaon")
      env.player.status = 0
      at(env, assist, 0.25)
      at(env, assist, 0.5)
      assert.are.equal(1, #env.injected)
    end)

    it("is not thrown by a packet that cannot be injected again", function()
      local assist, env = world()
      assist.press("Zaon")
      env.throwing = "inject"
      assert.has_no.errors(function()
        at(env, assist, 0.25)
      end)
      env.throwing = nil
      env.by_target.t = { id = MOB }
      at(env, assist, 0.3)
      assert.are.same({ ATTACK }, env.commands, "the wait goes on")
    end)

    --[[ Every packet until now went straight after the mob was read as one
         to switch to. One sent a quarter second on needs that answer again:
         the mob may have died meanwhile, and the packet would pull the
         cursor onto its corpse (from review). ]]
    local function given_up_for(change, why)
      local assist, env = world()
      assist.press("Zaon")
      change(env)
      env.log = {}
      at(env, assist, 0.25)
      assert.are.equal(1, #env.injected, why)
      assert.are.same({ "assist: " .. MOB .. " " .. why .. ", <t> left where it is" }, env.log)
      env.by_target.t = { id = MOB }
      at(env, assist, 0.3)
      assert.are.same({}, env.commands, "the attack owed goes with it")
    end

    it("sets nothing again once the mob has fallen", function()
      given_up_for(function(env)
        env.by_index[MOB_INDEX].hpp = 0
      end, "is dead")
    end)

    it("sets nothing again once the client no longer holds the mob", function()
      given_up_for(function(env)
        env.by_index[MOB_INDEX] = nil
      end, "is not in range")
      given_up_for(function(env)
        env.by_index[MOB_INDEX] = monster(SECOND, MOB_INDEX)
      end, "is not in range")
    end)

    it("sets nothing again once the mob cannot be targeted", function()
      given_up_for(function(env)
        env.by_index[MOB_INDEX].valid_target = false
      end, "cannot be targeted")
    end)

    --[[ A frame is never on the dot. Timed from the packet before, each one
         slipped a frame further and the third came due past the point where
         none is sent: a live client would have had two, not three (from
         review). They are timed from the first packet instead. ]]
    it("sends the third a frame late as readily as on the dot", function()
      local assist, env = world()
      assist.press("Zaon")
      at(env, assist, 0.26)
      at(env, assist, 0.52)
      at(env, assist, 0.77)
      assert.are.equal(4, #env.injected)
    end)

    it("sends one, not two, after a frame that ran long", function()
      local assist, env = world()
      assist.press("Zaon")
      at(env, assist, 0.6)
      assert.are.equal(2, #env.injected)
      at(env, assist, 0.61)
      assert.are.equal(2, #env.injected, "the packets a quarter and a half second in are one by now")
      at(env, assist, 0.75)
      assert.are.equal(3, #env.injected)
    end)

    -- The one packet seen to take needed 0.17s: one sent in the wait's last
    -- fifth of a second could move the cursor after the wait was given up,
    -- with no attack to follow it.
    it("leaves the wait's last fifth of a second to the packet before it", function()
      local assist, env = world()
      assist.press("Zaon")
      at(env, assist, 0.25)
      at(env, assist, 0.5)
      at(env, assist, 0.81)
      assert.are.equal(3, #env.injected)
      at(env, assist, 1.01)
      assert.is_not_nil(logged(env):find("<t> never came to " .. MOB, 1, true), logged(env))
    end)

    it("says so where the packet cannot be injected again", function()
      local assist, env = world()
      assist.press("Zaon")
      env.throwing = "inject"
      env.log = {}
      at(env, assist, 0.25)
      assert.are.same({ "assist: the target packet for " .. MOB .. " could not be injected again" }, env.log)
    end)

    -- One that throws has had its quarter second all the same: tried again on
    -- every frame, it would write a line a frame for half a second.
    it("tries a packet that threw again a quarter second on, not on the next frame", function()
      local assist, env = world()
      assist.press("Zaon")
      env.throwing = "inject"
      env.log = {}
      at(env, assist, 0.25)
      at(env, assist, 0.26)
      assert.are.equal(1, #env.log, logged(env))
      at(env, assist, 0.5)
      assert.are.equal(2, #env.log, logged(env))
    end)

    it("counts the attack's wait from the first packet, and says each one after it", function()
      local assist, env = world()
      assist.press("Zaon")
      at(env, assist, 0.25)
      env.by_target.t = { id = MOB }
      at(env, assist, 0.42)
      assert.are.same({
        "assist while engaged: <t> set to " .. MOB,
        "assist: <t> set to " .. MOB .. " again",
        "assist: /attack <t> at " .. MOB .. " after 0.42s",
      }, env.log)
    end)
  end)

  it("follows the assisted player to another mob while it waits", function()
    local assist, env = world()
    assist.press("Zaon")
    env.by_name.Zaon.target_index = SECOND_INDEX
    assert.is_true(assist.press("Zaon"))
    assert.are.equal(2, #env.injected)
    assert.are.equal(SECOND, id_at(env.injected[2].raw, 9))
    env.by_target.t = { id = MOB }
    assist.tick()
    assert.are.same({}, env.commands, "the first mob is no longer the one")
    env.by_target.t = { id = SECOND }
    assist.tick()
    assert.are.same({ ATTACK }, env.commands)
  end)

  it("forgets the first mob's switch where the player is found on a second, under the cursor", function()
    local assist, env = world()
    assist.press("Zaon")
    env.by_name.Zaon.target_index = SECOND_INDEX
    env.by_target.t = { id = SECOND }
    assert.is_true(assist.press("Zaon"))
    env.by_target.t = { id = MOB }
    assist.tick()
    assert.are.same({}, env.commands, "the cursor reaching the first mob late attacks nothing")
  end)

  --[[ /attack <t> at the mob already fought is the one command a press must
       not send: what the game does with it is untested. The cursor says
       nothing of what is being fought - it may be on a party member being
       cured - so the mob is known by your own packets: the one a melee round
       of yours last landed on, or that you last asked to engage or switch
       to. There the press only brings the cursor back (from review). ]]
  describe("at the mob you are fighting", function()
    -- A raw outgoing 0x01A: its target at 0x04 and its category at 0x0A.
    local function targeting(category, target)
      return string.rep("\0", 4)
        .. u32(target)
        .. string.rep("\0", 2)
        .. string.char(category, 0)
        .. string.rep("\0", 4)
    end

    local function swing(actor, target)
      return { actor_id = actor, category = 1, targets = { { id = target } } }
    end

    local function nothing_attacked(assist, env)
      assert.is_true(assist.press("Zaon"))
      assert.are.equal(MOB, id_at(env.injected[#env.injected].raw, 9), "the cursor is brought back")
      env.by_target.t = { id = MOB }
      assist.tick()
      assert.are.same({}, env.commands)
    end

    it("brings the cursor back and attacks nothing, where your last swing landed on it", function()
      local assist, env = world()
      assist.on_action(swing(ME, MOB))
      nothing_attacked(assist, env)
    end)

    it("knows the mob you asked to engage before a swing has landed", function()
      local assist, env = world()
      assist.on_outgoing(0x01A, targeting(2, MOB))
      nothing_attacked(assist, env)
    end)

    it("knows the mob you asked to switch to", function()
      local assist, env = world()
      assist.on_action(swing(ME, SECOND))
      assist.on_outgoing(0x01A, targeting(15, MOB))
      nothing_attacked(assist, env)
    end)

    it("follows your swings from one mob to the next", function()
      local assist, env = world()
      assist.on_action(swing(ME, MOB))
      assist.on_action(swing(ME, SECOND))
      assist.press("Zaon")
      env.by_target.t = { id = MOB }
      assist.tick()
      assert.are.same({ ATTACK }, env.commands, "the fight is on the second mob, and theirs is the first")
    end)

    it("brings the cursor back, and no more, once its own switch has gone", function()
      local assist, env = world()
      assist.press("Zaon")
      env.by_target.t = { id = MOB }
      assist.tick()
      assist.on_outgoing(0x01A, targeting(15, MOB))
      env.by_target.t = { id = ELSEWHERE }
      assert.is_true(assist.press("Zaon"))
      env.by_target.t = { id = MOB }
      assist.tick()
      assert.are.same({ ATTACK }, env.commands, "the one switch")
      assert.are.equal(2, #env.injected)
    end)

    it("forgets the mob when the fight ends", function()
      local assist, env = world()
      assist.on_action(swing(ME, MOB))
      assist.on_status(0)
      assist.on_status(1)
      assist.press("Zaon")
      env.by_target.t = { id = MOB }
      assist.tick()
      assert.are.same({ ATTACK }, env.commands, "a new fight, and nothing yet says on whom")
    end)

    it("keeps the mob through a status that is still a fight", function()
      local assist, env = world()
      assist.on_action(swing(ME, MOB))
      assist.on_status(1)
      nothing_attacked(assist, env)
    end)

    it("is not told by anyone else's swing, nor by anything but a melee round", function()
      local assist, env = world()
      assist.on_action(swing(ZAON, MOB))
      local weaponskill = swing(ME, MOB)
      weaponskill.category = 3
      assist.on_action(weaponskill)
      assist.press("Zaon")
      env.by_target.t = { id = MOB }
      assist.tick()
      assert.are.same({ ATTACK }, env.commands)
    end)

    it("is not told by a packet that targets nothing to fight", function()
      local assist, env = world()
      assist.on_outgoing(0x01A, targeting(12, MOB))
      assist.on_outgoing(0x01A, targeting(7, MOB))
      assist.on_outgoing(0x037, targeting(2, MOB))
      assist.press("Zaon")
      env.by_target.t = { id = MOB }
      assist.tick()
      assert.are.same({ ATTACK }, env.commands, "an assist, a weaponskill and an item use name no fight")
    end)

    it("passes by a packet cut short, a swing at nobody and no packet at all", function()
      local assist = world()
      assert.has_no.errors(function()
        assist.on_outgoing(0x01A, targeting(2, MOB):sub(1, 10))
        assist.on_outgoing(0x01A, nil)
        assist.on_action({ actor_id = ME, category = 1, targets = {} })
        assist.on_action({ actor_id = ME, category = 1 })
        assist.on_action(nil)
      end)
    end)

    --[[ A raw incoming 0x029: its actor at 0x04, whom it is about at 0x08 and
         its message at 0x18. The game moves the fight itself after a kill,
         and says so in message 234; 4 and 5 are its answer to a melee round
         whose mob is too far or out of sight. Each named the mob Kevin was on
         in a live client (2026-11-22 and 11-24). ]]
    local function message(actor, about, number)
      return string.rep("\0", 4)
        .. u32(actor)
        .. u32(about)
        .. string.rep("\0", 12)
        .. string.char(number % 256, math.floor(number / 256))
        .. string.rep("\0", 2)
    end

    it("knows the mob the game auto-targets you to, before a swing lands on it", function()
      local assist, env = world()
      assist.on_action(swing(ME, SECOND))
      assist.on_message(message(ME, MOB, 234))
      nothing_attacked(assist, env)
    end)

    it("knows the mob the game calls out of range, or out of sight", function()
      for _, number in ipairs({ 4, 5 }) do
        local assist, env = world()
        assist.on_message(message(ME, MOB, number))
        nothing_attacked(assist, env)
      end
    end)

    it("reads a message's number without its top bit, as the queue does", function()
      local assist, env = world()
      assist.on_message(message(ME, MOB, 234 + 32768))
      nothing_attacked(assist, env)
    end)

    it("is not told by a message about someone else's fight, nor by any other message", function()
      local assist, env = world()
      assist.on_message(message(ZAON, MOB, 234))
      assist.on_message(message(ME, MOB, 6))
      assist.press("Zaon")
      env.by_target.t = { id = MOB }
      assist.tick()
      assert.are.same({ ATTACK }, env.commands)
    end)

    it("passes by a message cut short, and none at all", function()
      local assist = world()
      assert.has_no.errors(function()
        assist.on_message(message(ME, MOB, 234):sub(1, 24))
        assist.on_message(nil)
      end)
    end)

    it("sends no attack where the fight has come to that mob while the cursor was on its way", function()
      local assist, env = world()
      assist.press("Zaon")
      assist.on_message(message(ME, MOB, 234))
      env.log = {}
      env.by_target.t = { id = MOB }
      assist.tick()
      assert.are.same({}, env.commands)
      assert.are.same({ "assist: " .. MOB .. " is the mob already fought, no /attack <t>" }, env.log)
    end)

    -- A fight is with a monster, whose id is never under 0x01000000: a
    -- message that named a player would say nothing of the fight.
    it("is not told a fight by a message, a swing or a packet that names a player", function()
      local assist, env = world()
      assist.on_action(swing(ME, MOB))
      assist.on_message(message(ME, ZAON, 4))
      assist.on_action(swing(ME, ZAON))
      assist.on_outgoing(0x01A, targeting(2, ZAON))
      nothing_attacked(assist, env)
    end)

    --[[ With the cursor on their mob already nothing was sent, the addon not
         knowing whether that was the mob being fought. It knows now, so
         where the fight is on another mob - a switch the game refused for
         range - the press finishes the switch (Kevin, 2026-12-20: "Yes,
         finish it"). On their mob, or with nothing known, it still sends
         nothing. ]]
    describe("with the cursor on their mob already", function()
      local function on_their_mob(fought)
        local assist, env = world()
        if fought ~= nil then
          assist.on_action(swing(ME, fought))
        end
        env.by_target.t = { id = MOB }
        return assist, env
      end

      it("finishes the switch where your fight is on another mob", function()
        local assist, env = on_their_mob(SECOND)
        assert.is_true(assist.press("Zaon"))
        assert.are.same({ ATTACK }, env.commands)
        assert.are.same({}, env.injected)
      end)

      it("sends nothing where your fight is on that mob", function()
        local assist, env = on_their_mob(MOB)
        assert.is_true(assist.press("Zaon"))
        assert.are.same({}, env.commands)
      end)

      it("sends nothing where nothing says which mob your fight is on", function()
        local assist, env = on_their_mob(nil)
        assert.is_true(assist.press("Zaon"))
        assert.are.same({}, env.commands)
      end)

      it("finishes it no more than once a second, however it is mashed", function()
        local assist, env = on_their_mob(SECOND)
        for _ = 1, 4 do
          assert.is_true(assist.press("Zaon"))
          env.now = env.now + 0.3
        end
        assert.are.same({ ATTACK }, env.commands, "four presses in 0.9s")
        env.now = env.now + 0.1
        assist.press("Zaon")
        assert.are.same({ ATTACK, ATTACK }, env.commands, "the game having said nothing of the first")
      end)

      it("sends nothing more once its own switch has left", function()
        local assist, env = on_their_mob(SECOND)
        assist.press("Zaon")
        assist.on_outgoing(0x01A, targeting(15, MOB))
        env.now = env.now + 2
        assert.is_true(assist.press("Zaon"))
        assert.are.same({ ATTACK }, env.commands)
      end)

      it("does not attack again within a second of the attack a set cursor was owed", function()
        local assist, env = world()
        assist.on_action(swing(ME, SECOND))
        assist.press("Zaon")
        env.by_target.t = { id = MOB }
        assist.tick()
        env.now = env.now + 0.3
        assert.is_true(assist.press("Zaon"))
        assert.are.same({ ATTACK }, env.commands)
      end)

      it("says which mob the fight was on", function()
        local assist, env = on_their_mob(SECOND)
        assist.press("Zaon")
        assert.are.same({
          "assist while engaged: " .. MOB .. " is under <t>, the fight is on " .. SECOND,
          "assist: /attack <t> at " .. MOB,
        }, env.log)
      end)

      it("says a press swallowed for the attack just sent", function()
        local assist, env = on_their_mob(SECOND)
        assist.press("Zaon")
        env.log = {}
        assist.press("Zaon")
        assert.are.same({ "assist while engaged: " .. MOB .. " again, nothing sent" }, env.log)
      end)
    end)

    it("says so in the debug log", function()
      local assist, env = world()
      assist.on_action(swing(ME, MOB))
      assist.press("Zaon")
      assert.are.same({ "assist while engaged: <t> set to " .. MOB .. ", the mob already fought" }, env.log)
    end)
  end)

  --[[ A press that cannot switch leaves the game's /assist to go, and with
       it must go the attack an earlier press was owed: the cursor reaching
       that first mob late would otherwise attack it (from review). ]]
  it("forgets an attack owed where a later press finds no mob to switch to", function()
    local assist, env = world()
    assist.press("Zaon")
    env.by_name = {}
    assert.is_false(assist.press("Zaon"))
    env.by_target.t = { id = MOB }
    assist.tick()
    assert.are.same({}, env.commands)
  end)

  it("forgets an attack owed where a later press cannot set the cursor", function()
    local assist, env = world()
    assist.press("Zaon")
    env.by_name.Zaon.target_index = SECOND_INDEX
    env.throwing = "inject"
    assert.is_false(assist.press("Zaon"))
    env.by_target.t = { id = MOB }
    assist.tick()
    assert.are.same({}, env.commands)
  end)

  it("drops the switch where the fight ends before the cursor moves", function()
    local assist, env = world()
    assist.press("Zaon")
    env.player.status = 0
    env.by_target.t = { id = MOB }
    assist.tick()
    env.player.status = 1
    assist.tick()
    assert.are.same({}, env.commands, "an /attack <t> while idle would start a fight")
  end)

  describe("whom it reads", function()
    it("is the name as the game writes one, however it was typed", function()
      local assist, env = world()
      assert.is_true(assist.press("zaON"))
      assert.are.same({ "Zaon" }, env.asked_names)
    end)

    it("is asked as it was typed where the game's spelling finds nobody", function()
      local assist, env = world()
      env.by_name = { ["AAEV"] = env.by_name.Zaon }
      assert.is_true(assist.press("AAEV"))
      assert.are.same({ "Aaev", "AAEV" }, env.asked_names)
    end)

    it("is a target word's own mob", function()
      local assist, env = world()
      env.by_target.p1 = env.by_name.Zaon
      assert.is_true(assist.press("<P1>"))
      assert.are.same({}, env.asked_names)
      assert.are.equal(MOB, id_at(env.injected[1].raw, 9))
    end)
  end)

  --[[ Nothing to switch to: the press goes to the game as it always did, which
       ignores it while engaged, and debug says why. ]]
  describe("with no mob to read", function()
    local function left_alone(change, why)
      local assist, env = world()
      change(env)
      assert.is_false(assist.press("Zaon"))
      assert.are.same({}, env.injected)
      assert.are.same({}, env.commands)
      assert.are.same({ "assist while engaged: " .. why .. ", sent as it is" }, env.log)
    end

    it("leaves a player the client does not hold", function()
      left_alone(function(env)
        env.by_name = {}
      end, "Zaon is not in range")
    end)

    it("leaves one that is no player, whose target the client does not keep", function()
      left_alone(function(env)
        env.by_name.Zaon.is_npc = true
      end, "Zaon is no player")
    end)

    it("leaves a player with no target", function()
      left_alone(function(env)
        env.by_name.Zaon.target_index = 0
      end, "Zaon has no target")
      left_alone(function(env)
        env.by_name.Zaon.target_index = nil
      end, "Zaon has no target")
    end)

    it("leaves a target the client does not hold", function()
      left_alone(function(env)
        env.by_index = {}
      end, "Zaon's target is not in range")
    end)

    it("leaves a target that is no monster", function()
      left_alone(function(env)
        env.by_index[MOB_INDEX].spawn_type = 1
      end, "Zaon's target is no monster")
    end)

    it("leaves a target that has fallen", function()
      left_alone(function(env)
        env.by_index[MOB_INDEX].hpp = 0
      end, "Zaon's target is dead")
    end)

    it("leaves a target that cannot be targeted", function()
      left_alone(function(env)
        env.by_index[MOB_INDEX].valid_target = false
      end, "Zaon's target cannot be targeted")
    end)

    --[[ The assisted player's cursor may be on a mob nobody is fighting - a
         tank looking at the next one - and attacking it would start that
         pull. Only a mob your own party or alliance has claimed is switched
         to (Kevin, 2026-12-19: "Only my party's mob"). ]]
    it("leaves a mob nobody has claimed", function()
      left_alone(function(env)
        env.by_index[MOB_INDEX].claim_id = 0
      end, "Zaon's target is unclaimed")
      left_alone(function(env)
        env.by_index[MOB_INDEX].claim_id = nil
      end, "Zaon's target is unclaimed")
    end)

    it("leaves a mob another party has claimed", function()
      left_alone(function(env)
        env.by_index[MOB_INDEX].claim_id = 4242
      end, "Zaon's target is not your party's")
    end)

    it("leaves a mob a party member claimed where the party cannot be read", function()
      left_alone(function(env)
        env.throwing = "party"
      end, "Zaon's target is not your party's")
    end)

    it("leaves a mob claimed by a member the client holds no mob for", function()
      left_alone(function(env)
        env.party.p1 = { name = "Zaon" }
      end, "Zaon's target is not your party's")
    end)

    it("leaves a target word with nothing under it", function()
      local assist, env = world()
      assert.is_false(assist.press("<p1>"))
      assert.are.same({ "assist while engaged: <p1> is not in range, sent as it is" }, env.log)
    end)

    it("leaves one whose read throws, as a read that names nothing", function()
      local assist, env = world()
      env.throwing = "name"
      assert.is_false(assist.press("Zaon"))
      assert.are.same({ "assist while engaged: Zaon is not in range, sent as it is" }, env.log)
    end)
  end)

  describe("whose claim it takes", function()
    it("takes a mob you have claimed yourself, whatever the party reads as", function()
      local assist, env = world()
      env.by_index[MOB_INDEX].claim_id = ME
      env.throwing = "party"
      assert.is_true(assist.press("Zaon"))
      assert.are.equal(1, #env.injected)
    end)

    it("takes a mob a member of either alliance party has claimed", function()
      for _, key in ipairs({ "a10", "a15", "a20", "a25", "p5" }) do
        local assist, env = world()
        env.party[key] = { name = "Ally", mob = { id = 3003 } }
        env.by_index[MOB_INDEX].claim_id = 3003
        assert.is_true(assist.press("Zaon"), key)
        assert.are.equal(1, #env.injected, key)
      end
    end)
  end)

  --[[ The packet's field names are the library's, and one it does not know is
       silently a zero: a packet that would clear the cursor. Only a packet
       seen to carry both ids where the game's own does is injected. ]]
  describe("the packet", function()
    local function refused(packet)
      local assist, env = world()
      env.packet = packet
      assert.is_false(assist.press("Zaon"))
      assert.are.same({}, env.injected)
      assert.are.same({}, env.commands)
      assert.are.same({ "assist while engaged: no target packet for " .. MOB .. ", sent as it is" }, env.log)
    end

    it("is not injected where it does not carry the mob", function()
      refused(function(player, _, index)
        return target_packet(player, 0, index)
      end)
    end)

    it("is not injected where it does not carry you", function()
      refused(function(_, target, index)
        return target_packet(0, target, index)
      end)
    end)

    it("is not injected where it is too short to hold them", function()
      refused(function()
        return string.char(0x58, 0x08, 0, 0)
      end)
    end)

    it("is not injected where the library cannot build it", function()
      refused(function()
        error("packet not recognized")
      end)
      refused(function()
        return nil
      end)
    end)

    it("says so where the built packet cannot be injected", function()
      local assist, env = world()
      env.throwing = "inject"
      assert.is_false(assist.press("Zaon"))
      assert.are.same({
        "assist while engaged: the target packet for " .. MOB .. " could not be injected, sent as it is",
      }, env.log)
    end)

    it("leaves the press as it was where nothing can build one", function()
      local assist, env = world({ no_packet = true })
      assert.is_false(assist.press("Zaon"))
      assert.are.same({}, env.log, "without the packets library an engaged press is the old press")
      assert.are.same({}, env.asked_names)
    end)
  end)

  it("answers a press with no player to read as not engaged", function()
    local assist, env = world()
    env.player = nil
    assert.is_false(assist.press("Zaon"))
    assert.are.same({}, env.log)
  end)

  it("takes a cursor that cannot be read for one that has not moved", function()
    local assist, env = world()
    assist.press("Zaon")
    env.throwing = "target"
    assert.has_no.errors(function()
      assist.tick()
    end)
    assert.are.same({}, env.commands)
  end)

  describe("in the debug log", function()
    it("says the cursor was set, and the attack with how long the cursor took", function()
      local assist, env = world()
      assist.press("Zaon")
      env.now = env.now + 0.05
      env.by_target.t = { id = MOB }
      assist.tick()
      assert.are.same({
        "assist while engaged: <t> set to " .. MOB,
        "assist: /attack <t> at " .. MOB .. " after 0.05s",
      }, env.log)
    end)

    it("says the mob was under the cursor already", function()
      local assist, env = world()
      env.by_target.t = { id = MOB }
      assist.press("Zaon")
      assert.are.same({ "assist while engaged: " .. MOB .. " is under <t>, nothing sent" }, env.log)
    end)

    it("says a press made while the cursor is on its way", function()
      local assist, env = world()
      assist.press("Zaon")
      env.log = {}
      assist.press("Zaon")
      assert.are.same({ "assist while engaged: " .. MOB .. " again, nothing sent" }, env.log)
    end)

    it("says the fight ended under a switch", function()
      local assist, env = world()
      assist.press("Zaon")
      env.log = {}
      env.player.status = 0
      assist.tick()
      assert.are.same({ "assist: no longer engaged, " .. MOB .. " left" }, env.log)
    end)
  end)
end)
