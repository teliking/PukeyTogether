import tempfile
import unittest
from pathlib import Path
from lupa.lua54 import LuaRuntime


class ExperienceTests(unittest.TestCase):
    def setUp(self):
        self.lua=LuaRuntime()
        self.lua.globals().scripts=(Path(__file__).resolve().parents[1]/"mod/PukeyPvp/Scripts").as_posix()
        self.lua.execute('package.path=scripts.."/?.lua;"..package.path')

    def test_room_rules_timers_hands_and_long_turns(self):
        self.lua.execute("""
            local m=require("match_rules")
            local config={ban_mask=1022,starting_cards=8,fair=1}
            for _,card in ipairs(m.deal(config,math.random)) do assert(card==1) end
            config.ban_mask=1023
            assert(#m.deal(config,math.random)==0)
            assert(m.restricted(config,14) and not m.restricted(config,15))
            local timer={pick_time=10,card_time=0}
            local d=require("deadline")
            local v={phase="SelectTrickCard",actor=0,sequence=1,turn=0}
            assert(not d.step(timer,v,100) and not v.seconds)
            v.normal_pick=true;v.glasses={{on_board=true,selectable=true,selected_by=-1}}
            d.step(timer,v,120)
            assert(v.seconds==10)
            local duel=require("duel")
            local round=duel.new(0,0,{},0)
            for i=1,30 do duel.commit(round,1);duel.finish(round) end
            assert(#round.plays==30 and not round.done and #round.history==24)
        """)

    def test_timeout_freezes_for_clips_disconnect_and_cancel(self):
        self.lua.execute("""
            local d=require("deadline")
            local t,v={}, {actor=0,phase="SelectTrickCard",turn=2,sequence=1}
            assert(not d.step(t,v,0) and v.seconds==30)
            assert(not d.step(t,v,22) and v.seconds==8)
            v.skill_visual={};assert(not d.step(t,v,30))
            v.skill_visual=nil;v.sequence=3
            assert(not d.step(t,v,50) and v.seconds==8)
            d.pause(t)
            assert(not d.step(t,v,80) and v.seconds==8)
            assert(d.step(t,v,88).kind=="end_phase")
            assert(not d.step(t,v,88.3))
            v.actor=1;assert(not d.step(t,v,89) and v.seconds==30)
            v.actor=0;v.card_uses={0,1}
            assert(not d.step(t,v,90) and v.seconds==30)
        """)

    def test_timeout_uses_only_ok_cups_and_restarts_for_extra_glass(self):
        self.lua.execute("""
            local d=require("deadline")
            local t,v={}, {actor=1,phase="glass",turn=3,sequence=2,picks=0,normal_pick=true,
                board_revision=22,glasses={{on_board=true,selectable=true,selected_by=0},
                {on_board=true,selectable=true,hidden=true,selected_by=-1},
                {on_board=true,selectable=true,selected_by=-1,cup_id="ok"}}}
            assert(not d.step(t,v,0) and v.seconds==20)
            local a=d.step(t,v,20)
            assert(a.glass==2 and a.cup_id=="ok" and a.board_revision==22)
            v.picks=1
            assert(not d.step(t,v,21) and v.seconds==20)
            v.glasses[3].on_board=false
            assert(not d.step(t,v,42))
            v.selecting=true;v.normal_pick=false;v.sequence=3;v.skill_busy=true
            v.glasses[3].on_board=true
            assert(not d.step(t,v,44) and v.seconds==20)
            assert(d.step(t,v,64).cup_id=="ok")
        """)

    def test_safe_event_and_discard_timeout(self):
        self.lua.execute("""
            local d=require("deadline")
            local t,v={}, {actor=0,phase="DrawCard",turn=1,sequence=1,special_event={id="x",kind="pair",money=true,cost=1}}
            d.step(t,v,0)
            local a=d.step(t,v,20)
            assert(a.choice==1 and a.event_id=="x")
            v.special_event={id="c",kind="coin"}
            d.step(t,v,21)
            a=d.step(t,v,41)
            assert(a.choice==0 and not a.frame)
            v.special_event={id="r",kind="coin_result"}
            assert(not d.step(t,v,90))
            v.special_event=nil;v.discard=true;v.discard_selected={0};v.discard_required=2
            d.step(t,v,91,3)
            assert(d.step(t,v,121,3).card==1)
            v.discard_selected={0,1}
            assert(d.step(t,v,122,3).kind=="end_phase")
        """)

    def test_all_playable_cards_record_for_both_seats_and_passives_do_not(self):
        self.lua.execute("""
            local d=require("duel")
            for opening=0,1 do
                for i=1,10 do
                    local hand=d.new(opening,0)
                    local seat=hand.seat
                    d.commit(hand,i)
                    assert(hand.pending==i)
                    d.finish(hand)
                    assert(hand.used[seat]==1 and hand.history[1].card==i)
                    assert(hand.closed[seat]==(i==2 or i==5 or i==6 or i==9))
                    assert(d.describe(hand.history[1],{seat=seat-1}):find("你"))
                end
                for _,i in ipairs({101,102,103,104,201,202,203,204}) do
                    local hand=d.new(opening,0)
                    d.commit(hand,i)
                    assert(not hand.pending)
                end
            end
        """)

    def test_history_round_trip_two_seats_and_no_privates(self):
        with tempfile.TemporaryDirectory() as folder:
            self.lua.globals().folder=Path(folder).as_posix()+"/"
            self.lua.execute("""
                local r=require("records")
                r.init(folder)
                local report=r.new()
                local v={turn=0,opponent={alcohol=2},you={alcohol=3},cup_first=1,
                    moves={{turn=0,actor=1,card=1,target="private"}},hand={"private"}}
                r.capture(report,v);r.capture(report,v)
                v.settlement={host={count=0},guest={count=2,drinks={{id=10},{id=20}}}}
                v.you.alcohol=9;v.winner=0
                r.capture(report,v);r.capture(report,v)
                assert(report.cards[2]==1 and report.cups[2]==2)
                for _,seat in ipairs({2,1,1}) do r.save({seat=seat,firstPlayer=1,roomId="one"},v) end
                r.games={};r.init(folder)
                assert(#r.games==1 and r.stats():find("9.0") and r.stats():find("-6.0"))
                local text=r.round(r.games[1].report.rounds[1],1)
                assert(text:find("查验") and text:find("味美思") and text:find("龙舌兰"))
            """)
            self.assertNotIn("private",(Path(folder)/"battle-history.json").read_text("utf8"))

    def test_kiss_uses_actual_gain_once_and_clears_only_caster_after_draw(self):
        self.lua.execute("""
            local effects=require("seat_effects")
            local function player()
                return {AlcoholCurrent=18,AlcoholMax=19,bBusted=true,CurrentSkillItems={4},GetSkillRank=function() return 0 end,
                    SetCurrentAlcohol=function(self,v) self.AlcoholCurrent=v end}
            end
            for caster=1,2 do
                local s,st={},{player(),player()}
                local other=3-caster
                effects.prepareKiss(s,2,{{turn=2,card=9,actor=caster-1}},st,{1,1},st)
                effects.beforeDrink(s,caster,st[caster])
                assert(st[caster].AlcoholMax>19)
                st[caster].AlcoholCurrent=19
                effects.afterDrink(s,caster,st)
                assert(st[caster].AlcoholMax==19)
                st[other].AlcoholCurrent=23
                effects.afterDrink(s,other,st);effects.afterDrink(s,other,st)
                assert(st[caster].AlcoholCurrent==18 and st[other].AlcoholCurrent==24)
                assert(not st[caster].bBusted and st[other].bBusted)
                for seat=1,2 do effects.finishDraw(s,seat,st[seat]) end
                assert(#st[caster].CurrentSkillItems==0 and #st[other].CurrentSkillItems==1)
            end
            local s,st={},{player(),player()}
            effects.prepareKiss(s,2,{{turn=2,card=9,actor=1}},st,{0,1},st)
            st[2].AlcoholCurrent=15
            assert(effects.afterDrink(s,2,st)==0 and st[1].AlcoholCurrent==18)
        """)

    def test_animations_are_once_per_public_move(self):
        self.lua.execute("""
            local c=require("table_cues")
            local s={seat=0}
            local v={turn=1,report={cards={0,0}},moves={}}
            assert(not c.observe(s,v))
            v.report.cards[2]=1;v.moves={{actor=1,card=1}}
            assert(c.observe(s,v):find("查验"))
            assert(not c.observe(s,v))
            v.picks=1;v.last_picker=0;assert(not c.observe(s,v))
            v.picks=2;v.last_picker=1;assert(c.observe(s,v):find("已选杯"))
            c.observe(s,nil);assert(not c.observe(s,v))
        """)
