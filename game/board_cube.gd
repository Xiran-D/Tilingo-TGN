class_name BoardCubeGen
extends RefCounted

## 「立方体」棋盘生成器（3 块 60°/120° 菱形拼成正六边形 = 等距立方体，六边形排成蜂窝）。
## 与 RulesKernel / BoardPenroseGen 同一形态：代码搬家、状态不搬 —— 盘面数组/旋钮留在宿主 game.gd，经 host 读写。

enum Stone { EMPTY, BLACK, WHITE }

const _HEX_DIRS: Array[Vector2i] = [
	Vector2i(1, 0), Vector2i(1, -1), Vector2i(0, -1),
	Vector2i(-1, 0), Vector2i(-1, 1), Vector2i(0, 1),
]

var host

func _cube_patch_coords(R: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for q in range(-R, R + 1):
		for r in range(-R, R + 1):
			var s: int = -q - r
			if maxi(maxi(absi(q), absi(r)), absi(s)) > R:
				continue                             # 只取六边形补丁（半径 R 的六边形区域）
			out.append(Vector2i(q, r))
	return out


func generate_cube() -> void:
	if host._is_random_board():
		_generate_cube_random()
		return
	host.vertices.clear()
	host.adjacency.clear()
	host.board.clear()
	host.tiles.clear()
	host.tile_colors.clear()
	host._cube_star_tiles.clear()
	host._is_cube = true
	host._is_kite = false
	host._is_snow = false
	host._is_hepta = false
	host._is_nona = false

	var R: int = host._cube_hex_r
	var coords := _cube_patch_coords(R)
	var hex_first_tile := _build_cube_from_coords(coords)
	host._cube_star_tiles = _cube_star_coords(R, hex_first_tile)
	print("生成立方体棋盘 环数 ", R, "，六边形：", hex_first_tile.size(),
		"，瓷砖：", host.tiles.size(), "（落子格），星位：", host._cube_star_tiles.size())


func _generate_cube_random() -> void:
	host.vertices.clear()
	host.adjacency.clear()
	host.board.clear()
	host.tiles.clear()
	host.tile_colors.clear()
	host._cube_star_tiles.clear()
	host._is_cube = true
	host._is_kite = false
	host._is_snow = false
	host._is_hepta = false
	host._is_nona = false

	var rng := RandomNumberGenerator.new()
	rng.seed = host._rand_seed
	var target: int = host._random_shape_target(rng)
	host._rand_target = target
	var want_hex: int = maxi(3, int(round(float(target) / 3.0)))

	var coords := _cube_grown_coords(want_hex, rng)
	# 回填一个「等效环数」：HUD/日志里显示用，也保证 _cube_hex_r 不是占位值 0
	var rr: int = 0
	for cd: Vector2i in coords:
		rr = maxi(rr, maxi(maxi(absi(cd.x), absi(cd.y)), absi(-cd.x - cd.y)))
	host._cube_hex_r = rr
	var hex_first_tile := _build_cube_from_coords(coords, rng)
	host._cube_star_tiles = _cube_star_sectors(coords, hex_first_tile)
	print("生成随机立方体棋盘 种子=", host._rand_seed, " 目标=", target, " 实际=", host.tiles.size(),
		" 落子格（", coords.size(), " 个六边形 / 等效 ", rr, " 环），星位：", host._cube_star_tiles.size())


func _cube_grown_coords(n: int, rng: RandomNumberGenerator) -> Array[Vector2i]:
	var chosen: Array[Vector2i] = [Vector2i(0, 0)]
	var in_set: Dictionary = {"0,0": true}
	var frontier: Array[Vector2i] = []
	for d: Vector2i in _HEX_DIRS:
		frontier.append(d)
	while chosen.size() < n and frontier.size() > 0:
		# 锦标赛选择：随机抽 random_grow_compact 个候选，取离中心最近的那个。
		# 纯随机（=1）会长出毛糙的、带长条触手的形状；这样挑能让轮廓收敛成圆润的一团。
		var pick := rng.randi_range(0, frontier.size() - 1)
		if host.random_grow_compact > 1:
			var bu := Vector2(1.5, sqrt(3.0) * 0.5)
			var bv := Vector2(0.0, sqrt(3.0))
			var best_d := INF
			for _t in host.random_grow_compact:
				var idx: int = rng.randi_range(0, frontier.size() - 1)
				var c2: Vector2i = frontier[idx]
				var d: float = (float(c2.x) * bu + float(c2.y) * bv).length()
				if d < best_d:
					best_d = d
					pick = idx
		var cd: Vector2i = frontier[pick]
		frontier.remove_at(pick)
		var key: String = "%d,%d" % [cd.x, cd.y]
		if in_set.has(key):
			continue
		in_set[key] = true
		chosen.append(cd)
		for d: Vector2i in _HEX_DIRS:
			var nb: Vector2i = cd + d
			if not in_set.has("%d,%d" % [nb.x, nb.y]):
				frontier.append(nb)
	return chosen


func _build_cube_from_coords(coords: Array, orient_rng: RandomNumberGenerator = null) -> Dictionary:
	var a := 1.0                                    # 菱形边长（= 六边形边长 = 中心到顶点距离）
	var sq3: float = sqrt(3.0)
	var bu := Vector2(1.5 * a, sq3 * 0.5 * a)        # 轴向基向量 q+1（30° 方向）
	var bv := Vector2(0.0, sq3 * a)                  # 轴向基向量 r+1（90° 方向）
	# 相邻六边形中心距 = |bu| = |bv| = sqrt(3)·a，正好是蜂窝密铺间距（共边无缝）

	var vert_map: Dictionary = {}
	var vlist: Array[Vector2] = []
	var hex_first_tile: Dictionary = {}              # "q,r" → 该六边形第一块菱形的 tile id（星位用）

	for cd in coords:
		var q: int = cd.x
		var r: int = cd.y
		var c: Vector2 = float(q) * bu + float(r) * bv
		var vs: Array[int] = []
		for k in range(6):
			var ang: float = float(k) * PI / 3.0
			vs.append(host._grid_vid(c.x + a * cos(ang), c.y + a * sin(ang), vert_map, vlist))
		var oc: int = host._grid_vid(c.x, c.y, vert_map, vlist)   # 六边形中心（立方体的内角点）
		# 每个小立方体的随机朝向：仅随机盘传了 orient_rng；固定盘为 null → 不旋转，与旧版一致。
		# 正六边形的三菱形分解在几何上只有两种不同朝向（转 120° 不变形）：
		#   dir=0 → 三条内辐条指向偶顶点 vs0/2/4；dir=1 → 指向奇顶点 vs1/3/5（等效旋转 60°）。
		# 统一底色后 tile_colors 不再参与渲染，旧版「0/120/240 三向 + 镜像」只改过配色序，本就不可见。
		# 内辐条与轮廓边随朝向变化，但六边形轮廓与共享边不变 → 邻接仍由下方共享边重建。
		var dir: int = 0
		if orient_rng != null and host.cube_hex_random_rot:
			dir = orient_rng.randi_range(0, 1)
		hex_first_tile["%d,%d" % [q, r]] = host.tiles.size()
		for p in range(3):
			var s: int = (dir + 2 * p) % 6   # dir=0: 0,2,4；dir=1: 1,3,5
			host.tiles.append([vs[s], vs[(s + 1) % 6], vs[(s + 2) % 6], oc])
			host.tile_colors.append(host.cube_face_mid)   # 兼容联机快照（已不用于渲染）

	host.vertices = vlist

	# 邻接：共享一条边（两端顶点相同）的两块菱形互为邻居
	host.adjacency.resize(host.tiles.size())
	for i in range(host.tiles.size()):
		host.adjacency[i] = []
	var edge_map: Dictionary = {}
	for i in range(host.tiles.size()):
		var tt: Array = host.tiles[i]
		for k in range(4):
			var v1i: int = tt[k]
			var v2i: int = tt[(k + 1) % 4]
			var ekey: String = "%d,%d" % [mini(v1i, v2i), maxi(v1i, v2i)]
			if not edge_map.has(ekey):
				edge_map[ekey] = []
			var owners: Array = edge_map[ekey]
			owners.append(i)
	for ekey2 in edge_map:
		var own: Array = edge_map[ekey2]
		if own.size() == 2:                          # 内部边：恰好两块菱形共享；边界边只有一块
			host.adjacency[own[0]].append(own[1])
			host.adjacency[own[1]].append(own[0])

	host.board.clear()
	for i in range(host.tiles.size()):
		host.board[i] = Stone.EMPTY
	return hex_first_tile


func _cube_star_coords(R: int, hex_first_tile: Dictionary) -> Array[int]:
	var pts: Array[int] = []
	var coords: Array[Vector2i] = [Vector2i(0, 0)]
	for d: Vector2i in [Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 1),
			Vector2i(-1, 0), Vector2i(0, -1), Vector2i(1, -1)]:
		coords.append(Vector2i(d.x * R, d.y * R))
	for cd in coords:
		var k2: String = "%d,%d" % [cd.x, cd.y]
		if hex_first_tile.has(k2):
			pts.append(int(hex_first_tile[k2]))
	return pts


func _cube_star_sectors(coords: Array, hex_first_tile: Dictionary) -> Array[int]:
	var bu := Vector2(1.5, sqrt(3.0) * 0.5)
	var bv := Vector2(0.0, sqrt(3.0))
	var best: Array[int] = []
	var best_d: Array[float] = []
	for i in 6:
		best.append(-1)
		best_d.append(-1.0)
	var center_id := -1
	for cd in coords:
		var key: String = "%d,%d" % [cd.x, cd.y]
		var c: Vector2 = float(cd.x) * bu + float(cd.y) * bv
		if cd.x == 0 and cd.y == 0:
			center_id = int(hex_first_tile[key])
			continue
		var d: float = c.length()
		var sec: int = int(floori((c.angle() + PI) / (PI / 3.0))) % 6
		if d > best_d[sec]:
			best_d[sec] = d
			best[sec] = int(hex_first_tile[key])
	var pts: Array[int] = []
	if center_id >= 0:
		pts.append(center_id)
	for i in 6:
		if best[i] >= 0:
			pts.append(best[i])
	return pts


