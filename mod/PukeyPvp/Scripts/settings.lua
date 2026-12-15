-- Menus use the same native choices as the original game.
local M={modes={"经典对战","公平竞技","疯狂酒局","极速对决","自定义酒局"},
    arenas={"关闭","胜者留桌","败者留桌","全部轮换"},
    formats={"一局定胜负","三局两胜","五局三胜","七局四胜"}}
local fields={"alcohol_limit","hand_limit","starting_cards","play_limit","card_time","pick_time",
    "ban_mask","event_interval","double_events","bonus","fair","arena","wins_needed"}
function M.init(dir) M.file=dir.."room-preset.json" end
local function number(n) return n==0 and "不限" or tostring(n) end
function M.summary(d)
    return string.format("%s · %s · 出牌 %s 张\n起手 %d 张 · 出牌 %s 秒 · 选杯 %s 秒",
        M.modes[d.mode+1],M.formats[d.wins_needed],number(d.play_limit),
        d.starting_cards,number(d.card_time),number(d.pick_time))
end
local function range(first,last)
    local t={}
    for i=first,last do t[#t+1]=i end
    return t
end
local function preset(data)
    local out={mode=4}
    for _,k in ipairs(fields) do
        assert(type(data[k])=="number")
        out[k]=data[k]
    end
    return out
end
function M.show(title,d,options,paged,configure,back,home,contenders,pair)
    local function change(field,value) configure(title,{[field]=value}) end
    local function field(key,name,values,names)
        local function label(v) return names and names[v+1] or tostring(v) end
        return {name.." · "..label(d[key]),function()
            local entries={}
            for _,v in ipairs(values) do
                entries[#entries+1]={name.." · "..label(v),function() change(key,v) end}
            end
            paged(title,entries,back)
        end}
    end
    local function toggle(key,name)
        return {name.." · "..(d[key]==1 and "开" or "关"),function() change(key,1-d[key]) end}
    end
    local function group(entries) entries[#entries+1]={"返回",back};options(title,entries) end
    local function pool()
        local entries={}
        local mask=d.ban_mask
        for i,name in ipairs(M.cards) do
            local bit=1<<(i-1)
            entries[i]={(mask&bit==0 and "允许 · " or "禁用 · ")..name,function() change("ban_mask",mask~bit) end}
        end
        paged(title,entries,back)
    end
    local function presets()
        group({{"保存当前设置",function()
            local ok=pcall(function()
                local raw=require("json").encode(preset(d))
                local f=assert(io.open(M.file,"wb"));assert(f:write(raw));assert(f:close())
            end)
            require("room").message(title,ok and "已保存本地预设" or "无法保存预设","返回","关闭",function() back(title) end)
        end},{"加载本地预设",function()
            local ok,settings=pcall(function()
                local f=assert(io.open(M.file,"rb"))
                local raw=f:read("*a");f:close()
                return preset(require("json").decode(raw))
            end)
            if ok then configure(title,settings)
            else require("room").message(title,"没有可用的本地预设","返回","关闭",function() back(title) end) end
        end}})
    end
    local unlimited={[1]="不限"}
    local formatNames={}
    for i,v in ipairs(M.formats) do formatNames[i+1]=v end
    options(title,{
        field("mode","模式",{0,1,2,3,4},M.modes),
        {"成员与赛制",function() group({
            {"选人 · "..pair,contenders},field("arena","擂台赛",{0,1,2,3},M.arenas),
            field("capacity","人数上限",range(math.max(2,#d.members),8)),
            field("wins_needed","赛制",{1,2,3,4},formatNames)}) end},
        {"酒量与手牌",function() group({
            field("alcohol_limit","酒量上限",range(10,50)),
            field("hand_limit","手牌上限",range(1,10)),
            field("starting_cards","起手牌",range(0,math.min(8,d.hand_limit))),
            field("play_limit","每轮出牌",{1,2,3,4,5,0},unlimited),{"卡牌池",pool}}) end},
        {"时间与规则",function() group({
            field("card_time","出牌秒数",{15,30,45,60,0},unlimited),
            field("pick_time","选杯秒数",{10,20,30,0},unlimited),toggle("fair","过滤偏向角色的规则"),
            {"疯狂酒局规则",function()
                group({toggle("bonus","秘牌"),toggle("double_events","允许双事件"),
                    field("event_interval","事件间隔",{0,1,2,3,4,5},{"关闭","每轮","每两轮","每三轮","每四轮","每五轮"})})
            end}}) end},
        {"本地预设",presets},{"返回",home}})
end
M.cards={"查验","双杯双饮","冷静","恶魔的祝福","错乱之钟","碎杯破局","兴奋剂","天堂地狱","呕吐之吻","重置一饮"}
for _,name in ipairs(require("party").names) do M.cards[#M.cards+1]=name end
return M
