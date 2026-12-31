local new_wsgate = require("lib/actionbar/wsgate")

describe("the weaponskill range gate", function()
  local BLADE = { type = "ws", action = "Savage Blade", target = "t" }
  local SALUTE = { type = "ws", action = "Leaden Salute", target = "t" }
  -- A weaponskill bound with no target, which the game aims at <t>.
  local UNAIMED = { type = "ws", action = "Savage Blade" }
  local ME, SOMEONE = 777, 888
  local MOB, OTHER = 17000001, 17000002

  --[[ A gate over a client that holds MOB `yalms` off. The mob table gives the
       square of a distance; the weaponskill resource gives a melee one's range
       as 2 and who it can be aimed at as a bitfield, 1 being yourself and 32
       an enemy. `selected` is what <t> holds. ]]
  local function world(yalms)
    local env = {
      now = 100,
      config = {},
      chat = {},
      selected = nil,
      skills = {
        ["Savage Blade"] = { range = 2, targets = 32 },
        ["Leaden Salute"] = { range = 12, targets = 32 },
        ["Myrkr"] = { range = 2, targets = 1 },
      },
      mobs = {
        [MOB] = { id = MOB, name = "Biune Umbril", distance = (yalms or 3) ^ 2 },
        [OTHER] = { id = OTHER, name = "Nostos Crab", distance = 20 ^ 2 },
      },
    }
    local gate = new_wsgate({
      now = function()
        return env.now
      end,
      config = function()
        return env.config
      end,
      get_player = function()
        return { id = ME }
      end,
      get_mob_by_id = function(id)
        return env.mobs[id]
      end,
      current_target = function()
        return env.selected
      end,
      weaponskill = function(action)
        return env.skills[action]
      end,
      say = function(line)
        env.chat[#env.chat + 1] = line
      end,
    })
    return gate, env
  end

  -- A melee round at a mob, as the entry point's parse of a 0x028 gives one.
  local function round_at(target, actor)
    return { category = 1, actor_id = actor or ME, targets = { { id = target } } }
  end

  describe("its range", function()
    it("is ten yalms as shipped", function()
      local gate = world()
      assert.are.equal(10, gate.range())
    end)

    it("is what core's config says", function()
      local gate, env = world()
      env.config.wsgate = 14.5
      assert.are.equal(14.5, gate.range())
    end)

    it("is zero where it is switched off", function()
      local gate, env = world()
      env.config.wsgate = 0
      assert.are.equal(0, gate.range())
    end)

    it("is the shipped one where a hand edit has broken it", function()
      for _, broken in ipairs({ "far", -1, 0 / 0, math.huge, true }) do
        local gate, env = world()
        env.config.wsgate = broken
        assert.are.equal(10, gate.range(), tostring(broken))
      end
    end)

    -- The gate removed on 2026-10-16 kept a table under the same key, and
    -- nothing migrates: a file that still holds it holds no range.
    it("is the shipped one where core.lua still holds the first gate's block", function()
      local gate, env = world()
      env.config.wsgate = { enabled = true, melee_range = 4, size_pivot = 1.3 }
      assert.are.equal(10, gate.range())
    end)

    it("is the shipped one where core's config cannot be read", function()
      local gate = new_wsgate({})
      assert.are.equal(10, gate.range())
    end)
  end)

  describe("a weaponskill at a target inside the range", function()
    it("goes, and nothing is said", function()
      local gate, env = world(9.9)
      assert.is_nil(gate.refuse(BLADE, MOB))
      assert.are.same({}, env.chat)
    end)

    -- The range is the furthest distance that still goes: the number seen
    -- working on the target bar is the number to type.
    it("goes at exactly the range", function()
      local gate, env = world(10)
      assert.is_nil(gate.refuse(BLADE, MOB))
      assert.are.same({}, env.chat)
    end)
  end)

  -- Both lines print the distance as the target bar does, to two places.
  describe("a weaponskill at a target past the range", function()
    it("is refused, with the target and its distance for the debug log", function()
      local gate = world(12)
      assert.are.equal("out of range (17000001 is 12.00 yalms off, wsgate 10)", gate.refuse(BLADE, MOB))
    end)

    it("says in chat what was cancelled, at whom and how far off", function()
      local gate, env = world(12)
      gate.refuse(BLADE, MOB)
      assert.are.same({ "Savage Blade cancelled - Biune Umbril is 12.00 yalms away (wsgate 10)" }, env.chat)
    end)

    it("is measured by the range in force", function()
      local gate, env = world(12)
      env.config.wsgate = 15
      assert.is_nil(gate.refuse(BLADE, MOB))
      env.mobs[MOB].distance = 15.1 ^ 2
      assert.are.equal("out of range (17000001 is 15.10 yalms off, wsgate 15)", gate.refuse(BLADE, MOB))
    end)

    it("calls a mob the client does not name the target", function()
      local gate, env = world(12)
      env.mobs[MOB].name = nil
      gate.refuse(BLADE, MOB)
      assert.are.same({ "Savage Blade cancelled - the target is 12.00 yalms away (wsgate 10)" }, env.chat)
    end)
  end)

  -- A mash is about five taps a second: one line for a target, not five.
  describe("the chat line through a mash", function()
    it("is said once for one target, and each tap is still refused", function()
      local gate, env = world(12)
      for _ = 1, 3 do
        assert.is_not_nil(gate.refuse(BLADE, MOB))
      end
      assert.are.equal(1, #env.chat)
    end)

    it("is said again for another target", function()
      local gate, env = world(12)
      gate.refuse(BLADE, MOB)
      gate.refuse(BLADE, OTHER)
      assert.are.equal(2, #env.chat)
      assert.is_not_nil(env.chat[2]:find("Nostos Crab is 20.00 yalms away", 1, true))
    end)

    it("is said again once a weaponskill has gone through", function()
      local gate, env = world(12)
      gate.refuse(BLADE, MOB)
      env.now = 101
      env.mobs[MOB].distance = 4 ^ 2
      assert.is_nil(gate.refuse(BLADE, MOB))
      env.mobs[MOB].distance = 12 ^ 2
      gate.refuse(BLADE, MOB)
      assert.are.equal(2, #env.chat)
    end)

    it("is not said again for what is no weaponskill in between", function()
      local gate, env = world(12)
      gate.refuse(BLADE, MOB)
      gate.refuse({ type = "ma", action = "Cure", target = "t" }, MOB)
      gate.refuse(BLADE, MOB)
      assert.are.equal(1, #env.chat)
    end)

    it("is not said again for the same target after a pause", function()
      local gate, env = world(12)
      gate.refuse(BLADE, MOB)
      env.now = 103
      assert.are.equal("out of range (17000001 is 12.00 yalms off, wsgate 10)", gate.refuse(BLADE, MOB))
      assert.are.equal(1, #env.chat)
    end)
  end)

  --[[ Judged on distance alone, a mash kept up while the mob comes nearer
       fires the moment it is inside the range, which for an ordinary mob is
       still out of reach: the taps ran on for seconds after most of the
       twelve weaponskills lost that way in Kevin's log of 2026-12-28 to
       12-30. So the mash stays cancelled at that mob until one of your melee
       rounds lands on it, which says it is in reach, or the taps stop for
       half a second (Kevin, 2026-12-30: "Until a hit or a pause"). ]]
  describe("a mash the gate has cancelled", function()
    -- A gate that has just cancelled a tap at MOB, which is then `yalms` off.
    local function cancelled(yalms)
      local gate, env = world(12)
      gate.refuse(BLADE, MOB)
      env.mobs[MOB].distance = (yalms or 6) ^ 2
      return gate, env
    end

    it("stays cancelled at that mob though it has come inside the range", function()
      local gate, env = cancelled()
      env.now = 100.2
      assert.are.equal("out of range earlier in this mash (17000001 is 6.00 yalms off now)", gate.refuse(BLADE, MOB))
      assert.are.equal(1, #env.chat)
    end)

    it("stays cancelled for as long as each tap follows the last inside half a second", function()
      local gate, env = cancelled()
      for _, at in ipairs({ 100.3, 100.7, 101.1, 101.5 }) do
        env.now = at
        assert.is_not_nil(gate.refuse(BLADE, MOB), tostring(at))
      end
    end)

    it("is judged afresh after a pause of half a second", function()
      local gate, env = cancelled()
      env.now = 100.5
      assert.is_nil(gate.refuse(BLADE, MOB))
    end)

    it("stays cancelled for another melee weaponskill at that mob", function()
      local gate, env = cancelled()
      env.skills["Black Halo"] = { range = 2, targets = 32 }
      env.now = 100.2
      assert.is_not_nil(gate.refuse({ type = "ws", action = "Black Halo", target = "t" }, MOB))
    end)

    it("ends when one of your melee rounds lands on that mob", function()
      local gate, env = cancelled()
      gate.on_action(round_at(MOB))
      env.now = 100.2
      assert.is_nil(gate.refuse(BLADE, MOB))
    end)

    it("does not end on a round of yours at another mob", function()
      local gate, env = cancelled()
      gate.on_action(round_at(OTHER))
      env.now = 100.2
      assert.is_not_nil(gate.refuse(BLADE, MOB))
    end)

    it("does not end on someone else's round at that mob", function()
      local gate, env = cancelled()
      gate.on_action(round_at(MOB, SOMEONE))
      env.now = 100.2
      assert.is_not_nil(gate.refuse(BLADE, MOB))
    end)

    it("does not end on anything but a melee round", function()
      local gate, env = cancelled()
      local finish = round_at(MOB)
      finish.category = 3
      gate.on_action(finish)
      env.now = 100.2
      assert.is_not_nil(gate.refuse(BLADE, MOB))
    end)

    it("is left alone by an action the parse could not read", function()
      local gate, env = cancelled()
      gate.on_action(nil)
      gate.on_action({ category = 1, actor_id = ME })
      gate.on_action({ category = 1, actor_id = ME, targets = { false } })
      env.now = 100.2
      assert.is_not_nil(gate.refuse(BLADE, MOB))
    end)

    it("is not carried to another target", function()
      local gate, env = cancelled()
      env.mobs[OTHER].distance = 4 ^ 2
      env.now = 100.2
      assert.is_nil(gate.refuse(BLADE, OTHER))
    end)

    it("ends with a weaponskill that goes through", function()
      local gate, env = cancelled()
      env.mobs[OTHER].distance = 4 ^ 2
      env.now = 100.2
      gate.refuse(BLADE, OTHER)
      env.now = 100.4
      assert.is_nil(gate.refuse(BLADE, MOB))
    end)

    it("ends where the gate is switched off", function()
      local gate, env = cancelled()
      env.config.wsgate = 0
      env.now = 100.2
      assert.is_nil(gate.refuse(BLADE, MOB))
    end)

    -- Ignorance is never a refusal, here as everywhere.
    it("ends where the client can no longer say how far off the mob is", function()
      local gate, env = cancelled()
      env.mobs[MOB] = nil
      env.now = 100.2
      assert.is_nil(gate.refuse(BLADE, MOB))
    end)

    it("is not kept at all with no clock to tell a mash by", function()
      local env = { mob = { id = MOB, distance = 12 ^ 2 } }
      local gate = new_wsgate({
        get_mob_by_id = function()
          return env.mob
        end,
        weaponskill = function()
          return { range = 2, targets = 32 }
        end,
        say = function() end,
      })
      assert.is_not_nil(gate.refuse(BLADE, MOB))
      env.mob.distance = 6 ^ 2
      assert.is_nil(gate.refuse(BLADE, MOB))
    end)
  end)

  --[[ The binder's default row binds no target, and the game aims such a
       weaponskill at <t>: nothing was pinned at the press, so the gate reads
       what <t> holds itself (Kevin, 2026-12-30: "Measure <t>"). ]]
  describe("a weaponskill bound with no target", function()
    it("is measured against what <t> holds", function()
      local gate, env = world(12)
      env.selected = MOB
      assert.are.equal("out of range (17000001 is 12.00 yalms off, wsgate 10)", gate.refuse(UNAIMED, nil))
      assert.are.same({ "Savage Blade cancelled - Biune Umbril is 12.00 yalms away (wsgate 10)" }, env.chat)
    end)

    it("goes where <t> holds a mob inside the range", function()
      local gate, env = world(9)
      env.selected = MOB
      assert.is_nil(gate.refuse(UNAIMED, nil))
    end)

    it("goes with nothing under <t>", function()
      local gate, env = world(50)
      assert.is_nil(gate.refuse(UNAIMED, nil))
      assert.are.same({}, env.chat)
    end)

    it("goes where the read of <t> throws", function()
      local gate = new_wsgate({
        current_target = function()
          error("no such target")
        end,
        get_mob_by_id = function()
          return { id = MOB, distance = 50 ^ 2 }
        end,
        weaponskill = function()
          return { range = 2, targets = 32 }
        end,
        say = function() end,
      })
      assert.is_nil(gate.refuse(UNAIMED, nil))
    end)

    it("stays cancelled through a mash as one bound to <t> does", function()
      local gate, env = world(12)
      env.selected = MOB
      gate.refuse(UNAIMED, nil)
      env.mobs[MOB].distance = 6 ^ 2
      env.now = 100.2
      assert.is_not_nil(gate.refuse(UNAIMED, nil))
    end)

    -- <ft> and a party member's word name somebody, though nothing pins them:
    -- <t> says nothing of where such a press is going.
    it("is not measured against <t> where its own target could not be pinned", function()
      local gate, env = world(50)
      env.selected = MOB
      assert.is_nil(gate.refuse({ type = "ws", action = "Savage Blade", target = "ft" }, nil))
      assert.are.same({}, env.chat)
    end)
  end)

  describe("what it does not measure", function()
    it("is anything but a weaponskill", function()
      local gate, env = world(50)
      assert.is_nil(gate.refuse({ type = "ma", action = "Cure", target = "t" }, MOB))
      assert.is_nil(gate.refuse({ type = "ja", action = "Provoke", target = "t" }, MOB))
      assert.are.same({}, env.chat)
    end)

    -- Only a melee weaponskill is one whose target must be at hand: a bow's, a
    -- gun's and the few thrown from further (Mistral Axe, Cyclone) carry a
    -- longer range in the resources.
    it("is a weaponskill the resources give more than melee's range", function()
      local gate, env = world(20)
      assert.is_nil(gate.refuse(SALUTE, MOB))
      assert.are.same({}, env.chat)
    end)

    --[[ Starlight, Moonlight, Dagan and Myrkr carry a melee one's range and
         are aimed at yourself: how far off the mob under <t> is says nothing
         of them. `targets` is a bitfield in the raw data and a set of names
         from the resources library. ]]
    it("is a weaponskill aimed at yourself alone, in either shape the resources give", function()
      local gate, env = world(50)
      env.selected = MOB
      for _, targets in ipairs({ 1, { Self = true } }) do
        env.skills["Myrkr"].targets = targets
        assert.is_nil(gate.refuse({ type = "ws", action = "Myrkr", target = "t" }, MOB), type(targets))
        assert.is_nil(gate.refuse({ type = "ws", action = "Myrkr" }, nil), type(targets))
      end
      assert.are.same({}, env.chat)
    end)

    it("still measures one aimed at an enemy, in either shape", function()
      for _, targets in ipairs({ 32, { Enemy = true }, { Self = true, Enemy = true }, 33 }) do
        local gate, env = world(12)
        env.skills["Savage Blade"].targets = targets
        assert.is_not_nil(gate.refuse(BLADE, MOB), type(targets))
      end
    end)

    it("still measures one whose targets the resources do not give", function()
      local gate, env = world(12)
      env.skills["Savage Blade"].targets = nil
      assert.is_not_nil(gate.refuse(BLADE, MOB))
    end)

    it("is a weaponskill the resources cannot place", function()
      local gate, env = world(20)
      assert.is_nil(gate.refuse({ type = "ws", action = "Unheard Of", target = "t" }, MOB))
      assert.are.same({}, env.chat)
    end)

    it("is any weaponskill while it is switched off", function()
      local gate, env = world(50)
      env.config.wsgate = 0
      assert.is_nil(gate.refuse(BLADE, MOB))
      assert.are.same({}, env.chat)
    end)
  end)

  -- Ignorance is never a refusal: a guard that is missing beats a dead button.
  describe("what the client cannot say", function()
    it("lets the press go where nothing says who it is aimed at", function()
      local gate, env = world(50)
      assert.is_nil(gate.refuse(BLADE, nil))
      assert.are.same({}, env.chat)
    end)

    it("lets it go where the client holds no such mob", function()
      local gate = world(50)
      assert.is_nil(gate.refuse(BLADE, 99))
    end)

    it("lets it go where the mob carries no distance, or a broken one", function()
      for _, broken in ipairs({ false, "far", -4, 0 / 0 }) do
        local gate, env = world(50)
        env.mobs[MOB].distance = broken or nil
        assert.is_nil(gate.refuse(BLADE, MOB), tostring(broken))
      end
    end)

    it("lets it go where the read throws", function()
      local gate = new_wsgate({
        get_mob_by_id = function()
          error("no such mob")
        end,
        weaponskill = function()
          return { range = 2, targets = 32 }
        end,
        say = function() end,
      })
      assert.is_nil(gate.refuse(BLADE, MOB))
    end)

    it("lets it go where there is nothing to read a mob with", function()
      local gate = new_wsgate({
        weaponskill = function()
          return { range = 2, targets = 32 }
        end,
        say = function() end,
      })
      assert.is_nil(gate.refuse(BLADE, MOB))
    end)
  end)

  -- What the queue's debug log writes beside a weaponskill that leaves, and
  -- beside one the game calls too far away (Kevin, 2026-12-30).
  describe("the distance it reads for the debug log", function()
    it("is the mob's, in yalms", function()
      local gate = world(12)
      assert.are.equal(12, gate.distance(MOB))
    end)

    it("is nothing where the client cannot say", function()
      local gate, env = world(12)
      env.mobs[MOB].distance = nil
      assert.is_nil(gate.distance(MOB))
      assert.is_nil(gate.distance(99))
      assert.is_nil(gate.distance(nil))
    end)
  end)
end)
