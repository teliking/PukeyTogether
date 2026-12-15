"""Native-game room transport. It contains no replacement game rules or UI.

All gameplay decisions must be executed by the original game on the first seat's computer.
Messages delivered to Lua are closed data commands, never code or function paths.
"""
from __future__ import annotations
import asyncio
import ctypes
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import secrets
import socket
import time
import uuid
from urllib.parse import urlsplit

from .modes import BASE, changes_for, rotation

PROTOCOL=11
GAME_HASH="aae6cb98ba6a8cc109ca9708174995a997b34c9e2d7ad2c29d2068f2975ae1b7"
LIMIT=65536


def atomic(path, value):
    path=Path(path);path.parent.mkdir(parents=True,exist_ok=True)
    temp=path.with_suffix(".tmp")
    temp.write_text(json.dumps(value,ensure_ascii=False),encoding="utf-8")
    try:os.replace(temp,path)
    except PermissionError:pass


def frame(value):
    return (json.dumps(value,ensure_ascii=False,separators=(",",":"))+"\n").encode()


async def receive(reader):
    raw=await reader.readline()
    if not raw:raise ConnectionError("对方已断线")
    if len(raw)>LIMIT:raise ValueError("消息过大")
    data=json.loads(raw)
    if not isinstance(data,dict):raise ValueError("消息格式错误")
    return data


def parse_invite(text):
    if not isinstance(text,str) or len(text)>256:raise ValueError("请先复制朋友的房间地址")
    p=urlsplit(text.strip())
    if p.scheme!="pukey" or p.username or p.password or p.query or p.fragment:
        raise ValueError("请先复制 pukey:// 开头的房间地址")
    try:
        address=str(ipaddress.ip_address(p.hostname))
        port=p.port
    except (ValueError,TypeError):raise ValueError("房间地址或端口无效")
    code=p.path.strip("/")
    if not port or not 1024<=port<=65535 or len(code)!=16 or any(c not in "0123456789ABCDEF" for c in code):
        raise ValueError("房间地址或房间码无效")
    return address,port,code


def local_address():
    # Prefer a LAN interface over the default route, which may be a TUN proxy.
    candidates=[]
    try:
        for item in socket.getaddrinfo(socket.gethostname(),None,socket.AF_INET):
            address=item[4][0]
            ip=ipaddress.ip_address(address)
            if ip.is_private and not ip.is_loopback and not ip.is_link_local and not address.startswith("198.18."):
                candidates.append(address)
        if candidates:return sorted(set(candidates),key=lambda a:0 if a.startswith("192.168.") else 1)[0]
    except OSError:pass
    try:
        with socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as s:
            s.connect(("192.0.2.1",9));address=s.getsockname()[0]
            if not address.startswith("127."):return address
    except OSError:pass
    return "127.0.0.1"


def public_report(report):
    """Only completed public plays, revealed drink IDs and numeric scores."""
    def number(n):
        if type(n) is not int:
            raise ValueError("无效的战报数值")
        return n

    def pair(items):
        if not isinstance(items,list) or len(items)!=2:
            raise ValueError("无效的战报座位")
        return list(map(number,items))

    if not isinstance(report,dict) or not isinstance(report.get("rounds"),list):
        raise ValueError("无效的战报")
    result={k:pair(report.get(k)) for k in ("cards","cups","auto")}
    if "bonus" in report:
        result["bonus"]=pair(report["bonus"])
    result["rounds"]=[]
    for row in report["rounds"][-16:]:
        if (not isinstance(row,dict) or not isinstance(row.get("plays"),list)
                or not isinstance(row.get("drinks"),list) or len(row["drinks"])!=2
                or not all(isinstance(x,list) for x in row["drinks"])):
            raise ValueError("无效的回合记录")
        clean={k:pair(row.get(k)) for k in ("start","final","counts")}
        clean.update(turn=number(row.get("turn")),first=number(row.get("first")),
                     plays=[pair(p) for p in row["plays"][:24]],
                     drinks=[list(map(number,x[:2])) for x in row["drinks"]])
        if "bonus" in row:
            clean["bonus"]=pair(row["bonus"])
            events=row.get("events")
            if (not isinstance(events,list) or len(events)>2
                    or any(not 1<=number(i)<=8 for i in events)
                    or any(abs(i)>10 for i in clean["bonus"])):
                raise ValueError("无效的秘牌或事件")
            clean["events"]=list(events)
        result["rounds"].append(clean)
    return result


def public_snapshot(value):
    # Only the public table goes to spectators, including a spectating room owner.
    keys=("room_id","sequence","turn","native_phase","phase","actor","winner","settlement",
          "drink_offer","first_player","cup_first","card_uses","passes","reverse","board_revision","rules","normal_pick",
          "you","opponent","camera","limit","discard","skill_busy","seconds","automatic","picks","last_picker","surrender","party_info","forced")
    result={k:value[k] for k in keys if k in value}
    if "report" in value:result["report"]=public_report(value["report"])
    result.update(hand=[],coins=0,discard_selected=[],discard_required=0,selecting=False,
                  can_cancel=False,glasses=[],watching=True)
    # Rebuild public moves so that private targets cannot enter the replay.
    moves=value.get("moves")
    if isinstance(moves,list):
        result["moves"]=[{key:m[key] for key in ("turn","actor","card")}
            for m in moves[-24:] if isinstance(m,dict) and type(m.get("turn")) is int
            and m["turn"]>=0 and type(m.get("actor")) is int and m["actor"] in (0,1)
            and type(m.get("card")) is int and m["card"] in range(11)]
    event=value.get("special_event")
    if isinstance(event,dict) and event.get("kind")!="bonus" and (value.get("drink_offer") or event.get("proposals") or event.get("kind") in ("coin","coin_result")):
        result["special_event"]=event
    for cup in value.get("glasses",[]):
        visible={key:cup[key] for key in ("cup_id","selected_by","on_board","location","hidden","multiplier") if key in cup}
        visible.update(drink=0,known=False,opened=False,alcohol=0,final_alcohol=0,
                       result_alcohol=0,tp=0,label="",selectable=False)
        result["glasses"].append(visible)
    return result


class Agent:
    dedicated=False

    @property
    def local_member(self):
        return None if self.dedicated else self.owner_id

    def online(self):
        return list(self.links) if self.dedicated else [self.owner_id,*self.links]

    def __init__(self,bridge,verify_game=False):
        self.bridge=Path(bridge)
        self.out=self.bridge/"native-out";self.inbox=self.bridge/"native-in"
        if not self.dedicated:
            self.out.mkdir(parents=True,exist_ok=True);self.inbox.mkdir(exist_ok=True)
        identifier=self.bridge/"native-client-id.txt"
        if not self.dedicated:
            if not identifier.exists():identifier.write_text(uuid.uuid4().hex,encoding="ascii")
            self.client_id=identifier.read_text().strip()
        self.session=uuid.uuid4().hex
        self.game_session="" if self.dedicated else self.read_game_session()
        self.server=None;self.peer=None;self.links={};self.join_task=None
        self.owner_id=0
        self.muted=set();self.blocked=set()
        self.preparing=None;self.candidate=None
        self.staged=None
        self.last_snapshot=None
        self.room=None;self.error="";self.counter=0;self.seen=set()
        self._server_task=None;self.events=[];self.adapter=None
        self.chat=[];self.chat_serial=0;self.chat_last={}
        self.verify_game=verify_game
        self.game_hash=GAME_HASH if not verify_game else ""
        if verify_game:
            try:
                exe=self.bridge.parents[3]/"PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe"
                with exe.open("rb") as file:self.game_hash=hashlib.file_digest(file,"sha256").hexdigest()
            except (OSError,IndexError):self.error="未找到支持的原版游戏文件"
            if self.game_hash!=GAME_HASH:self.error="游戏版本不匹配，未启用对局适配"
            else:
                try:
                    from .native_adapter import NativeAdapter
                    self.adapter=NativeAdapter(exe)
                except (ValueError,OSError) as error:self.error=str(error);self.game_hash=""

    def state(self):
        return {"protocol":PROTOCOL,"agent_session":self.session,"room":self.room,
                "game_session":self.game_session,
                "error":self.error,"updated_at":time.time(),"events":self.events,"game_hash":self.game_hash,
                "game_pid":self.adapter.pid if self.adapter else None,"game_focused":self.game_focused()}

    def read_game_session(self):
        try:return (self.bridge/"native-game-session.txt").read_text(encoding="ascii").strip()
        except OSError:return ""

    def game_focused(self):
        if os.name!="nt" or not self.adapter:return False
        from ctypes import wintypes
        user=ctypes.WinDLL("user32",use_last_error=True)
        user.GetForegroundWindow.restype=wintypes.HWND
        user.GetWindowThreadProcessId.argtypes=[wintypes.HWND,ctypes.POINTER(wintypes.DWORD)]
        pid=wintypes.DWORD()
        user.GetWindowThreadProcessId(user.GetForegroundWindow(),ctypes.byref(pid))
        return pid.value==self.adapter.pid

    def write(self):atomic(self.bridge/"native-state.json",self.state())

    def event(self,kind,**data):
        self.counter+=1
        entry={"event":kind,"id":self.counter,"agent_session":self.session,
               "room_id":self.room["id"] if self.room else None,**data}
        self.events.append(entry);self.events=self.events[-64:]
        self.write()

    async def send_peer(self,value):
        if self.peer and not self.peer.is_closing():
            self.peer.write(frame(value))
            async with asyncio.timeout(3):
                await self.peer.drain()

    async def send_to(self, member, message):
        writer = self.links.get(member)
        if writer is None or writer.is_closing():
            return
        try:
            writer.write(frame(message))
            await asyncio.wait_for(writer.drain(), 2)
        except (OSError, asyncio.TimeoutError):
            writer.close()

    def seat_of(self, member):
        return self.players.index(member) if member in self.players else 2

    def update_roster(self):
        room = self.room
        online = set(self.online())
        room.update(owner_id=self.owner_id,member=self.owner_id,owner=True,muted=False)
        room.setdefault("wins_needed",2)
        room.setdefault("arena",0)
        room.setdefault("mode",0)
        for key,value in BASE.items():
            room.setdefault(key,value)
        # Persist the waiting order through moderator transfer. Rejoining
        # spectators go to the back, and players never queue for themselves.
        waiting = [i for i in self.identities if i in online and i not in self.players]
        queue = [i for i in room.get("queue",[]) if i in waiting]
        room["queue"] = queue + [i for i in waiting if i not in queue]
        if room.get("players")!=self.players:
            room.pop("series",None)
        room["players"] = list(self.players)
        room["members"] = [{"id": i, "online": i in online,"muted":i in self.muted} for i in self.identities]
        room["connected"] = [i in online for i in self.players]
        room["seat"] = self.seat_of(self.owner_id)

    async def publish(self):
        self.write()
        if self.server and self.room:
            await asyncio.gather(*(self.send_to(i, {"type":"room", "room":{
                **self.room, "seat":self.seat_of(i), "member":i, "owner":i==self.owner_id,"muted":i in self.muted
            }}) for i in list(self.links)))

    async def host(self,port=38172,bind="0.0.0.0"):
        if self.game_hash!=GAME_HASH:raise ValueError("游戏版本不匹配，无法创建房间")
        await self.leave()
        self.error=""
        self.identities={0:self.client_id}
        self.owner_id=0;self.muted=set();self.blocked=set()
        self.member_numbers={self.client_id:0}
        self.next_member=1
        self.players=[0,-1]
        self.chat=[];self.chat_serial=0;self.chat_last={}
        self.server=await asyncio.start_server(self.accept,bind,port,limit=LIMIT)
        actual=self.server.sockets[0].getsockname()[1]
        code=secrets.token_hex(8).upper()
        self.room={"id":uuid.uuid4().hex,"member":0,"owner":True,"phase":"lobby",
                   "ready":[False,False],"revision":0,"capacity":4,"alcohol_limit":19,"hand_limit":4,
                   "invite":f"pukey://{local_address()}:{actual}/{code}","port":actual}
        self._code=code
        self.update_roster()
        self.event("room_created")
        await self.publish()

    def add_member(self,identity,writer):
        if identity in self.blocked:raise ValueError("已被房主移出本房间")
        if self.preparing:raise ValueError("正在转让房主，请稍后再试")
        member=next((i for i,key in self.identities.items() if key==identity),None)
        if (member is not None and member==self.local_member) or member in self.links:
            raise ValueError("该成员已经在房间中")
        joining = member is None
        if joining:
            if len(self.identities)>=self.room["capacity"]:
                raise ValueError("房间已满")
            if identity not in self.member_numbers:
                self.member_numbers[identity]=self.next_member
                self.next_member+=1
            member=self.member_numbers[identity]
            self.identities[member]=identity
        self.links[member]=writer
        # Existing spectators reconnecting during a handoff stay off the table.
        if joining and self.room["phase"] in ("lobby","finished") and -1 in self.players and member not in self.players:
            self.players[self.players.index(-1)]=member
            self.room["revision"]+=1
        self.update_roster()
        return member

    def authenticate(self, code):
        if not isinstance(code,str) or not code.isascii() or not secrets.compare_digest(code,self._code):
            raise ValueError("房间码不正确")

    async def accept(self,reader,writer):
        member=None
        server=self.server
        reason="对方离开房间"
        try:
            hello=await asyncio.wait_for(receive(reader),5)
            code=hello.get("code")
            if server is not self.server or not self.room: return
            if hello.get("type")!="join" or hello.get("protocol")!=PROTOCOL or hello.get("game_hash")!=GAME_HASH:
                raise ValueError("游戏或联机补丁版本不一致")
            self.authenticate(code)
            identity=hello.get("client_id")
            if not isinstance(identity,str) or len(identity)!=32 or any(c not in "0123456789abcdef" for c in identity):raise ValueError("客户端编号无效")
            if identity in self.blocked:
                writer.write(frame({"type":"kicked"}));await writer.drain();return
            member=self.add_member(identity,writer)
            self.event("peer_connected",member=member)
            await self.publish()
            if self.last_snapshot and self.room and self.room["phase"]=="playing":
                await self.deliver_snapshot(member,self.last_snapshot)
            while self.links.get(member) is writer:
                data=await asyncio.wait_for(receive(reader),8)
                if self.links.get(member) is not writer:break
                kind=data.get("type")
                if kind=="ping":continue
                if kind=="handoff_ready":
                    self.handoff_reply(member,data)
                    continue
                if kind=="leave":break
                try:
                    await self.member_input(member,data)
                except ValueError as error:
                    await self.send_to(member,{"type":"rejected","error":str(error),"request_id":data.get("request_id")})
        except (ValueError,ConnectionError,OSError,asyncio.TimeoutError) as error:
            reason=str(error) or "等待成员心跳超时"
            try:
                if not writer.is_closing():
                    writer.write(frame({"type":"error","error":reason}))
                    await asyncio.wait_for(writer.drain(),1)
            except (OSError,asyncio.TimeoutError):pass
        finally:
            if member is not None and self.links.get(member) is writer:
                del self.links[member]
                seat=self.seat_of(member)
                # Preserve a disconnected player's place while a game is in progress.
                if seat==2 or self.room["phase"] in ("lobby","finished"):
                    del self.identities[member]
                    if seat<2:
                        self.players[seat]=-1
                        self.room["revision"]+=1
                        self.room["ready"]=[False,False]
                self.update_roster()
                self.event("peer_disconnected",member=member,reason=reason)
                await self.publish()
            writer.close()
            try:await writer.wait_closed()
            except OSError:pass

    def end_round(self,reason):
        previous=self.room["id"]
        self.room.update(id=uuid.uuid4().hex,phase="lobby",aborted=previous,
                         notice=reason,ready=[False,False],chat=[])
        for key in ("winner","first_player","initialized"):
            self.room.pop(key,None)
        self.last_snapshot=None;self.chat=[]
        for i in list(self.identities):
            if i!=self.local_member and i not in self.links:
                del self.identities[i]
                if i in self.players:self.players[self.players.index(i)]=-1

    async def manage(self,data):
        if not self.server or not self.room or self.preparing:
            raise ValueError("仅当前房主可以管理房间")
        if data.get("room_id")!=self.room["id"]:
            raise ValueError("对局已变化，请重新打开房主管理")
        op=data.get("op");target=data.get("target")
        active=self.room["phase"] in ("initializing","playing")
        if op=="end":
            if not active:raise ValueError("当前没有进行中的对局")
            self.end_round("房主已结束本局，未计胜负。")
        else:
            if type(target) is not int or target==self.owner_id or target not in self.identities:
                raise ValueError("请选择其他房间成员")
            if op=="transfer":
                await self.transfer(target)
                return
            if op=="mute":self.muted.add(target)
            elif op=="unmute":self.muted.discard(target)
            elif op=="kick":
                self.blocked.add(self.identities.pop(target))
                self.muted.discard(target)
                writer=self.links.pop(target,None)
                if target in self.players:
                    self.players[self.players.index(target)]=-1
                    self.room["ready"]=[False,False]
                    if active:self.end_round(f"{target+1}号已被移出，本局结束，未计胜负。")
                if writer:
                    try:writer.write(frame({"type":"kicked"}))
                    except OSError:pass
                    writer.close()
            else:raise ValueError("不支持的管理操作")
        self.room["revision"]+=1
        self.update_roster()
        await self.publish()

    # Transfer TCP ownership only after every member has opened a working
    # connection to the candidate. The old sockets stay live until commit.
    def clear_candidate(self):
        if self.candidate:
            server,gate,_=self.candidate
            server.close();gate.set();self.candidate=None
        if self.staged:
            self.staged[1].close();self.staged=None

    async def prepare_listener(self,token):
        self.clear_candidate()
        address=self.peer.get_extra_info("sockname")[0]
        gate=asyncio.Event()
        async def handle(reader,writer):
            if not gate.is_set():
                try:
                    writer.write(frame(dict(handoff=token)))
                    await asyncio.wait_for(gate.wait(),8)
                except (OSError,asyncio.TimeoutError):
                    writer.close();return
            if self.server is server:await self.accept(reader,writer)
            else:writer.close()
        try:server=await asyncio.start_server(handle,address,38172,limit=LIMIT)
        except OSError:server=await asyncio.start_server(handle,address,0,limit=LIMIT)
        self.candidate=(server,gate,token)
        return server.sockets[0].getsockname()[1]

    async def stage_connection(self,invite,token):
        address,port,_=parse_invite(invite)
        if not ipaddress.ip_address(address).is_private:raise ValueError("请使用局域网转让房主")
        self.clear_candidate()
        reader,writer=await asyncio.wait_for(asyncio.open_connection(address,port,limit=LIMIT),2)
        try:
            if (await asyncio.wait_for(receive(reader),1)).get("handoff")!=token:
                raise ValueError("新房主连接校验失败")
        except BaseException:
            writer.close();raise
        self.staged=(reader,writer,token)

    def handoff_reply(self,member,data):
        if self.preparing and self.preparing[0]==data.get("token"):
            pending=self.preparing[1].get(member)
            if pending and not pending.done():pending.set_result(data.get("port"))

    async def transfer(self,target):
        if self.room["phase"]=="initializing" or len(self.identities)!=len(self.links)+1:
            raise ValueError("请等待全员连接和对局加载完成")
        links=dict(self.links)
        token=secrets.token_hex(16)
        waiters={i:asyncio.get_running_loop().create_future() for i in links}
        self.preparing=(token,waiters)
        committed=False
        try:
            await self.send_to(target,dict(type="prepare_host",token=token))
            port=await asyncio.wait_for(waiters[target],2)
            if type(port) is not int or not 1024<=port<=65535:raise ValueError("新房主无法开启房间")
            address=links[target].get_extra_info("peername")[0]
            invite=f"pukey://{address}:{port}/{secrets.token_hex(8).upper()}"
            others=[i for i in links if i!=target]
            await asyncio.gather(*(self.send_to(i,dict(type="prepare_link",token=token,invite=invite)) for i in others))
            await self.stage_connection(invite,token)
            answers=await asyncio.wait_for(asyncio.gather(*(waiters[i] for i in others)),3)
            if self.links!=links or not all(x is True for x in answers):
                raise ValueError("有成员无法连接新房主，保留原房主")
            room=dict(self.room,owner_id=target,invite=invite,port=port,revision=self.room["revision"]+1)
            room["members"]=[{**m,"muted":False} if m["id"]==target else m for m in room["members"]]
            if room["phase"]!="playing":room["ready"]=[False,False]
            # A snapshot continues to be published by seat A. Private state
            # is never included in the handoff control frames.
            payload=dict(type="take_host",token=token,room=room,identities=self.identities,
                         numbers=self.member_numbers,next_member=self.next_member,serial=self.chat_serial,
                         muted=list(self.muted-{target}),blocked=list(self.blocked))
            if len(frame(payload))>=LIMIT:raise ValueError("房间历史过长，无法转让")
            links[target].write(frame(payload))
            for i in others:links[i].write(frame(dict(type="switch_host",token=token,invite=invite)))
            committed=True
            self.server.close();self.server=None
            self.links.clear()
            for writer in links.values():writer.close()
            self.room={**room,"owner":False}
            self.owner_id=target
            self.last_snapshot=None
            self.write()
            self.join_task=asyncio.create_task(self.join_loop(parse_invite(invite)))
        except (asyncio.TimeoutError,OSError) as exc:
            raise ValueError("新房主连接失败，保留原房主") from exc
        finally:
            self.preparing=None
            if not committed:
                self.clear_candidate()
                await asyncio.gather(*(self.send_to(i,dict(type="cancel_host")) for i in links))

    async def adopt(self,msg):
        if not self.candidate or self.candidate[2]!=msg.get("token"):raise ValueError("房主转让已过期")
        server,gate,_=self.candidate
        room=msg["room"]
        if room["owner_id"]!=self.room["member"] or room["id"]!=self.room["id"]:
            raise ValueError("房间已变化")
        self.owner_id=room["owner_id"]
        self._code=parse_invite(room["invite"])[2]
        self.member_numbers=msg["numbers"];self.next_member=msg["next_member"]
        self.identities={int(k):v for k,v in msg["identities"].items()}
        self.muted=set(msg["muted"]);self.blocked=set(msg["blocked"])
        self.players=list(room["players"]);self.room=room
        self.chat=room.get("chat",[]);self.chat_serial=msg["serial"];self.chat_last={}
        self.server=server;self.candidate=None;self.join_task=None
        self.update_roster()
        self.event("host_changed")
        gate.set()

    async def configure(self,data):
        if not self.server or not self.room or self.room["phase"] not in ("lobby","finished"):
            raise ValueError("仅房主可在开局前设置房间")
        changes=changes_for(self.room,data)
        if changes.get("capacity",8)<len(self.identities):
            raise ValueError("房间上限不能小于当前人数")
        players=data.get("players")
        if data.get("random") is True:
            pool=self.online()
            if len(pool)<2:raise ValueError("请等待至少两名成员")
            players=secrets.SystemRandom().sample(pool,2)
        if players is not None:
            if (not isinstance(players,list) or len(players)!=2 or
                    any(type(i) is not int or i not in self.online() for i in players) or players[0]==players[1]):
                raise ValueError("请选择两名不同的在线成员")
            self.players=list(players)
        elif not changes:
            raise ValueError("缺少设置")
        if any(self.room[k]!=v for k,v in changes.items() if k!="capacity"):
            self.room.pop("series",None)
        self.room.update(changes)
        self.room["revision"]+=1
        self.room["ready"]=[False,False]
        self.update_roster()
        await self.publish()

    async def member_input(self,member,data):
        seat=self.seat_of(member)
        kind=data.get("type")
        if kind=="chat":
            await self.accept_chat(seat,data.get("text"),member)
            return
        if seat==2:
            raise ValueError("观众不能操作牌桌")
        if kind=="control":
            if self.room["phase"]!="playing" or data.get("room_id")!=self.room["id"]:
                raise ValueError("对局已变化")
            if not all(self.room["connected"]) or self.room.get("resigned") is not None:
                raise ValueError("对局暂不可操作")
            op=data.get("op")
            if op=="surrender":
                self.room["resigned"]=seat
                self.room["pause_votes"]=[False,False]
            elif op in ("pause","skip","resume"):
                if op=="resume":
                    self.room["pause_votes"]=[False,False]
                else:
                    votes=self.room[op+"_votes"]
                    votes[seat]=not votes[seat]
            else:raise ValueError("无效的对局设置")
            await self.publish()
        elif kind=="ready":
            if data.get("revision",self.room["revision"])!=self.room["revision"]:
                raise ValueError("房间设置已更新，请重新准备")
            await self.ready(seat)
        elif kind=="action":
            if self.room["phase"]!="playing" or not all(self.room["connected"]):
                raise ValueError("对局尚未就绪")
            if all(self.room["pause_votes"]) or self.room.get("resigned") is not None:
                raise ValueError("暂停或结算期间不能操作")
            payload=self.validate_action(data.get("action"))
            if payload["room_id"]!=self.room["id"]:raise ValueError("操作属于上一局对战")
            authority=self.players[0]
            if authority==self.local_member:
                self.event("remote_action",seat=seat,action=payload)
            else:
                await self.send_to(authority,{"type":"remote_action","seat":seat,"action":payload})
        elif kind=="initialized":
            if self.room["phase"]=="playing":return
            if self.room["phase"]!="initializing":raise ValueError("对局没有等待初始化")
            self.room["initialized"][seat]=True
            await self.try_started()
        elif kind=="snapshot" and seat==0:
            snapshot=data.get("snapshot")
            if self.room["phase"]!="playing" or not isinstance(snapshot,dict) or len(frame(snapshot))>32768:
                raise ValueError("对局状态无效")
            if snapshot.get("room_id",self.room["id"])!=self.room["id"]:raise ValueError("状态属于上一局对战")
            if "report" in snapshot:
                snapshot=dict(snapshot,report=public_report(snapshot["report"]))
            self.last_snapshot=snapshot
            await asyncio.gather(*(self.deliver_snapshot(i,snapshot) for i in self.online()))
        elif kind=="match_finished" and seat==0 and self.room["phase"]=="playing":
            winner=data.get("winner")
            if self.room.get("resigned") is not None:winner=1-self.room["resigned"]
            if type(winner) is not int or winner not in (-1,0,1):raise ValueError("胜负状态无效")
            if data.get("room_id")!=self.room["id"]:
                raise ValueError("结算属于上一局对战")
            series=self.room["series"]
            series["overtime"]=winner<0
            if winner>=0:
                series["score"][winner]+=1
                if series["score"][winner]>=self.room["wins_needed"]:
                    series["champion"]=winner
            self.room.update(phase="finished",winner=winner,ready=[False,False])
            # Result delivery must survive a socket closing between the last
            # frame and the verdict. Never put a seat's hand in room state.
            final=self.last_snapshot
            if final and final.get("winner")==winner and final.get("room_id")==self.room["id"]:
                self.room["verdict"]={k:final[k] for k in
                    ("room_id","winner","turn","phase","you","opponent","report","surrender") if k in final}
            if self.room["arena"] and "champion" in series and self.room["queue"] and all(self.room["connected"]):
                self.players=rotation(self.players,self.room["queue"],self.room["arena"],winner)
                self.room["revision"]+=1
                self.update_roster()
            self.last_snapshot=None
            self.event("finished",winner=winner)
            await self.publish()
        else:
            raise ValueError("当前座位不能执行该操作")

    async def deliver_snapshot(self,member,snapshot):
        seat=self.seat_of(member)
        if seat==0:return
        value=public_snapshot(snapshot) if seat==2 else snapshot
        if member==self.local_member:
            self.event("snapshot",snapshot=value)
        else:
            await self.send_to(member,{"type":"snapshot","snapshot":value})

    @staticmethod
    def validate_action(data):
        if not isinstance(data,dict) or data.get("kind") not in ("card","glass","end_phase","discard","event","cancel_trick"):
            raise ValueError("无效操作")
        if not isinstance(data.get("id"),str) or len(data["id"])>96:raise ValueError("操作编号无效")
        if not isinstance(data.get("turn"),int) or isinstance(data["turn"],bool) or data["turn"]<0:
            raise ValueError("回合编号无效")
        result={"kind":data["kind"],"id":data["id"],"turn":data["turn"]}
        room=data.get('room_id')
        if not isinstance(room,str) or len(room)!=32 or any(c not in '0123456789abcdef' for c in room):raise ValueError("对局编号无效")
        result['room_id']=room
        if data['kind']=='event':
            event=data.get('event_id');choice=data.get('choice')
            if not isinstance(event,str) or not 1<=len(event)<=96:raise ValueError("特殊事件编号无效")
            if type(choice) is not int or not 0<=choice<16:raise ValueError("特殊事件选项无效")
            result.update(event_id=event,choice=choice)
            if 'frame' in data:
                if type(data['frame']) is not int or not 0<=data['frame']<4096:raise ValueError("硬币动画帧无效")
                result['frame']=data['frame']
        required={"card":"card","discard":"card","glass":"glass"}.get(data["kind"])
        if required and required not in data:raise ValueError("操作缺少目标")
        for name,maximum in (("card",32),("glass",16)):
            if name in data:
                value=data[name]
                if not isinstance(value,int) or isinstance(value,bool) or not 0<=value<maximum:raise ValueError("目标编号无效")
                result[name]=value
        if data["kind"]=="glass":
            cup=data.get("cup_id");revision=data.get("board_revision")
            if not isinstance(cup,str) or not 1<=len(cup)<=64:raise ValueError("酒杯编号无效")
            if type(revision) is not int or revision<0:raise ValueError("牌桌版本无效")
            result.update(cup_id=cup,board_revision=revision)
        return result

    async def accept_chat(self,seat,text,member=None):
        if member is None:member=self.players[seat]
        if member in self.muted:raise ValueError("你已被房主禁言")
        if not self.room or not all(self.room["connected"]):raise ValueError("尚未连接另一名玩家")
        if not isinstance(text,str):raise ValueError("聊天内容无效")
        text="".join(c for c in text if c.isprintable()).strip()
        if not text or len(text)>256:raise ValueError("聊天内容需为1至256字")
        now=time.monotonic()
        if now-self.chat_last.get(member,-1)<.35:raise ValueError("聊天发送过快")
        self.chat_last[member]=now;self.chat_serial+=1
        item={"id":self.chat_serial,"seat":seat,"member":member,"text":text,"room_id":self.room["id"]}
        self.chat.append(item);self.chat=self.chat[-40:]
        self.room["chat"]=self.chat
        self.event("chat",message=item)
        await self.publish()

    async def ready(self,seat):
        if self.preparing:raise ValueError("正在转让房主")
        if not self.server or not self.room:raise ValueError("房间尚未建立")
        if self.room["phase"] not in ("lobby","finished"):raise ValueError("对局已经开始")
        if not all(self.room["connected"]):raise ValueError("请先选定两名在线玩家")
        self.room["ready"][seat]=True
        if not all(self.room["ready"]):
            await self.publish()
            return
        if self.room["phase"]=="finished":
            self.room["id"]=uuid.uuid4().hex
            self.room.pop("winner",None)
            self.room.pop("verdict",None)
        self.last_snapshot=None
        self.chat=[];self.chat_last={}
        series=self.room.get("series")
        if not series or "champion" in series:
            series=self.room["series"]={"game":1,"score":[0,0],"opening":secrets.randbelow(2)}
        elif "aborted" not in self.room:
            series["game"]+=1
        self.room.pop("aborted",None)
        first=(series["opening"]+series["game"]-1)%2
        self.room.pop("resigned",None)
        self.room.update(first_player=first,chat=[],phase="initializing",initialized=[False,False],
                         pause_votes=[False,False],skip_votes=[False,False])
        self.event("start",seat=self.room["seat"],room_id=self.room["id"],first_player=self.room["first_player"])
        await self.publish()
        await asyncio.gather(*(self.send_to(i,{"type":"start","seat":self.seat_of(i),
            "room_id":self.room["id"],"first_player":self.room["first_player"]}) for i in list(self.links)))

    async def try_started(self):
        if self.room and all(self.room.get("initialized",[False,False])):
            self.room["phase"]="playing"
            self.event("playing")
            await self.publish()

    async def join(self,invite,password=''):
        if self.game_hash!=GAME_HASH:raise ValueError("游戏版本不匹配，无法加入房间")
        from .direct import endpoint_for
        endpoint=endpoint_for(invite,password)
        await self.leave();self.error=""
        self.join_task=asyncio.create_task(self.join_loop(endpoint))

    async def join_loop(self,endpoint):
        address,port,code=endpoint[:3]
        direct=len(endpoint)==4
        while self.join_task is asyncio.current_task():
            writer=None
            try:
                if direct:
                    from .direct import connect
                    reader,writer,pin=await asyncio.wait_for(connect(address,port,self.bridge),6)
                elif self.staged:
                    reader,writer,_=self.staged;self.staged=None
                else:
                    reader,writer=await asyncio.wait_for(asyncio.open_connection(address,port,limit=LIMIT),5)
                self.peer=writer
                await self.send_peer({"type":"join","protocol":PROTOCOL,"game_hash":GAME_HASH,"code":code,"client_id":self.client_id})
                last_data=time.monotonic();last_ping=0
                while self.join_task is asyncio.current_task():
                    try:
                        # Keep reads in the joining task so leave() wins a concurrent disconnect.
                        async with asyncio.timeout(.2):
                            message=await receive(reader)
                        last_data=time.monotonic();kind=message.get("type")
                        if direct and kind in ("prepare_host","prepare_link","switch_host","take_host"):
                            raise ValueError("独立服务器不支持切换连接")
                        if kind=="error":raise ValueError(message.get("error","连接失败"))
                        if kind=="kicked":
                            self.error="已被房主移出本房间";self.room=None
                            self.event("kicked");return
                        if kind=="room":
                            incoming=message["room"]
                            if bool(incoming.get("dedicated"))!=direct:
                                raise ValueError("服务器类型不匹配")
                            if direct:
                                if pin:
                                    pin()
                                    pin=None
                                incoming["invite"]=endpoint[3]
                            self.room=incoming;self.owner_id=self.room["owner_id"];self.error=""
                        elif kind in ("prepare_host","prepare_link") and self.room:
                            token=message["token"]
                            try:
                                if kind=="prepare_host":result=await self.prepare_listener(token)
                                else:await self.stage_connection(message["invite"],token);result=True
                            except (ValueError,OSError,asyncio.TimeoutError):result=False
                            await self.send_peer(dict(type="handoff_ready",token=token,port=result))
                        elif kind=="cancel_host":self.clear_candidate()
                        elif kind=="take_host":
                            await self.adopt(message);return
                        elif kind=="switch_host" and self.staged and self.staged[2]==message.get("token"):
                            address,port,code=parse_invite(message["invite"])
                            break
                        elif kind in ("configured","managed") and direct:
                            self.event(kind,request_id=message.get("request_id"))
                        elif kind=="rejected":
                            self.event("command_failed" if message.get("request_id") else "input_rejected",
                                       request_id=message.get("request_id"),error=message["error"])
                        elif kind=="start":self.event("start",seat=message["seat"],room_id=message["room_id"],first_player=message["first_player"])
                        elif kind=="playing":self.event("playing")
                        elif kind=="remote_action" and self.room and self.room["seat"]==0:
                            self.event("remote_action",seat=message["seat"],action=self.validate_action(message.get("action")))
                        elif kind=="snapshot":self.event("snapshot",snapshot=message["snapshot"])
                        elif kind=="finished":
                            if self.room:self.room["phase"]="finished";self.room["winner"]=message["winner"]
                            self.event("finished",winner=message["winner"])
                        else:raise ValueError("不支持的消息")
                        self.write()
                    except asyncio.TimeoutError:pass
                    if time.monotonic()-last_data>5:raise ConnectionError("房主未响应")
                    if time.monotonic()-last_ping>1:
                        await self.send_peer({"type":"ping"});last_ping=time.monotonic()
            except (ValueError,OSError,ConnectionError,asyncio.TimeoutError) as error:
                self.error=str(error) or "连接房主超时"
                if self.room and self.room["connected"][0]:
                    self.room["connected"][0]=False
                    self.event("peer_disconnected",reason=self.error)
                else:
                    self.write()
            finally:
                if self.peer is writer:self.peer=None
                if writer:writer.close()
                if self.candidate and not self.server:self.clear_candidate()
            if direct and (not self.room or "证书" in self.error):return
            if self.staged:continue
            await asyncio.sleep(1)

    async def leave(self):
        self.clear_candidate()
        if self.join_task:
            task=self.join_task;self.join_task=None;task.cancel()
            try:await task
            except asyncio.CancelledError:pass
        if self.peer:self.peer.close();self.peer=None
        if self.server:
            self.server.close()
            for writer in self.links.values():writer.close()
            self.links.clear()
            await self.server.wait_closed()
            self.server=None
        self.last_snapshot=None
        self.room=None;self.write()

    @staticmethod
    def latest_version():
        import re
        from urllib.request import Request,urlopen
        from . import VERSION
        request=Request("https://api.github.com/repos/teliking/PukeyTogether/releases?per_page=10",
                        headers={"User-Agent":"PukeyTogether/"+VERSION})
        with urlopen(request,timeout=6) as response:
            entries=json.loads(response.read(1024*1024))
        for entry in entries:
            tag=entry.get("tag_name","")
            if not entry.get("draft") and re.fullmatch(r"v[0-9]+[.][0-9]+[.][0-9]+(?:-preview[.][0-9]+)?",tag):
                return tag
        raise ValueError("未找到版本")

    async def check_version(self,request_id):
        from . import VERSION
        try:
            tag=await asyncio.to_thread(self.latest_version)
            message="当前 v"+VERSION+"  ·  最新 "+tag
            message+="\n"+("已是最新版本" if tag=="v"+VERSION else "请前往 GitHub Releases 核对并下载")
        except Exception:
            message="当前 v"+VERSION+" · 无法检查更新，请稍后再试"
        self.event("version",request_id=request_id,message=message)

    async def command(self,data):
        kind=data.get("type")
        if kind in ("defer_ai","restore_ai"):
            # Local file commands only; accept()/join_loop() never dispatch here.
            from .native_adapter import NativeAdapter
            if kind=="defer_ai":
                if self.adapter and not self.adapter.alive():self.adapter.close();self.adapter=None
                if not self.adapter:
                    exe=self.bridge.parents[3]/"PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe"
                    self.adapter=NativeAdapter(exe)
                self.adapter.defer(data.get("entry"),data.get("address"))
            elif self.adapter:self.adapter.restore()
            self.event("adapter_ready",request_id=data.get("request_id"),paused=kind=="defer_ai")
        elif kind=="version":
            if not getattr(self,"version_task",None) or self.version_task.done():
                self.version_task=asyncio.create_task(self.check_version(data.get("request_id")))
        elif kind=="host":await self.host()
        elif kind=="join":await self.join(data.get("invite"),data.get("password",""))
        elif kind=="leave":await self.leave()
        elif kind in ("manage","configure") and self.room and self.room.get("dedicated"):
            if not self.room["owner"] or not self.peer:raise ValueError("仅当前房主可以管理房间")
            await self.send_peer(dict(data,room_id=self.room["id"]))
        elif kind=="manage":
            await self.manage(data)
            self.event("managed",request_id=data.get("request_id"))
        elif kind=="configure":
            await self.configure(data)
            self.event("configured",request_id=data.get("request_id"))
        elif kind in ("ready","initialized","chat","action","snapshot","match_finished","control"):
            if not self.room:raise ValueError("尚未连接房间")
            seat=self.room["seat"]
            if kind=="chat" and self.room.get("muted"):raise ValueError("你已被房主禁言")
            if kind=="ready":data.setdefault("revision",self.room["revision"])
            if kind=="match_finished":data.setdefault("room_id",self.room["id"])
            if kind!="chat" and seat==2:raise ValueError("观众不能操作牌桌")
            if kind in ("snapshot","match_finished") and seat!=0:raise ValueError("当前座位不能发布状态")
            if kind=="action":
                payload=self.validate_action(data.get("action"))
                if payload["room_id"]!=self.room["id"]:raise ValueError("操作属于上一局对战")
                if self.room["phase"]!="playing" or not all(self.room["connected"]):raise ValueError("对局尚未就绪")
                data={"type":"action","action":payload}
            if self.server:
                await self.member_input(self.owner_id,data)
            elif self.peer:
                await self.send_peer(data)
            else:
                raise ValueError("尚未连接房间")
        else:raise ValueError("不支持的本地命令")

    async def run(self):
        try:
            while True:
                if self.verify_game and self.adapter and not self.adapter.alive():
                    self.error="游戏已退出";await self.leave();break
                self.game_session=self.read_game_session()
                for path in sorted(self.out.glob("*.json"))[:32]:
                    data=None
                    try:
                        if path.stat().st_size>32768:raise ValueError("命令过大")
                        data=json.loads(path.read_text(encoding="utf-8"))
                        if not isinstance(data,dict):raise ValueError("命令格式错误")
                        if self.verify_game:
                            session_file=self.bridge/"native-game-session.txt"
                            if not session_file.exists() or data.get("game_session")!=session_file.read_text(encoding="ascii").strip():continue
                        await self.command(data)
                    except (ValueError,KeyError,TypeError,OSError,ConnectionError) as error:
                        self.error=str(error)
                        if isinstance(locals().get("data"),dict) and data.get("request_id"):
                            self.event("command_failed",request_id=data["request_id"],error=self.error)
                    finally:path.unlink(missing_ok=True)
                try:await self.publish()
                except (OSError,ConnectionError,asyncio.TimeoutError):
                    if self.peer:self.peer.close()
                await asyncio.sleep(.2)
        finally:
            await self.leave()
            if self.adapter:self.adapter.close()


def acquire_mutex(bridge):
    if os.name!="nt":return None
    from ctypes import wintypes
    k=ctypes.WinDLL("kernel32",use_last_error=True)
    k.CreateMutexW.argtypes=[ctypes.c_void_p,wintypes.BOOL,wintypes.LPCWSTR]
    k.CreateMutexW.restype=wintypes.HANDLE
    handle=k.CreateMutexW(None,False,"Local\\PukeyNative_"+hashlib.sha256(str(Path(bridge).resolve()).encode()).hexdigest()[:24])
    if ctypes.get_last_error()==183:raise SystemExit(0)
    return handle
