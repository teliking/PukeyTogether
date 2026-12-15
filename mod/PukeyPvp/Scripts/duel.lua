-- Native seats are 1/2. The wire and the opening draw use 0/1.
local M={}
function M.first(opening,turn,reverse)
    return (opening+turn+(reverse and 1 or 0))%2
end
function M.new(opening,turn,history,limit)
    return {limit=limit or 2,plays={},history=history or {},turn=turn,seat=2-M.first(opening,turn),used={0,0},passes=0,closed={false,false}}
end
-- NotifyTrickUsed can fire before a target is confirmed. Don't advance until
-- the skill, cancellation window and all its native sub-events have closed.
function M.locked(d)
    return d and (d.pending or d.ending or (d.submittedUntil or 0)>os.clock())
end
function M.cancel(d)
    d.pending=nil;d.ending=nil;d.readyAt=nil;d.submittedUntil=nil
end
function M.commit(d,id)
    if d.done or d.pending or not id or id<1 or id>10 then return end
    d.pending=id
end
function M.finish(d)
    local seat=d.seat
    if d.done then return end
    local id=d.pending
    -- Store only completed actions, never the inspected cup, card slot or result.
    d.history[#d.history+1]={turn=d.turn,actor=seat-1,card=id or 0}
    if #d.history>24 then table.remove(d.history,1) end
    if id then
        d.plays[#d.plays+1]=d.history[#d.history]
        d.used[seat]=d.used[seat]+1
        d.closed[seat]=(d.limit>0 and d.used[seat]>=d.limit) or id==2 or id==5 or id==6 or id==9
        d.passes=0
    else
        d.passes=d.passes+1
    end
    M.cancel(d)
    local other=3-seat
    if d.closed[other] then d.passes=d.passes+1;other=seat end
    d.done=d.passes>=2 or (d.closed[1] and d.closed[2])
    if not d.done then d.seat=other;return other end
end
local names={[0]="跳过","查验","双杯双饮","冷静","恶魔的祝福","错乱之钟","碎杯破局","兴奋剂","天堂地狱","呕吐之吻",[10]="重置一饮"}
function M.describe(entry,session)
    local who=entry.actor==session.seat and "你" or "对方"
    if session.seat==2 then who=(session.players[entry.actor+1]+1).."号" end
    return who.." · "..(names[entry.card] or "出牌")
end
function M.required(double,skipped)
    return skipped and 0 or double and 2 or 1
end
function M.nextPick(first,counts,need)
    local other=3-first
    if counts[first]>=need[first] then
        if counts[other]<need[other] then return other end
    elseif counts[other]>=need[other] or counts[first]<=counts[other] then
        return first
    else return other end
end
function M.bust(host,guest)
    local a=host.AlcoholCurrent-host.AlcoholMax
    local b=guest.AlcoholCurrent-guest.AlcoholMax
    if a==b then return -1 end
    return a<b and 0 or 1
end
return M
