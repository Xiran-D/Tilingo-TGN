# 教程关卡包（2026-12-07）。
#
## 为什么内置而不是只靠玩家题库：
#   题库在 `user://endgames/`，换台机器 / 清存档就没了；教程关是**产品内容**，
#   必须随包发布（`levels.gd` 在 res:// 里，只读、不写盘）。
#
## 一关一个概念（`concept`），`strict` 只是可选开关（默认 false = 正常对局、AI 会应手）。
## ⚠️ 题面手顺 / 目标块 / 盘规格的 tile 编号只在同盘型同尺寸同种子下有意义，
#   改一个数就等于换了一张盘。要加关请用关卡编辑器出题，别手改 `moves`。

class_name Levels
extends RefCounted

## 内置关卡（顺序 = 教学顺序）。每项是一道完整的死活题字典：
## `concept` 概念名 / `strict` 严格收气开关 / `builtin` 只读标记。
const PACK: Array = [
	{
		"format_version": 2,
		"id": "eg_classic01",
		"name": "第 1 关 · 气",
		"concept": "气",
		"builtin": true,
		"strict": false,
		"created_at": "",
		"board_type": 0,
		"board_size": 1,
		"board_seed": 0,
		"board_random": false,
		"komi": 0,
		"moves": [
			{"ply": 1, "tile": 69, "color": "B"},
			{"ply": 2, "tile": 70, "color": "W"},
			{"ply": 3, "tile": 40, "color": "B"},
			{"ply": 4, "tile": 57, "color": "W"},
			{"ply": 5, "tile": 54, "color": "B"},
			{"ply": 6, "tile": 58, "color": "W"},
		],
		"start_ply": 6,
		"human_color": 1,
		"move_limit": 30,
		"source_record": "tutorial",
		"goal": "kill",
		"attack_color": 1,
		"defend_color": 2,
		"target": [70, 57, 58],
	},
	{
		"format_version": 2,
		"id": "eg_classic02",
		"name": "第 2 关 · 提子",
		"concept": "提子",
		"builtin": true,
		"strict": false,
		"created_at": "",
		"board_type": 0,
		"board_size": 1,
		"board_seed": 0,
		"board_random": false,
		"komi": 0,
		"moves": [
			{"ply": 1, "tile": 95, "color": "B"},
			{"ply": 2, "tile": 80, "color": "W"},
			{"ply": 3, "tile": 81, "color": "B"},
			{"ply": 4, "tile": 93, "color": "W"},
			{"ply": 5, "tile": 111, "color": "B"},
			{"ply": 6, "tile": 96, "color": "W"},
		],
		"start_ply": 6,
		"human_color": 1,
		"move_limit": 30,
		"source_record": "tutorial",
		"goal": "kill",
		"attack_color": 1,
		"defend_color": 2,
		"target": [80, 93, 96],
	},
	{
		"format_version": 2,
		"id": "eg_classic03",
		"name": "第 3 关 · 紧气",
		"concept": "紧气",
		"builtin": true,
		"strict": false,
		"created_at": "",
		"board_type": 0,
		"board_size": 1,
		"board_seed": 0,
		"board_random": false,
		"komi": 0,
		"moves": [
			{"ply": 1, "tile": 42, "color": "B"},
			{"ply": 2, "tile": 41, "color": "W"},
			{"ply": 3, "tile": 37, "color": "B"},
			{"ply": 4, "tile": 52, "color": "W"},
			{"ply": 5, "tile": 49, "color": "B"},
			{"ply": 6, "tile": 53, "color": "W"},
		],
		"start_ply": 6,
		"human_color": 1,
		"move_limit": 30,
		"source_record": "tutorial",
		"goal": "kill",
		"attack_color": 1,
		"defend_color": 2,
		"target": [41, 52, 53],
	},
	{
		"format_version": 2,
		"id": "eg_classic04",
		"name": "第 4 关 · 急所",
		"concept": "急所",
		"builtin": true,
		"strict": false,
		"created_at": "",
		"board_type": 0,
		"board_size": 1,
		"board_seed": 0,
		"board_random": false,
		"komi": 0,
		"moves": [
			{"ply": 1, "tile": 164, "color": "B"},
			{"ply": 2, "tile": 138, "color": "W"},
			{"ply": 3, "tile": 166, "color": "B"},
			{"ply": 4, "tile": 52, "color": "W"},
			{"ply": 5, "tile": 9, "color": "B"},
			{"ply": 6, "tile": 13, "color": "W"},
			{"ply": 7, "tile": 11, "color": "B"},
			{"ply": 8, "tile": 12, "color": "W"},
		],
		"start_ply": 8,
		"human_color": 1,
		"move_limit": 30,
		"source_record": "tutorial",
		"goal": "kill",
		"attack_color": 1,
		"defend_color": 2,
		"target": [13, 12],
	},
	{
		"format_version": 2,
		"id": "eg_classic05",
		"name": "第 5 关 · 收气",
		"concept": "收气",
		"builtin": true,
		"strict": false,
		"created_at": "",
		"board_type": 0,
		"board_size": 1,
		"board_seed": 0,
		"board_random": false,
		"komi": 0,
		"moves": [
			{"ply": 1, "tile": 119, "color": "B"},
			{"ply": 2, "tile": 108, "color": "W"},
			{"ply": 3, "tile": 129, "color": "B"},
			{"ply": 4, "tile": 136, "color": "W"},
			{"ply": 5, "tile": 109, "color": "B"},
			{"ply": 6, "tile": 126, "color": "W"},
			{"ply": 7, "tile": 122, "color": "B"},
			{"ply": 8, "tile": 110, "color": "W"},
		],
		"start_ply": 8,
		"human_color": 1,
		"move_limit": 30,
		"source_record": "tutorial",
		"goal": "kill",
		"attack_color": 1,
		"defend_color": 2,
		"target": [108, 136, 126, 110],
	},	{
		"format_version": 2,
		"id": "eg_classic06",
		"name": "第 6 关 · 孤子",
		"concept": "孤子",
		"builtin": true,
		"strict": false,
		"created_at": "",
		"board_type": 0,
		"board_size": 1,
		"board_seed": 0,
		"board_random": false,
		"komi": 0,
		"moves": [
			{"ply": 1, "tile": 20, "color": "B"},
			{"ply": 2, "tile": 114, "color": "W"},
			{"ply": 3, "tile": 9, "color": "B"},
			{"ply": 4, "tile": 63, "color": "W"},
			{"ply": 5, "tile": 25, "color": "B"},
			{"ply": 6, "tile": 27, "color": "W"},
		],
		"start_ply": 6,
		"human_color": 1,
		"move_limit": 30,
		"source_record": "tutorial",
		"goal": "kill",
		"attack_color": 1,
		"defend_color": 2,
		"target": [27],
	},
	{
		"format_version": 2,
		"id": "eg_classic07",
		"name": "第 7 关 · 数气",
		"concept": "数气",
		"builtin": true,
		"strict": false,
		"created_at": "",
		"board_type": 0,
		"board_size": 1,
		"board_seed": 0,
		"board_random": false,
		"komi": 0,
		"moves": [
			{"ply": 1, "tile": 160, "color": "B"},
			{"ply": 2, "tile": 77, "color": "W"},
			{"ply": 3, "tile": 16, "color": "B"},
			{"ply": 4, "tile": 115, "color": "W"},
			{"ply": 5, "tile": 156, "color": "B"},
			{"ply": 6, "tile": 165, "color": "W"},
			{"ply": 7, "tile": 167, "color": "B"},
			{"ply": 8, "tile": 168, "color": "W"},
			{"ply": 9, "tile": 166, "color": "B"},
			{"ply": 10, "tile": 158, "color": "W"},
		],
		"start_ply": 10,
		"human_color": 1,
		"move_limit": 30,
		"source_record": "tutorial",
		"goal": "kill",
		"attack_color": 1,
		"defend_color": 2,
		"target": [165, 168, 158],
	},
	{
		"format_version": 2,
		"id": "eg_classic08",
		"name": "第 8 关 · 目标",
		"concept": "目标",
		"builtin": true,
		"strict": false,
		"created_at": "",
		"board_type": 0,
		"board_size": 1,
		"board_seed": 0,
		"board_random": false,
		"komi": 0,
		"moves": [
			{"ply": 1, "tile": 47, "color": "B"},
			{"ply": 2, "tile": 136, "color": "W"},
			{"ply": 3, "tile": 31, "color": "B"},
			{"ply": 4, "tile": 50, "color": "W"},
			{"ply": 5, "tile": 32, "color": "B"},
			{"ply": 6, "tile": 38, "color": "W"},
			{"ply": 7, "tile": 22, "color": "B"},
			{"ply": 8, "tile": 39, "color": "W"},
			{"ply": 9, "tile": 52, "color": "B"},
			{"ply": 10, "tile": 48, "color": "W"},
			{"ply": 11, "tile": 37, "color": "B"},
			{"ply": 12, "tile": 33, "color": "W"},
		],
		"start_ply": 12,
		"human_color": 1,
		"move_limit": 30,
		"source_record": "tutorial",
		"goal": "kill",
		"attack_color": 1,
		"defend_color": 2,
		"target": [50, 33, 38, 39, 48],
	},
	{
		"format_version": 2,
		"id": "eg_classic09",
		"name": "第 9 关 · 复习",
		"concept": "复习",
		"builtin": true,
		"strict": false,
		"created_at": "",
		"board_type": 0,
		"board_size": 1,
		"board_seed": 0,
		"board_random": false,
		"komi": 0,
		"moves": [
			{"ply": 1, "tile": 65, "color": "B"},
			{"ply": 2, "tile": 57, "color": "W"},
			{"ply": 3, "tile": 58, "color": "B"},
			{"ply": 4, "tile": 54, "color": "W"},
			{"ply": 5, "tile": 56, "color": "B"},
			{"ply": 6, "tile": 69, "color": "W"},
		],
		"start_ply": 6,
		"human_color": 1,
		"move_limit": 30,
		"source_record": "tutorial",
		"goal": "kill",
		"attack_color": 1,
		"defend_color": 2,
		"target": [57, 54, 69],
	},
]


## 内置关卡全量（每次都 `duplicate(true)`：对局侧会把 `target` 等字段就地改写，
##   直接返回常量会**污染下一次开局**）。
static func all() -> Array:
	var out: Array = []
	for e in PACK:
		out.append((e as Dictionary).duplicate(true))
	return out


## 既是内置关又是玩家题库里同 id 的题（题库里那 5 道就是它们的来源）⇒ 以**内置版**为准，
##   否则同一道题在列表里出现两次，而且旧那份没有讲解、还按 30 手跑。
static func merge(user_list: Array) -> Array:
	var out: Array = all()
	var taken: Dictionary = {}
	for e in out:
		taken[str((e as Dictionary).get("id", ""))] = true
	for e in user_list:
		if typeof(e) != TYPE_DICTIONARY:
			continue
		var id: String = str((e as Dictionary).get("id", ""))
		if taken.has(id):
			continue
		out.append(e)
	return out


## 内置关卡数（菜单自检的分母之一）。
static func count() -> int:
	return PACK.size()


## 按 id 取一关（`--endgame=<id>` 目检入口用）。取不到返回 `{}` —— 与
##   `EndGame.load_by_id()` 同口径：调用方必须检查，别静默落成一道空题。
static func find(id: String) -> Dictionary:
	if id == "":
		return {}
	for e in PACK:
		if str((e as Dictionary).get("id", "")) == id:
			return (e as Dictionary).duplicate(true)
	return {}


## 下一关（按 `PACK` 顺序）。到最后一关 / id 不属内置 ⇒ 返回 `{}`。
## ★ 只在内置序列里找：玩家题库里的题没有"下一关"（那是自由练习，不在课程里）。
static func next_of(id: String) -> Dictionary:
	if id == "":
		return {}
	for i in range(PACK.size() - 1):
		if str((PACK[i] as Dictionary).get("id", "")) == id:
			return (PACK[i + 1] as Dictionary).duplicate(true)
	return {}
