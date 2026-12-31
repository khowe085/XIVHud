--[[
Copyright © 2026, Azureblood2
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above copyright
      notice, this list of conditions and the following disclaimer in the
      documentation and/or other materials provided with the distribution.
    * Neither the name of XIVHud nor the
      names of its contributors may be used to endorse or promote products
      derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL Azureblood2 BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
]]

--[[ The weaponskill range gate: a melee weaponskill aimed at a target too far
     off to be the one meant is not sent, and chat says why (Kevin,
     2026-12-28). A mash of the slot outlives its target: the mob dies, the
     game picks the next, and the tap that follows is aimed at that one from
     wherever you stand. Out of reach a weaponskill goes all the same and its
     TP with it: twelve in his log of 2026-12-28 to 12-30, each called too far
     away within a second and a half of leaving.

     It is NOT a test of reach. The gate removed on 2026-10-16 tried to be
     one, at 4 yalms and a term for the mob's size, and misjudged some
     monsters' hitboxes. This is ONE flat distance, the one the target bar
     prints, and a generous one: 10 yalms, where the furthest a weaponskill
     landed from in that gate's five readings was 9, on a mob of size 6.3. So
     a target 5 to 10 yalms off still takes the weaponskill and its TP.

     A MASH IT HAS CANCELLED STAYS CANCELLED at that mob (Kevin, 2026-12-30:
     "Until a hit or a pause"). Judged on distance alone, taps kept up while
     the mob comes nearer fire the moment it is inside the range, which for an
     ordinary mob is still out of reach, and in that log the taps ran on for
     seconds. So a tap that follows the last refused one inside PAUSE is
     refused too, however near the mob has come, until one of your melee
     rounds is aimed at that mob or the taps stop. A round is taken to say the
     mob is at hand. It is no proof - a round and the game's out-of-range
     message for one mob came together eleven times in that log - but none of
     the twelve lost weaponskills followed a round at its new mob. UNVERIFIED
     in a live client.

     Only the taps the queue brings here count. One it stops first - under
     its TP, under a status, at a corpse - neither starts that hold nor
     carries it on.

     Only a weaponskill the resources give a melee one's range is measured: a
     bow's, a gun's and the few thrown from further (Mistral Axe, Cyclone)
     carry a longer one there, and one aimed at yourself (Myrkr) has nobody to
     be near. What the client cannot say lets the press go, as everywhere
     else: a guard that is missing beats a dead button.

     Pure: core's tuning, the clock, the client's mob table, what <t> holds,
     the weaponskill resource and chat all arrive as deps. ]]

-- Yalms, as the target bar prints them. Core.lua's `wsgate` moves it, zero
-- switches the gate off, and it is deliberately not seeded there: a range
-- nobody has set follows this one when it moves.
local DEFAULT_RANGE = 10
-- The weaponskill resource's `range` for one that needs its target at hand:
-- 200 of the 241 it lists (Windower's weapon_skills.lua, read 2026-12-28).
local MELEE_RANGE = 2
-- The resource's `targets`, as the bitfield the raw data holds, for a
-- weaponskill aimed at yourself and nobody else.
local SELF_ALONE = 1
-- How long after one refused tap the next still carries its mash on: the
-- queue's own gap for a mash, whose taps come about five to the second.
local PAUSE = 0.5
-- The action packet's category for a melee round.
local MELEE_ROUND = 1

--[[ Whether a weaponskill can be aimed at nobody but yourself: Starlight,
     Moonlight, Dagan and Myrkr, which carry a melee one's range all the same.
     `targets` is a set of names from the resources library and a bitfield in
     the raw data; a shape that is neither is taken for an enemy's. ]]
local function self_alone(targets)
  if type(targets) == "number" then
    return targets == SELF_ALONE
  end
  if type(targets) ~= "table" or targets.Self ~= true then
    return false
  end
  for kind, member in pairs(targets) do
    if member == true and kind ~= "Self" then
      return false
    end
  end
  return true
end

local function new(deps)
  local self = {}
  -- The target chat was last told of. A mash is about five taps a second, and
  -- one line says it.
  local told = nil
  -- The mob a mash is cancelled at, and when its last tap was refused.
  local kept, kept_at = nil, nil

  --- The range in force, in yalms: zero is off, and a setting a hand edit
  --- has broken reads as the shipped one.
  function self.range()
    local live = deps.config ~= nil and deps.config() or nil
    local range = type(live) == "table" and live.wsgate or nil
    if type(range) ~= "number" or range ~= range or range < 0 or range == math.huge then
      return DEFAULT_RANGE
    end
    return range
  end

  --- How far off the mob under that id is, in yalms, and its name. Nil where
  --- the client cannot say. The mob table gives the SQUARE of a distance, and
  --- a read that throws says nothing: this is asked under the key handler's
  --- guard, where five errors switch the handler off.
  local function measure(id)
    if id == nil or deps.get_mob_by_id == nil then
      return nil
    end
    local read, mob = pcall(deps.get_mob_by_id, id)
    local squared = read and type(mob) == "table" and mob.distance or nil
    if type(squared) ~= "number" or squared ~= squared or squared < 0 then
      return nil
    end
    return math.sqrt(squared), mob.name
  end

  --- That distance alone, for the queue's debug log: written beside a
  --- weaponskill that leaves and beside one the game calls too far away, so a
  --- log can say what range the gate wants (Kevin, 2026-12-30).
  function self.distance(id)
    local yalms = measure(id)
    return yalms
  end

  --- Whether a weaponskill is one whose target has to be at hand.
  local function melee(action)
    local skill = deps.weaponskill ~= nil and deps.weaponskill(action) or nil
    return type(skill) == "table" and skill.range == MELEE_RANGE and not self_alone(skill.targets)
  end

  --[[ Who a press is aimed at: the id it was pinned to, or what <t> holds for
       a weaponskill bound with no target at all - the binder's default row -
       which the game aims there and nothing pinned (Kevin, 2026-12-30:
       "Measure <t>"). A target of its own that could not be pinned names
       somebody, and <t> says nothing of where that press is going. ]]
  local function aimed_at(record, target)
    if target ~= nil or record.target ~= nil or deps.current_target == nil then
      return target
    end
    local read, id = pcall(deps.current_target)
    return read and id or nil
  end

  local function forget()
    told, kept, kept_at = nil, nil, nil
  end

  --[[ Refuses a weaponskill aimed further off than the range, and the taps
       that carry that mash on: answers why, for the queue's debug line, and
       says so in chat - once for a target, until another is refused or a
       weaponskill goes through. Nil where the press may go. `target` is the
       id the press was pinned to. ]]
  function self.refuse(record, target)
    if type(record) ~= "table" or record.type ~= "ws" then
      return nil
    end
    local range = self.range()
    local id, yalms, name
    if range > 0 and melee(record.action) then
      id = aimed_at(record, target)
      yalms, name = measure(id)
    end
    if yalms == nil then
      forget()
      return nil
    end
    local at = deps.now ~= nil and deps.now() or nil
    local mashed = kept == id and at ~= nil and at - kept_at < PAUSE
    if yalms <= range and not mashed then
      forget()
      return nil
    end
    -- With no clock nothing tells a mash from a press, and distance decides.
    if at ~= nil then
      kept, kept_at = id, at
    end
    if yalms <= range then
      return ("out of range earlier in this mash (%s is %.2f yalms off now)"):format(tostring(id), yalms)
    end
    if told ~= id then
      told = id
      -- The distance to two places, as the target bar prints it.
      deps.say(
        ("%s cancelled - %s is %.2f yalms away (wsgate %s)"):format(
          tostring(record.action),
          type(name) == "string" and name or "the target",
          yalms,
          tostring(range)
        )
      )
    end
    return ("out of range (%s is %.2f yalms off, wsgate %s)"):format(tostring(id), yalms, tostring(range))
  end

  --- An action packet's parse. One of your melee rounds aimed at the mob a
  --- mash is cancelled at ends that: the mob is taken to be at hand.
  function self.on_action(act)
    if kept == nil or type(act) ~= "table" or act.category ~= MELEE_ROUND then
      return
    end
    local player = deps.get_player ~= nil and deps.get_player() or nil
    if type(player) ~= "table" or act.actor_id ~= player.id or type(act.targets) ~= "table" then
      return
    end
    for _, target in ipairs(act.targets) do
      if type(target) == "table" and target.id == kept then
        kept, kept_at = nil, nil
        return
      end
    end
  end

  return self
end

return new
