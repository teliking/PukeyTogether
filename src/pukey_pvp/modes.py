"""Closed wire settings shared by LAN rooms and dedicated servers."""
BASE = dict(alcohol_limit=19, hand_limit=4, starting_cards=0, play_limit=2,
            card_time=30, pick_time=20, ban_mask=0, fair=0, event_interval=0,
            bonus=0, double_events=0)
PRESETS = {
    0: BASE,
    1: dict(BASE, starting_cards=3, fair=1),
    2: dict(BASE, starting_cards=3, event_interval=1, bonus=1, double_events=1),
    3: dict(BASE, alcohol_limit=10, starting_cards=2, card_time=15, pick_time=10, play_limit=1),
}
LIMITS = dict(arena=range(4), wins_needed=range(1,5), capacity=range(2,9),
              mode=range(5), alcohol_limit=range(10,51), hand_limit=range(1,11),
              starting_cards=range(9), play_limit=range(6), card_time=(0,15,30,45,60),
              pick_time=(0,10,20,30), ban_mask=range(1<<20), fair=(0,1),
              event_interval=range(6), bonus=(0,1), double_events=(0,1))


def changes_for(room, data):
    changes = {}
    for key, valid in LIMITS.items():
        if key not in data:
            continue
        if type(data[key]) is not int or data[key] not in valid:
            raise ValueError("房间设置超出范围")
        changes[key] = data[key]
    mode = changes.get("mode")
    if mode in PRESETS:
        changes = {**PRESETS[mode], **changes}
    if BASE.keys() & changes.keys():
        proposed = {**BASE, **room, **changes}
        if proposed["starting_cards"] > proposed["hand_limit"]:
            if "starting_cards" in data:
                raise ValueError("起手牌不能超过手牌上限")
            changes["starting_cards"] = proposed["hand_limit"]
        if mode not in PRESETS or any(proposed[k] != v for k,v in PRESETS[mode].items()):
            changes["mode"] = 4
    return changes


def rotation(players, queue, arena, winner):
    seats = list(players)
    if arena == 1:
        replace = [1-winner]
    elif arena == 2:
        replace = [winner]
    elif arena == 3:
        # With only one challenger the loser leaves first.
        replace = [1-winner, winner]
    else:
        return seats
    for index, member in zip(replace, queue):
        seats[index] = member
    return seats
