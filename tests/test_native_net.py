"""Real TCP tests for the native-game transport, without replacement rules."""
import asyncio
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"src"))
from pukey_pvp.native_net import Agent,frame,receive,GAME_HASH,PROTOCOL,parse_invite

class NativeRoomTests(unittest.IsolatedAsyncioTestCase):
    def test_special_event_commands_have_closed_typed_targets(self):
        base=dict(kind='event',id='event-click',turn=1,room_id='a'*32,event_id='event-1-1234',choice=0,frame=12)
        self.assertEqual(Agent.validate_action(base)['frame'],12)
        for changes in [dict(choice=True),dict(choice=16),dict(frame=4096),dict(frame=-1),dict(frame=1.5),dict(event_id='')]:
            with self.assertRaises(ValueError):Agent.validate_action(dict(base,**changes))
        value=Agent.validate_action(dict(base,function='/anything',address='0x1234'))
        self.assertNotIn('function',value);self.assertNotIn('address',value)
    def test_spectator_move_log_contains_only_committed_public_information(self):
        from pukey_pvp.native_net import public_snapshot
        entry=dict(turn=1,actor=0,card=1,private_peek=100,target="cup-2")
        view=public_snapshot(dict(cup_first=1,moves=[entry]*30+[dict(entry,actor=2)],hand=[8]))
        self.assertEqual(view["cup_first"],1)
        self.assertEqual(view["hand"],[])
        self.assertEqual(view["moves"],[dict(turn=1,actor=0,card=1)]*23)

    def test_report_whitelist_strips_extra_fields(self):
        from pukey_pvp.native_net import public_snapshot
        row=dict(turn=0,first=1,plays=[[1,1]],drinks=[[120],[]],counts=[1,0],
                 start=[3,2],final=[5,2],target="secret")
        report=dict(cards=[0,1],cups=[1,0],auto=[0,0],rounds=[row],hand=["secret"])
        result=public_snapshot(dict(report=report,seconds=18))
        self.assertNotIn("secret",str(result))
        self.assertEqual(result["report"]["rounds"][0]["drinks"],[[120],[]])
        self.assertEqual(result["seconds"],18)
        row.update(bonus=[-3,5],events=[1,2])
        report["bonus"]=[1,1]
        e=dict(kind="bonus",labels=["secret"],id="bonus-3-1",actor=1)
        view=public_snapshot(dict(report=report,special_event=e,drink_offer=[10]))
        self.assertEqual(view["report"]["rounds"][0]["bonus"],[-3,5])
        self.assertNotIn("secret",str(view))
        row["plays"]=[[1,dict(target="secret")]]
        with self.assertRaises(ValueError):public_snapshot(dict(report=report))

    async def asyncSetUp(self):
        self.temp=tempfile.TemporaryDirectory();root=Path(self.temp.name)
        self.host=Agent(root/"host");self.guest=Agent(root/"guest")
        await self.host.host(0,bind="127.0.0.1")
        invite=self.host.room["invite"]
        self.invite=invite.replace(invite.split('/')[2].split(':')[0],"127.0.0.1")
        self.host_task=asyncio.create_task(self.host.run())
    async def asyncTearDown(self):
        await self.guest.leave();self.host_task.cancel()
        try:await self.host_task
        except asyncio.CancelledError:pass
        self.temp.cleanup()
    async def until(self,predicate):
        async with asyncio.timeout(4):
            while not predicate():await asyncio.sleep(.02)
    async def connect(self):
        await self.guest.join(self.invite)
        await self.until(lambda:self.guest.room is not None)
    async def test_join_ready_requires_both_native_clients_initialized(self):
        await self.connect()
        self.assertEqual(self.guest.room['seat'],1)
        await self.host.command({'type':'ready'})
        self.assertEqual(self.host.room['phase'],'lobby')
        await self.guest.command({'type':'ready'})
        await self.until(lambda:self.host.room['phase']=='initializing')
        self.assertTrue(any(e['event']=='start' for e in self.host.events))
        await self.until(lambda:any(e['event']=='start' for e in self.guest.events))
        await self.host.command({'type':'initialized'})
        self.assertEqual(self.host.room['phase'],'initializing')
        await self.guest.command({'type':'initialized'})
        await self.until(lambda:self.host.room['phase']=='playing')
        await self.until(lambda:self.guest.room['phase']=='playing')
        await self.guest.command({'type':'action','action':{'kind':'glass','id':'g1','turn':1,'room_id':self.host.room['id'],'glass':0,'cup_id':'cup-1','board_revision':1}})
        await self.until(lambda:any(e['event']=='remote_action' for e in self.host.events))
        self.assertEqual(self.host.events[-1]['seat'],1)
        projection={'turn':1,'hand':[{'id':3}],'opponent':{'hand_count':4}}
        await self.host.command({'type':'snapshot','snapshot':projection})
        await self.until(lambda:any(e['event']=='snapshot' for e in self.guest.events))
        self.assertEqual(self.guest.events[-1]['snapshot'],projection)
    async def test_rate_limit_and_late_click_keep_the_connection(self):
        await self.connect()
        peer=self.guest.peer
        await self.guest.command({'type':'chat','text':'first'})
        await self.guest.command({'type':'chat','text':'second'})
        await self.guest.send_peer({'type':'action','action':{}})
        await self.until(lambda:sum(e['event']=='input_rejected' for e in self.guest.events)==2)
        self.assertEqual(len(self.host.chat),1)
        await self.guest.command({'type':'ready'})
        await self.until(lambda:self.host.room['ready'][1])
        self.assertIs(self.guest.peer,peer)
        self.assertTrue(all(self.host.room['connected']))

    async def test_unready_and_bad_actions_rejected(self):
        with self.assertRaises(ValueError):await self.host.command({'type':'ready'})
        await self.connect()
        with self.assertRaises(ValueError):await self.guest.command({'type':'action','action':{'kind':'glass','id':'g','turn':0,'glass':0}})
        for action in [{'kind':'card','id':'x','turn':0},{'kind':'glass','id':'x','turn':True,'glass':0},{'kind':'execute','id':'x','turn':0}]:
            with self.assertRaises(ValueError):Agent.validate_action(action)
    async def test_reject_wrong_code_and_game_version(self):
        port=self.host.room['port']
        for code,game_hash in [('0'*16,GAME_HASH),(parse_invite(self.invite)[2],'bad')]:
            r,w=await asyncio.open_connection('127.0.0.1',port)
            w.write(frame({'type':'join','protocol':PROTOCOL,'game_hash':game_hash,'code':code,'client_id':'a'*32}));await w.drain()
            self.assertEqual((await receive(r))['type'],'error');w.close();await w.wait_closed()
        self.assertFalse(self.host.room['connected'][1])
    async def test_original_guest_can_reconnect_but_third_player_cannot_join(self):
        await self.connect()
        await self.host.configure(dict(capacity=2))
        identity=self.host.identities[1]
        self.guest.peer.close()
        await self.until(lambda:not self.host.room['connected'][1])
        await self.until(lambda:self.host.room['connected'][1])
        self.assertEqual(self.host.identities[1],identity)
        r,w=await asyncio.open_connection('127.0.0.1',self.host.room['port'])
        w.write(frame({'type':'join','protocol':PROTOCOL,'game_hash':GAME_HASH,'code':parse_invite(self.invite)[2],'client_id':'b'*32}));await w.drain()
        self.assertEqual((await receive(r))['type'],'error');w.close();await w.wait_closed()
    async def test_rejoin_restores_pending_discard_without_replaying_clicks(self):
        await self.connect()
        await self.host.command({'type':'ready'})
        await self.guest.command({'type':'ready'})
        await self.until(lambda:self.host.room['phase']=='initializing')
        await self.host.command({'type':'initialized'})
        await self.guest.command({'type':'initialized'})
        await self.until(lambda:self.guest.room['phase']=='playing')
        pending=dict(room_id=self.host.room['id'],discard=True,discard_selected=[1],sequence=9)
        await self.host.command(dict(type='snapshot',snapshot=pending))
        await self.until(lambda:self.guest.events[-1]['event']=='snapshot')
        with self.assertRaises(ValueError):
            await self.host.command(dict(type='snapshot',snapshot=dict(pending,room_id='stale')))
        previous=self.guest.counter
        self.guest.peer.close()
        await self.until(lambda:any(e['event']=='snapshot' and e['id']>previous for e in self.guest.events))
        self.assertEqual(self.guest.events[-1]['snapshot'],pending)
        self.assertTrue(any(e.get('reason') for e in self.host.events if e['event']=='peer_disconnected'))
        self.assertFalse(any(e['event']=='remote_action' for e in self.host.events))

    async def test_owner_spectates_remote_pair_and_late_join_is_read_only(self):
        await self.connect()
        other=Agent(Path(self.temp.name)/'other')
        self.addAsyncCleanup(other.leave)
        await other.join(self.invite)
        await self.until(lambda:other.room is not None)
        with self.assertRaises(ValueError):await self.host.configure(dict(capacity=2))
        with self.assertRaises(ValueError):await self.host.configure(dict(players=[1,1]))
        with self.assertRaises(ValueError):await other.command(dict(type='configure',players=[1,2]))
        await self.host.configure(dict(random=True))
        self.assertEqual(len(set(self.host.players)),2)
        await self.host.configure(dict(players=[1,2],alcohol_limit=25,hand_limit=5))
        # A random draw can have the same seats as the subsequent manual selection.
        await self.until(lambda:all(c.room['revision']==self.host.room['revision'] for c in (other,self.guest)))
        self.assertEqual([self.guest.room['seat'],other.room['seat']],[0,1])
        self.assertEqual(self.host.room['seat'],2)
        with self.assertRaises(ValueError):await self.host.command(dict(type='ready'))
        for command,phase in [('ready','initializing'),('initialized','playing')]:
            for agent in (self.guest,other):await agent.command(dict(type=command))
            await self.until(lambda:all(a.room['phase']==phase for a in (self.host,self.guest,other)))
        room_id=self.host.room['id']
        action=dict(kind='card',id='first',room_id=room_id,turn=1,card=0)
        await other.command(dict(type='action',action=action))
        await self.until(lambda:self.guest.events[-1]['event']=='remote_action')
        self.assertEqual(self.guest.events[-1]['seat'],1)
        snap=dict(room_id=room_id,hand=[dict(id=7)],draw=dict(cards=[1]),coins=44,
                  glasses=[dict(known=True,drink=90,label='secret',selected_by=-1)],discard_selected=[1])
        await self.guest.command(dict(type='snapshot',snapshot=snap))
        await self.until(lambda:other.events[-1]['event']=='snapshot')
        self.assertEqual(other.events[-1]['snapshot'],snap)
        watcher=Agent(Path(self.temp.name)/'watcher')
        self.addAsyncCleanup(watcher.leave)
        await watcher.join(self.invite)
        await self.until(lambda:watcher.events and watcher.events[-1]['event']=='snapshot')
        for agent in (watcher,self.host):
            view=next(e['snapshot'] for e in reversed(agent.events) if e['event']=='snapshot')
            self.assertEqual(view['hand'],[])
            self.assertEqual(view['glasses'][0]['drink'],0)
            self.assertNotIn('draw',view)
            self.assertNotIn('secret',str(view))
            self.assertEqual(view['discard_selected'],[])
            with self.assertRaises(ValueError):await agent.command(dict(type='action',action=action))
        await watcher.send_peer(dict(type='action',action=action))
        await self.until(lambda:any(e['event']=='input_rejected' for e in watcher.events))
        await watcher.leave()
        await self.until(lambda:len(self.host.links)==2)
        self.assertTrue(all(self.host.room['connected']))
        await self.guest.command(dict(type='match_finished',winner=1))
        await self.until(lambda:other.room['phase']=='finished')
        self.assertEqual(self.host.room['winner'],1)
        self.assertIsNone(self.host.last_snapshot)
        await self.host.configure(dict(players=[0,1]))
        await self.until(lambda:other.room['seat']==2)
        with self.assertRaises(ValueError):
            await self.host.command(dict(type='snapshot',snapshot=snap))

    async def test_room_capacity_limits_and_stale_ready(self):
        await self.connect()
        previous=self.host.room['revision']
        await self.guest.command(dict(type='ready'))
        await self.until(lambda:self.host.room['ready'][1])
        await self.host.configure(dict(capacity=2,alcohol_limit=30,hand_limit=6))
        self.assertEqual(self.host.room['ready'],[False,False])
        with self.assertRaises(ValueError):await self.host.command(dict(type='ready',revision=previous))
        for change in [dict(capacity=1),dict(capacity=9),dict(alcohol_limit=0),dict(hand_limit=11),dict(hand_limit=True)]:
            with self.assertRaises(ValueError):await self.host.configure(change)
        extra=Agent(Path(self.temp.name)/'full')
        self.addAsyncCleanup(extra.leave)
        await extra.join(self.invite)
        await self.until(lambda:extra.error=='房间已满')
        self.assertIsNone(extra.room)
        await self.host.configure(dict(capacity=8))
        await self.until(lambda:extra.room and extra.room['seat']==2)
        for i in range(5):
            new=Agent(Path(self.temp.name)/str(i))
            self.addAsyncCleanup(new.leave)
            await new.join(self.invite)
            await self.until(lambda:new.room and new.room['seat']==2)
        self.assertEqual(len(self.host.identities),8)
        await self.host.configure(dict(random=True))
        self.assertEqual(len(set(self.host.players)),2)
        self.assertTrue(set(self.host.players)<=set(self.host.identities))
        self.assertEqual(sum(self.host.seat_of(i)==2 for i in self.host.identities),6)

    async def test_moderation_and_forced_lobby(self):
        await self.connect()
        viewer=Agent(Path(self.temp.name)/'viewer')
        self.addAsyncCleanup(viewer.leave)
        await viewer.join(self.invite)
        await self.until(lambda:viewer.room is not None)
        rid=self.host.room["id"]
        def op(kind,member=2):return dict(type='manage',op=kind,target=member,room_id=rid)
        with self.assertRaises(ValueError):await viewer.command(op('kick',1))
        await viewer.send_peer(op('kick',1))
        await self.until(lambda:any(e['event']=='input_rejected' for e in viewer.events))
        self.assertEqual(len(self.host.links),2)
        for kind in ['ready','initialized']:
            await self.host.command(dict(type=kind))
            await self.guest.command(dict(type=kind))
            await self.until(lambda:self.host.room['phase']==('playing' if kind=='initialized' else 'initializing'))
        await self.host.command(op('mute'))
        await self.until(lambda:viewer.room['muted'])
        with self.assertRaises(ValueError):await viewer.command(dict(type='chat',text='hello'))
        await viewer.send_peer(dict(type='chat',text='blocked'))
        await self.until(lambda:any('禁言' in e.get('error','') for e in viewer.events))
        self.assertFalse(self.host.chat)
        await self.host.command(op('unmute'))
        await self.until(lambda:not viewer.room['muted'])
        await viewer.command(dict(type='chat',text='allowed'))
        await self.until(lambda:self.host.chat)
        self.assertEqual(self.host.chat[0]['text'],'allowed')
        await self.host.command(op('kick'))
        await self.until(lambda:viewer.room is None)
        self.assertEqual(self.host.room['phase'],'playing')
        await viewer.join(self.invite)
        await self.until(lambda:viewer.error and viewer.room is None)
        await self.host.command(op('end'))
        await self.until(lambda:self.guest.room['phase']=='lobby')
        self.assertEqual(self.guest.room['aborted'],rid)
        with self.assertRaises(ValueError):await self.host.command(op('kick',1))
        rid=self.host.room['id']
        await self.host.command(dict(type='ready'));await self.guest.command(dict(type='ready'))
        await self.until(lambda:self.host.room['phase']=='initializing')
        await self.host.command(op('kick',1))
        await self.until(lambda:self.guest.room is None)
        self.assertEqual(self.host.room['phase'],'lobby')
        self.assertEqual(self.host.players,[0,-1])

    async def test_transfer_moves_live_relay_and_preserves_seats(self):
        await self.connect()
        viewer=Agent(Path(self.temp.name)/'viewer')
        self.addAsyncCleanup(viewer.leave)
        await viewer.join(self.invite)
        await self.until(lambda:viewer.room is not None)
        rid=self.host.room["id"]
        for kind in ['ready','initialized']:
            await self.host.command(dict(type=kind))
            await self.guest.command(dict(type=kind))
            await self.until(lambda:self.host.room['phase']==('playing' if kind=='initialized' else 'initializing'))
        await self.host.command(dict(type='manage',op='mute',room_id=rid,target=1))
        await self.host.command(dict(type='manage',op='transfer',room_id=rid,target=2))
        await self.until(lambda:viewer.server and len(viewer.links)==2 and self.guest.room['owner_id']==2)
        self.assertTrue(viewer.room['owner'])
        self.assertFalse(self.host.room['owner'])
        self.assertIsNone(self.host.server)
        self.assertTrue(self.guest.room['muted'])
        self.assertEqual(viewer.players,[0,1])
        with self.assertRaises(ValueError):await self.host.command(dict(type='manage',op='end',room_id=rid))
        await self.host.command(dict(type='snapshot',snapshot=dict(room_id=rid,hand=[1],glasses=[])))
        await self.until(lambda:self.guest.events[-1]['event']=='snapshot')
        self.assertEqual(self.guest.events[-1]['snapshot']['hand'],[1])
        self.assertEqual(viewer.events[-1]['snapshot']['hand'],[])
        await viewer.command(dict(type='manage',op='end',room_id=rid))
        await self.until(lambda:self.host.room['phase']=='lobby')
        await self.host.leave()
        await self.until(lambda:len(viewer.links)==1)
        self.assertTrue(viewer.server.is_serving())
        await viewer.configure(dict(players=[2,1]))
        self.assertEqual(viewer.room['seat'],0)
        await self.host.join(viewer.room['invite'])
        await self.until(lambda:0 in viewer.links and self.host.room and self.host.room['seat']==2)
        rid=viewer.room['id']
        await viewer.command(dict(type='manage',op='kick',room_id=rid,target=1))
        await viewer.command(dict(type='manage',op='transfer',room_id=rid,target=0))
        await self.until(lambda:self.host.server and 2 in self.host.links)
        self.assertEqual(self.host.players,[2,-1])
        self.assertEqual(self.host.room['seat'],2)
        await self.host.command(dict(type='manage',op='transfer',room_id=rid,target=2))
        await self.until(lambda:viewer.server and 0 in viewer.links)
        self.assertEqual(viewer.players,[2,-1])

    async def test_unreachable_candidate_keeps_original_room(self):
        await self.connect()
        third=Agent(Path(self.temp.name)/'third')
        self.addAsyncCleanup(third.leave)
        await third.join(self.invite)
        await self.until(lambda:third.room is not None)
        async def blocked(*_):
            raise OSError("listener unavailable")
        third.stage_connection=blocked
        old=self.host.room['invite']
        with self.assertRaisesRegex(ValueError,'保留原房主'):
            await self.host.command(dict(type='manage',op='transfer',room_id=self.host.room['id'],target=1))
        await self.until(lambda:self.guest.candidate is None)
        self.assertEqual(old,self.host.room['invite'])
        self.assertTrue(self.host.room["owner"])
        self.assertTrue(all(self.host.room["connected"]))
        await self.guest.command(dict(type='chat',text="still connected"))
        await self.until(lambda:len(self.host.chat)==1)

    async def test_return_ownership_keeps_original_number_zero(self):
        await self.connect()
        rid=self.host.room['id']
        await self.host.command(dict(type='manage',op='transfer',room_id=rid,target=1))
        await self.until(lambda:self.guest.server and 0 in self.guest.links)
        await self.guest.command(dict(type='manage',op='transfer',room_id=rid,target=0))
        await self.until(lambda:self.host.server and 1 in self.host.links)
        self.assertEqual(self.host.room['member'],0)
        self.assertTrue(self.host.room['owner'])
        self.assertEqual(self.host.players,[0,1])
        self.assertFalse(self.guest.room['owner'])

    async def test_finished_match_requires_both_players_for_new_match(self):
        await self.connect()
        await self.host.command({'type':'ready'});await self.guest.command({'type':'ready'})
        await self.until(lambda:self.host.room['phase']=='initializing')
        await self.host.command({'type':'initialized'});await self.guest.command({'type':'initialized'})
        await self.until(lambda:self.host.room['phase']=='playing')
        previous=self.host.room['id']
        await self.host.command({'type':'match_finished','winner':1})
        await self.until(lambda:self.guest.room['phase']=='finished')
        self.assertEqual(self.host.room['winner'],1)
        await self.host.command({'type':'ready'})
        self.assertEqual(self.host.room['id'],previous)
        await self.guest.command({'type':'ready'})
        await self.until(lambda:self.host.room['phase']=='initializing')
        self.assertNotEqual(self.host.room['id'],previous)
        self.assertEqual(self.host.room['initialized'],[False,False])
        await self.host.command({'type':'initialized'});await self.guest.command({'type':'initialized'})
        await self.until(lambda:self.guest.room['phase']=='playing')
        with self.assertRaisesRegex(ValueError,'上一局'):
            await self.guest.command({'type':'action','action':{'kind':'card','id':'late','turn':1,'card':0,'room_id':previous}})
    async def start_game(self):
        await self.host.command(dict(type="ready"))
        await self.guest.command(dict(type="ready"))
        await self.until(lambda:self.guest.room["phase"]=="initializing")
        await self.host.command(dict(type="initialized"))
        await self.guest.command(dict(type="initialized"))
        await self.until(lambda:self.guest.room["phase"]=="playing")
        self.assertEqual(self.guest.room["series"],self.host.room["series"])
        return self.guest.room["first_player"]

    async def finish_game(self,winner):
        await self.host.command(dict(type="match_finished",room_id=self.host.room["id"],winner=winner))
        await self.until(lambda:self.guest.room["phase"]=="finished")
        self.assertEqual(self.guest.room["series"],self.host.room["series"])
        return self.guest.room["series"]

    async def test_series_alternates_opening_rejects_stale_result_and_resets(self):
        await self.connect()
        first=await self.start_game()
        old=self.host.room["id"]
        self.assertEqual((await self.finish_game(1))["score"],[0,1])
        self.assertEqual(await self.start_game(),1-first)
        with self.assertRaisesRegex(ValueError,"上一局"):
            await self.host.command(dict(type="match_finished",room_id=old,winner=1))
        self.assertEqual((await self.finish_game(-1))["score"],[0,1])
        self.assertEqual(await self.start_game(),first)
        self.assertTrue(self.host.room["series"]["overtime"])
        self.assertEqual((await self.finish_game(0))["score"],[1,1])
        self.assertEqual(await self.start_game(),1-first)
        self.assertFalse(self.host.room["series"]["overtime"])
        result=await self.finish_game(0)
        self.assertEqual((result["score"],result["champion"]),([2,1],0))
        await self.start_game()
        self.assertEqual(self.host.room["series"]["score"],[0,0])
        self.assertEqual(self.host.room["series"]["game"],1)

    async def test_presets_limits_and_vote_lifecycle(self):
        await self.connect()
        for mode,expected in [(1,(3,1,30,20)),(2,(3,0,30,20)),(3,(2,0,15,10)),(0,(0,0,30,20))]:
            await self.host.configure(dict(mode=mode))
            self.assertEqual(tuple(self.host.room[k] for k in ("starting_cards","fair","card_time","pick_time")),expected)
        for change in (dict(play_limit=-1),dict(ban_mask=1<<20),dict(pick_time=12),dict(starting_cards=8,hand_limit=3)):
            with self.assertRaises(ValueError):await self.host.configure(change)
        await self.host.configure(dict(hand_limit=10,starting_cards=8,alcohol_limit=50,play_limit=0,card_time=0,wins_needed=4))
        self.assertEqual(self.host.room["mode"],4)
        await self.until(lambda:self.guest.room["wins_needed"]==4)
        await self.start_game()
        rid=self.host.room["id"]
        pause=dict(type="control",op="pause",room_id=rid)
        await self.host.command(pause)
        await self.guest.command(pause)
        await self.until(lambda:all(self.guest.room["pause_votes"]))
        with self.assertRaises(ValueError):await self.host.member_input(0,dict(type="action"))
        await self.host.command(dict(pause,op="resume"))
        self.assertFalse(any(self.host.room["pause_votes"]))
        await self.guest.command(dict(pause,op="surrender"))
        await self.until(lambda:self.host.room.get("resigned")==1)
        await self.finish_game(1)
        self.assertEqual(self.host.room["winner"],0)
        await self.start_game()
        self.assertNotIn("resigned",self.host.room)
        with self.assertRaises(ValueError):await self.host.command(pause)

    def test_rotating_seats_and_one_challenger(self):
        from pukey_pvp.modes import rotation
        self.assertEqual(rotation([1,2],[3,4],2,0),[3,2])
        self.assertEqual(rotation([1,2],[3,4],3,1),[3,4])
        self.assertEqual(rotation([1,2],[3],3,0),[1,3])

    async def test_arena_rotates_after_series_and_requires_new_ready(self):
        await self.connect()
        spectators=[]
        for name in ("alice","bob"):
            viewer=Agent(Path(self.temp.name)/name)
            self.addAsyncCleanup(viewer.leave)
            await viewer.join(self.invite)
            await self.until(lambda:viewer.room is not None)
            spectators.append(viewer)
        with self.assertRaises(ValueError):await self.host.configure(dict(arena=True))
        await self.host.configure(dict(arena=1))
        rev=self.host.room["revision"]
        await self.until(lambda:self.guest.room["revision"]==rev)
        await self.start_game()
        await self.finish_game(-1)
        self.assertEqual(self.host.players,[0,1])
        await self.start_game()
        await self.finish_game(0)
        self.assertEqual(self.host.players,[0,1])
        await self.start_game()
        await self.host.command(dict(type="match_finished",winner=0))
        await self.until(lambda:all(s.room["phase"]=="finished" for s in spectators+[self.guest]))
        self.assertEqual(self.host.players,[0,2])
        self.assertEqual(self.host.room["queue"],[3,1])
        self.assertEqual(self.guest.room["seat"],2)
        self.assertEqual(spectators[0].room["seat"],1)
        self.assertNotIn("series",self.host.room)
        self.assertEqual(self.host.room["ready"],[False,False])
        with self.assertRaises(ValueError):await self.host.member_input(2,dict(type="ready",revision=rev))
        await self.host.command(dict(type="ready"))
        await spectators[0].command(dict(type="ready"))
        await self.until(lambda:self.host.room["phase"]=="initializing")
        self.assertEqual(self.host.room["series"]["score"],[0,0])

    async def test_reconnect_at_verdict_preserves_result_without_hand(self):
        await self.connect()
        await self.start_game()
        rid=self.host.room["id"]
        await self.guest.leave()
        await self.until(lambda:not self.host.room["connected"][1])
        snapshot=dict(room_id=rid,winner=1,phase="finished",turn=5,hand=[1],coins=300,
                      report=dict(cards=[2,3],cups=[3,4],auto=[0,1],rounds=[]))
        await self.host.command(dict(type="snapshot",snapshot=snapshot))
        await self.host.command(dict(type="match_finished",winner=1))
        await self.connect()
        verdict=self.guest.room["verdict"]
        self.assertEqual(verdict["report"],snapshot["report"])
        self.assertNotIn("hand",verdict)
        self.assertNotIn("coins",verdict)
        await self.start_game()
        self.assertNotIn("verdict",self.guest.room)

    async def test_series_changes_and_abort(self):
        await self.connect()
        await self.start_game();await self.finish_game(1)
        second=await self.start_game()
        await self.host.manage(dict(op="end",room_id=self.host.room["id"]))
        await self.until(lambda:self.guest.room["phase"]=="lobby")
        self.assertEqual(await self.start_game(),second)
        self.assertEqual(self.host.room["series"]["game"],2)
        self.assertEqual((await self.finish_game(-1))["score"],[0,1])
        await self.host.configure(dict(capacity=3))
        self.assertEqual(self.host.room["series"]["score"],[0,1])
        await self.host.configure(dict(players=[1,0]))
        self.assertNotIn("series",self.host.room)
        await self.host.configure(dict(players=[0,1],wins_needed=1))
        await self.until(lambda:self.guest.room["revision"]==self.host.room["revision"])
        await self.start_game()
        self.assertEqual((await self.finish_game(1))["champion"],1)

    async def test_lottery_is_shared_and_only_drawn_after_both_ready(self):
        await self.connect()
        self.assertNotIn('first_player',self.host.room)
        await self.host.command({'type':'ready'})
        self.assertNotIn('first_player',self.host.room)
        await self.guest.command({'type':'ready'})
        await self.until(lambda:self.guest.room.get('first_player') in (0,1))
        self.assertEqual(self.guest.room['first_player'],self.host.room['first_player'])
        first=self.host.room['first_player']
        await asyncio.sleep(.3)
        self.assertEqual(self.host.room['first_player'],first)
    async def test_chat_unicode_identity_history_reconnect_and_limits(self):
        await self.connect()
        await self.guest.command({'type':'chat','text':'你好，先手玩家！'})
        await self.until(lambda:len(self.host.chat)==1)
        self.assertEqual(self.host.chat[0]['seat'],1)
        self.assertEqual(self.host.chat[0]['text'],'你好，先手玩家！')
        await self.host.command({'type':'chat','text':'T 键聊天成功'})
        await self.until(lambda:len(self.guest.room.get('chat',[]))==2)
        self.assertEqual(self.guest.room['chat'][1]['seat'],0)
        with self.assertRaises(ValueError):await self.host.accept_chat(0,'x'*257)
        with self.assertRaises(ValueError):await self.host.accept_chat(0,'   ')
        with self.assertRaises(ValueError):await self.host.accept_chat(0,'too fast')
        self.guest.peer.close()
        await self.until(lambda:not self.host.room['connected'][1])
        await self.until(lambda:self.host.room['connected'][1])
        await self.until(lambda:len(self.guest.room.get('chat',[]))==2)
    async def test_stale_index_without_cup_identity_is_rejected(self):
        for action in [dict(kind='glass',id='x',turn=1,glass=0),
                       dict(kind='glass',id='x',turn=1,glass=0,cup_id='cup-1',board_revision=True)]:
            with self.assertRaises(ValueError):Agent.validate_action(action)
    async def test_installation_without_matching_game_cannot_host(self):
        invalid=Agent(Path(self.temp.name)/'invalid',verify_game=True)
        with self.assertRaises(ValueError):await invalid.host(0,bind='127.0.0.1')
    async def test_file_commands_from_old_game_session_are_ignored(self):
        self.host.verify_game=True
        (self.host.bridge/'native-game-session.txt').write_text('current',encoding='ascii')
        (self.host.out/'old.json').write_text(json.dumps({'type':'leave','game_session':'previous'}),encoding='utf-8')
        await self.until(lambda:not (self.host.out/'old.json').exists())
        self.assertIsNotNone(self.host.room)
        (self.host.out/'new.json').write_text(json.dumps({'type':'leave','game_session':'current'}),encoding='utf-8')
        await self.until(lambda:self.host.room is None)

if __name__=='__main__':unittest.main()
