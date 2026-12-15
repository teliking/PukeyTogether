-- Record confirmed plays and revealed drinks only. The authority sends both
-- perspectives together, so a reconnect never has to infer missed actions.
local M={games={}}
local json=require("json")
local drinks={"味美思","龙舌兰","水","生命之水","苦艾酒","蜂蜜酒","杏仁酒","伏特加","君度","阿夸维特","波本","阿斯塔"}
function M.new()
    return {cards={0,0},cups={0,0},auto={0,0},rounds={}}
end
function M.capture(r,v,plays,party)
    local rows=r.rounds
    local row=rows[#rows]
    if not row or row.turn~=v.turn then
        if #rows>=16 then table.remove(rows,1) end
        row={turn=v.turn,plays={},counts={0,0},drinks={{},{}},start={v.opponent.alcohol,v.you.alcohol}}
        rows[#rows+1]=row
    end
    row.first=v.cup_first
    if party and party.turn==v.turn and party.done and not row.bonus then
        row.bonus={0,0};row.events={}
        r.bonus=r.bonus or {0,0}
        for seat,c in ipairs(party.choices) do
            if c.card>0 then
                row.bonus[seat]=c.cancelled and -c.card or c.card
                r.bonus[seat]=r.bonus[seat]+1
            end
        end
        for i=1,8 do if party.events[i] then row.events[#row.events+1]=i end end
    end
    local n=0
    for _,move in ipairs(plays or v.moves or {}) do
        if move.turn==v.turn and move.card>0 then
            n=n+1
            if not row.plays[n] then
                row.plays[n]={move.actor,move.card}
                r.cards[move.actor+1]=r.cards[move.actor+1]+1
            end
        end
    end
    row.final={v.opponent.alcohol,v.you.alcohol}
    if v.settlement then
        for i,side in ipairs({v.settlement.host,v.settlement.guest}) do
            r.cups[i]=r.cups[i]+side.count-row.counts[i]
            row.counts[i]=side.count
            for j,d in ipairs(side.drinks or {}) do row.drinks[i][j]=d.id end
        end
    end
    v.report=r
end
function M.init(dir)
    M.file=dir.."battle-history.json"
    local f=io.open(M.file,"rb")
    if not f then return end
    local ok,games=pcall(json.decode,f:read("*a"));f:close()
    if ok and type(games)=="table" then M.games=games end
end
function M.save(s,v)
    if s.seat==2 or not v.report then return end
    for _,g in ipairs(M.games) do if g.id==s.roomId then return end end
    local game={id=s.roomId,seat=s.seat,winner=v.winner,opening=s.firstPlayer,time=os.date("%m-%d %H:%M"),
        score={v.opponent.alcohol,v.you.alcohol},report=v.report,overtime=s.series and s.series.overtime}
    table.insert(M.games,1,game)
    while #M.games>30 do table.remove(M.games) end
    if M.file then
        local encoded=json.encode(M.games)
        local f=assert(io.open(M.file,"wb"))
        assert(f:write(encoded));assert(f:close())
    end
end
function M.summary(r,seat)
    local a=seat==1 and 2 or 1
    local b=3-a
    local bonus=r.bonus or {0,0}
    return string.format("%s  ·  出牌 %d/%d  ·  饮酒 %d/%d 杯  ·  超时 %d/%d",
        seat==2 and "甲/乙" or "你/对方",r.cards[a]+bonus[a],r.cards[b]+bonus[b],r.cups[a],r.cups[b],r.auto[a],r.auto[b])
end
function M.stats()
    local groups={{0,0,0},{0,0,0}}
    local diffs={{0,0},{0,0}}
    for _,game in ipairs(M.games) do
        if not game.overtime then
            local a=game.seat+1
            local g=groups[game.opening==game.seat and 1 or 2]
            g[1]=g[1]+1;g[2]=g[2]+(game.winner==game.seat and 1 or 0);g[3]=g[3]+game.score[a]
            for _,row in ipairs(game.report.rounds) do
                local played=row.bonus and row.bonus[a]~=0 or false
                for _,p in ipairs(row.plays) do if p[1]==game.seat then played=true end end
                local d=diffs[played and 1 or 2]
                d[1]=d[1]+1
                d[2]=d[2]+row.final[3-a]-row.start[3-a]-row.final[a]+row.start[a]
            end
        end
    end
    local function line(g)
        if g[1]==0 then return "暂无记录" end
        return string.format("%d 局  胜率 %.0f%%  平均醉酒度 %.1f",g[1],100*g[2]/g[1],g[3]/g[1])
    end
    local function avg(g) return g[1]>0 and string.format("%+.1f",g[2]/g[1]) or "—" end
    return "开局先选杯  "..line(groups[1]).."\n开局后选杯  "..line(groups[2])..
        "\n每轮醉酒度增量差（对方减你）\n出牌 "..avg(diffs[1]).."   未出牌 "..avg(diffs[2]).."  ·  不含加时"
end
function M.round(row,seat)
    local function line(i)
        local names={}
        for _,id in ipairs(row.drinks[i]) do names[#names+1]=drinks[id/10] or "酒" end
        local label=i==seat+1 and "你" or "对方"
        local detail=#names>0 and table.concat(names,"、") or row.counts[i].." 杯"
        return string.format("%s  %d → %d  ·  %s",label,row.start[i],row.final[i],detail)
    end
    local moves={}
    local party=require("party")
    local triggered={}
    for _,id in ipairs(row.events or {}) do
        triggered[#triggered+1]=(party.events[id] or ""):match("^%S+")
    end
    for i,id in ipairs(row.bonus or {}) do
        if id~=0 then
            local who=i==seat+1 and "你" or "对方"
            moves[#moves+1]=who.." · "..(party.names[math.abs(id)] or "秘牌")..(id<0 and "（被反制）" or "")
        end
    end
    for _,p in ipairs(row.plays) do
        moves[#moves+1]=require("duel").describe({actor=p[1],card=p[2]},{seat=seat})
    end
    return string.format("第 %d 轮  ·  %s先选杯\n%s\n%s\n%s",row.turn+1,row.first==seat and "你" or "对方",
        line(seat+1),line(2-seat),#moves>0 and table.concat(moves,"  ") or "双方未出牌")..
        (#triggered>0 and "\n"..table.concat(triggered," · ") or "")
end
return M
