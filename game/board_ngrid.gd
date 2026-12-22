class_name BoardNgridGen
extends RefCounted

## 雪花 / 七曜 / 九曜（向日葵）棋盘生成器：Ammann-Beenker 八格网与 heptagrid/nonagrid 对偶密铺。
## 与 RulesKernel / BoardPenroseGen 同一形态：代码搬家、状态不搬 —— 盘面数组/旋钮留在宿主 game.gd，经 host 读写。

enum Stone { EMPTY, BLACK, WHITE }

const _AB_GAMMA: float = -0.5
const _AB_R_BASE: float = 0.0
const _AB_R_PER_N: float = 0.75
const _HEPTA_GAMMA: float = 0.35
const _NONA_GAMMA: float = 0.5

var host

func _octagrid_tiles(radius: float, gammas: Array = [], wc: Vector2 = Vector2.ZERO, rot: float = 0.0) -> Dictionary:
	# 相位 γ：固定盘传空 → 4 族全 −0.5（等相位 = 8 重对称 + 盘心一朵雪花）；
	# 随机盘传随机 γ（见 _random_octagrid_gammas）。wc = 取景圆心（随机档会偏心），
	# rot = 整盘的随机朝向（只转法向，对偶 v=ΣK·n 跟着转 → 整张盘一起转）。
	var gs: Array[float] = []
	for k in 4:
		gs.append(float(gammas[k]) if gammas.size() >= 4 else _AB_GAMMA)
	var norms: Array[Vector2] = []
	for k in 4:
		var a: float = TAU * float(k) / 8.0 + rot
		norms.append(Vector2(cos(a), sin(a)))

	var out: Array = []
	var singular_n := 0
	var margin: float = 1.0   # 线号扫描余量：圆窗外沿再多扫一格，交给下面的 |p−wc|≤R 精确剔除
	for i in 4:
		for j in range(i + 1, 4):
			var det: float = norms[i].cross(norms[j])
			# 形状由族号差决定（见函数头注释）：隔一族 90° → 正方形，相邻/隔两族 → 45° 菱形
			var square: bool = posmod(j - i, 4) == 2
			# 圆心偏到 wc 后，第 i 族的线号范围跟着平移：|n_i·(p−wc)| ≤ R → n_i·p ∈ [n_i·wc − R, n_i·wc + R]
			var ci: float = norms[i].dot(wc)
			var cj: float = norms[j].dot(wc)
			var i_lo: int = int(ceil(ci - radius - margin - gs[i]))
			var i_hi: int = int(floor(ci + radius + margin - gs[i]))
			var j_lo: int = int(ceil(cj - radius - margin - gs[j]))
			var j_hi: int = int(floor(cj + radius + margin - gs[j]))
			for mi in range(i_lo, i_hi + 1):
				for mj in range(j_lo, j_hi + 1):
					var bi: float = float(mi) + gs[i]
					var bj: float = float(mj) + gs[j]
					var p := Vector2(
						(bi * norms[j].y - bj * norms[i].y) / det,
						(bj * norms[i].x - bi * norms[j].x) / det)
					if (p - wc).length() > radius:
						continue   # 瓷砖中心在圆窗外 → 不要
					# 其余 2 族的胞指标；若恰落在另一族线上（三线共点 = 奇异）→ 跳过（防御，
					# γ=−0.5 下数学上不存在，见函数头）
					var base: Array = []
					var singular := false
					for m in 4:
						if m == i or m == j:
							continue
						var t: float = norms[m].dot(p) - gs[m]
						if absf(t - roundf(t)) < 1e-9:
							singular = true
							break
						base.append(int(floor(t)))
					if singular:
						singular_n += 1
						continue
					# 交点两侧 4 个胞的对偶顶点（i/j 族各取 m-1 / m 两档），
					# **环序 (0,0)→(1,0)→(1,1)→(0,1)**（与五格网同款，防蝴蝶结）
					var quad: Array[Vector2] = []
					for combo in [[0, 0], [1, 0], [1, 1], [0, 1]]:
						var ki: int = mi - 1 + int(combo[0])
						var kj: int = mj - 1 + int(combo[1])
						var v := Vector2.ZERO
						var q := 0
						for m2 in 4:
							var km: int
							if m2 == i:
								km = ki
							elif m2 == j:
								km = kj
							else:
								km = int(base[q])
								q += 1
							v += float(km) * norms[m2]   # 线性对偶；同一胞必算出逐位相同的 float
						quad.append(v)
					out.append({"vs": [quad[0], quad[1], quad[2], quad[3]], "sq": square})
	return {"tiles": out, "singular": singular_n}



func generate_snowflake() -> void:
	if host._is_random_board():
		_generate_snowflake_random()
		return
	_snow_clear()
	var radius: float = _AB_R_PER_N * float(host._snow_r_actual) + _AB_R_BASE
	var n_sq: int = _snow_build([], Vector2.ZERO, radius, 0.0)
	host._cube_star_tiles = _snow_star_current()
	print("生成雪花棋盘(A-B密铺) 层数 ", host._snow_r_actual, "，瓷砖：", host.tiles.size(),
		"（落子格，其中正方形桥 ", n_sq, " 块），星位：", host._cube_star_tiles.size())


func _snow_clear() -> void:
	host.vertices.clear()
	host.adjacency.clear()
	host.board.clear()
	host.tiles.clear()
	host.tile_colors.clear()
	host._cube_star_tiles.clear()
	host._is_cube = false
	host._is_kite = false
	host._is_snow = true
	host._is_hepta = false
	host._is_nona = false


func _snow_build(gammas: Array, wc: Vector2, radius: float, rot: float = 0.0) -> int:
	var result: Dictionary = _octagrid_tiles(radius, gammas, wc, rot)
	host._snow_last_singular = int(result["singular"])
	var raw: Array = result["tiles"]               # {vs: Array[Vector2]（环序）, sq: bool}
	for t in raw:
		var vs: Array = t["vs"]
		var c: Vector2 = ((vs[0] as Vector2) + (vs[2] as Vector2)) * 0.5
		t["ring"] = int(roundf(c.length() * 8.0))
		t["ang"] = c.angle()
	raw.sort_custom(func(x, y) -> bool:
		if int(x["ring"]) != int(y["ring"]):
			return int(x["ring"]) < int(y["ring"])
		return (x["ang"] as float) < (y["ang"] as float))

	var vert_map: Dictionary = {}
	var vlist: Array[Vector2] = []
	var n_sq := 0
	for r2 in raw:
		var ids: Array[int] = []
		for v2: Vector2 in r2["vs"]:
			ids.append(host._kite_vid(v2.x, v2.y, vert_map, vlist))
		host.tiles.append(ids)
		# 正方形桥 = fat_color（蓝灰），45° 胖菱形 = thin_color（浅黄）—— 雪花/桥一眼可辨
		var sq: bool = bool(r2["sq"])
		if sq:
			n_sq += 1
		host.tile_colors.append(host.fat_color if sq else host.thin_color)
	host.vertices = vlist

	# 邻接：共享一条边（两端顶点相同）的两块互为邻居（与筝形同一套 edge_map 法）
	host.adjacency.resize(host.tiles.size())
	for i in range(host.tiles.size()):
		host.adjacency[i] = []
	var edge_map: Dictionary = {}
	for i in range(host.tiles.size()):
		var tt: Array = host.tiles[i]
		for k2 in range(4):
			var v1i: int = tt[k2]
			var v2i: int = tt[(k2 + 1) % 4]
			var ekey: String = "%d,%d" % [mini(v1i, v2i), maxi(v1i, v2i)]
			if not edge_map.has(ekey):
				edge_map[ekey] = []
			(edge_map[ekey] as Array).append(i)
	for ekey2 in edge_map:
		var own: Array = edge_map[ekey2]
		if own.size() == 2:                       # 内部边：恰好两块共享；边界边只有一块
			host.adjacency[own[0]].append(own[1])
			host.adjacency[own[1]].append(own[0])

	host.board.clear()
	for i in range(host.tiles.size()):
		host.board[i] = Stone.EMPTY
	return n_sq


func _generate_snowflake_random() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = host._rand_seed
	var target: int = host._random_shape_target(rng)
	host._rand_target = target
	var gammas: Array = _random_octagrid_gammas(rng)
	var rot: float = rng.randf() * (TAU / 8.0)      # 密铺 8 重对称 → 转 45° 即覆盖全部不同朝向

	# 半径：先按同心圆窗估一次，定出偏心量后再带着偏心重估一次（收敛到目标格数）
	var radius: float = _fit_octagrid_radius(gammas, Vector2.ZERO, target, rot)
	var dir := Vector2(rng.randf_range(-1.0, 1.0), rng.randf_range(-1.0, 1.0))
	if dir.length_squared() < 1e-9:
		dir = Vector2(1.0, 0.0)
	var wc: Vector2 = dir.normalized() * (host.random_window_offset * radius)
	radius = _fit_octagrid_radius(gammas, wc, target, rot)

	_snow_clear()
	var n_sq: int = _snow_build(gammas, wc, radius, rot)
	var dropped: int = host._prune_to_largest_component()
	_center_board_on_origin()          # 随机 γ 会把整盘平移走（见函数注释），星位/判据都以原点为准
	host._cube_star_tiles = _snow_star_current()
	print("生成随机雪花棋盘(四格网) 种子=", host._rand_seed, " 目标=", target, " 实际=", host.tiles.size(),
		" 落子格（半径=", snappedf(radius, 0.01), " 偏心=", snappedf(wc.length(), 0.01),
		" 朝向=", snappedf(rad_to_deg(rot), 1), "° 正方形桥 ", n_sq,
		" 剔掉孤块=", dropped, "），星位：", host._cube_star_tiles.size())


func _random_octagrid_gammas(rng: RandomNumberGenerator) -> Array:
	var gs: Array = []
	var s := 0.0
	for _k in 3:
		var g: float = rng.randf()
		gs.append(g)
		s += g
	gs.append(posmod(-s, 1.0))
	return gs


func _fit_octagrid_radius(gammas: Array, wc: Vector2, target: int, rot: float = 0.0) -> float:
	var lo := 0.5
	var hi := 20.0
	for _b in 26:
		var mid: float = (lo + hi) * 0.5
		if (_octagrid_tiles(mid, gammas, wc, rot)["tiles"] as Array).size() < target:
			lo = mid
		else:
			hi = mid
	# hi = 刚好够、lo = 差一点；取离目标更近的那个
	var n_hi: int = (_octagrid_tiles(hi, gammas, wc, rot)["tiles"] as Array).size()
	var n_lo: int = (_octagrid_tiles(lo, gammas, wc, rot)["tiles"] as Array).size()
	return hi if absi(n_hi - target) <= absi(n_lo - target) else lo


func _tile_center_quick(vs: Array) -> Vector2:
	if vs.size() == 4:
		return ((host.vertices[vs[0]] as Vector2) + (host.vertices[vs[2]] as Vector2)) * 0.5
	var c := Vector2.ZERO
	for idx in vs:
		c += host.vertices[idx]
	return c / float(maxi(vs.size(), 1))



func _center_board_on_origin() -> void:
	if host.tiles.size() == 0 or host.vertices.size() == 0:
		return
	var c := Vector2.ZERO
	for i in host.tiles.size():
		c += _tile_center_quick(host.tiles[i])
	c /= float(host.tiles.size())
	if c.length_squared() < 1e-12:
		return
	for i in host.vertices.size():
		host.vertices[i] = (host.vertices[i] as Vector2) - c


func _snow_star_current() -> Array[int]:
	var best: Array[int] = [-1, -1, -1, -1, -1, -1]
	var best_d: Array[float] = [-1.0, -1.0, -1.0, -1.0, -1.0, -1.0]
	var center_id := -1
	var center_d := INF
	for k in host.tiles.size():
		var tt: Array = host.tiles[k]
		if tt.size() < 3:
			continue
		var c: Vector2 = _tile_center_quick(tt)
		var d: float = c.length()
		if d < center_d - 1e-9:
			center_d = d
			center_id = k
		var sec: int = posmod(int(roundi((c.angle() + PI) / (PI / 3.0))), 6)
		if d > best_d[sec]:
			best_d[sec] = d
			best[sec] = k
	var pts: Array[int] = []
	if center_id >= 0:
		pts.append(center_id)
	for i in 6:
		if best[i] >= 0 and best[i] != center_id:
			pts.append(best[i])
	return pts



func _heptagrid_tiles(radius: float, gammas: Array = [], wc: Vector2 = Vector2.ZERO,
		rot: float = 0.0) -> Dictionary:
	return _ngrid_tiles(7, radius, gammas, wc, rot, _HEPTA_GAMMA)


func _ngrid_tiles(dim: int, radius: float, gammas: Array, wc: Vector2,
		rot: float, def_gamma: float, box: int = 0, min_corners: int = 4) -> Dictionary:
	# 相位 γ：固定盘传空 → dim 族全 `def_gamma`（等相位 = dim 重旋转对称）；
	# 随机盘传随机 γ（见 `_random_ngrid_gammas`）。wc = 取景圆心，rot = 整盘朝向。
	var gs: Array[float] = []
	for k in dim:
		gs.append(float(gammas[k]) if gammas.size() >= dim else def_gamma)
	var norms: Array[Vector2] = []
	for k in dim:
		var a: float = TAU * float(k) / float(dim) + rot
		norms.append(Vector2(cos(a), sin(a)))

	var out: Array = []
	var singular_n := 0
	var margin: float = 1.0   # 线号扫描余量：圆窗外沿再多扫一格，交给 |p−wc|≤R 精确剔除
	for i in dim:
		for j in range(i + 1, dim):
			var det: float = norms[i].cross(norms[j])
			if absf(det) < 1e-9:
				continue   # dim 是奇数 ⇒ 任意两族法向都不平行，此分支只是防御
			# 形状由族号差决定：d=1 → 2π/dim，d=2 → 4π/dim，…，最宽 (dim−1)/2
			var dd: int = j - i
			dd = mini(dd, dim - dd)
			var ci: float = norms[i].dot(wc)
			var cj: float = norms[j].dot(wc)
			var i_lo: int
			var i_hi: int
			var j_lo: int
			var j_hi: int
			if box > 0:
				# 齐边口径：族指标直接卡死在盒内，不再按半径扫。
				# 指标 m 指「第 m 条线与第 m+1 条线之间的条带」⇒ 盒 = 条带 m ∈ [−box, box−1]。
				i_lo = -box
				i_hi = box - 1
				j_lo = i_lo
				j_hi = i_hi
			else:
				i_lo = int(ceil(ci - radius - margin - gs[i]))
				i_hi = int(floor(ci + radius + margin - gs[i]))
				j_lo = int(ceil(cj - radius - margin - gs[j]))
				j_hi = int(floor(cj + radius + margin - gs[j]))
			for mi in range(i_lo, i_hi + 1):
				for mj in range(j_lo, j_hi + 1):
					var bi: float = float(mi) + gs[i]
					var bj: float = float(mj) + gs[j]
					var p := Vector2(
						(bi * norms[j].y - bj * norms[i].y) / det,
						(bj * norms[i].x - bi * norms[j].x) / det)
					# 粗筛：中心离窗心超过 radius+1.5 一定不要（菱形外接圆半径 < 1.1，
					# 留 1.5 余量保证"顶点可能落进圆内"的瓷砖不在这里被漏掉）
					if box <= 0 and (p - wc).length() > radius + 1.5:
						continue
					# 其余 dim−2 族的胞指标；若恰落在另一族线上（三线共点 = 奇异）→ 跳过（防御）
					var base: Array = []
					var singular := false
					for m in dim:
						if m == i or m == j:
							continue
						var t: float = norms[m].dot(p) - gs[m]
						if absf(t - roundf(t)) < 1e-9:
							singular = true
							break
						base.append(int(floor(t)))
					if singular:
						singular_n += 1
						continue
					# 齐边口径：其余 dim−2 族的胞指标也必须在盒内 ⇒ 收的是一整个指标盒
					# （盒的对偶 = zonogon ⇒ 边界落在网格线上，边缘菱形全须全尾）。
					if box > 0:
						var in_box := true
						for bv in base:
							if int(bv) < -box or int(bv) > box - 1:
								in_box = false
								break
						if not in_box:
							continue
					# 交点两侧 4 个胞的对偶顶点（i/j 族各取 m−1 / m 两档），环序防蝴蝶结
					var quad: Array[Vector2] = []
					for combo in [[0, 0], [1, 0], [1, 1], [0, 1]]:
						var ki: int = mi - 1 + int(combo[0])
						var kj: int = mj - 1 + int(combo[1])
						var v := Vector2.ZERO
						var q := 0
						for m2 in dim:
							var km: int
							if m2 == i:
								km = ki
							elif m2 == j:
								km = kj
							else:
								km = int(base[q])
								q += 1
							v += float(km) * norms[m2]   # 线性对偶（不能用 ζ^{K_m} 指数版，见头注）
						quad.append(v)
					# ★ 精筛：**四个角全部落在圆内**才收。
					#   旧口径是"瓷砖中心在圆内"，那会让边界瓷砖伸出圆外最多半块，7 重对称下
					#   形成 7 个不均匀的突起（2026-11-24 用户口令「棋盘边界的七个突起能不能去掉」）。
					#   改成按顶点收之后，边界由瓷砖顶点连成、不再有向外的尖刺；
					#   格数会先掉一截，由 `_fit_heptagrid_radius()` 二分会自动把半径补回来。
					#   ★ 齐边口径（box > 0）下不必再筛圆：指标盒本身已经保证了边界齐整。
					if box > 0:
						out.append({"vs": [quad[0], quad[1], quad[2], quad[3]], "d": dd})
						continue
					# 精筛门槛 `min_corners`：4 = 四角全在圆内（旧口径，凹口留白）；
					# 3 = 允许一角在外（凹口被真瓦片填平 ⇒ 盘沿更"满"，伸出去的那点由盘边盖住）。
					var inside_n := 0
					for vv in quad:
						if ((vv as Vector2) - wc).length_squared() <= radius * radius:
							inside_n += 1
					if inside_n < min_corners:
						continue
					out.append({"vs": [quad[0], quad[1], quad[2], quad[3]], "d": dd})
	return {"tiles": out, "singular": singular_n}


func _ngrid_clear(dim: int) -> void:
	host.vertices.clear()
	host.adjacency.clear()
	host.board.clear()
	host.tiles.clear()
	host.tile_colors.clear()
	host._cube_star_tiles.clear()
	host._is_cube = false
	host._is_kite = false
	host._is_snow = false
	host._is_hepta = dim == 7
	host._is_nona = dim == 9


func _hepta_clear() -> void:
	_ngrid_clear(7)


func _nona_clear() -> void:
	_ngrid_clear(9)


func _ngrid_tile_color(dd: int, dim: int) -> Color:
	var sharp: int = (dim - 1) / 2
	if dim == 7:
		return host.fat_color if dd == sharp else host.thin_color
	return Color(0.0, 0.0, 0.0, float(dd) / 16.0)


func _tile_draw_color(i: int) -> Color:
	if not host._is_nona or i >= host.tile_colors.size():
		return host.board_tile_color
	var dd: float = host.tile_colors[i].a * 16.0        # 族号差 1..4（向日葵恒 4 档）
	var t: float = clampf((dd - 1.0) / 3.0, 0.0, 1.0)
	return host.board_tile_color.darkened(host.nona_tile_shade_step * t)


func _ngrid_build(dim: int, gammas: Array, wc: Vector2, radius: float,
		rot: float, def_gamma: float, box: int = 0, min_corners: int = 4) -> void:
	var result: Dictionary = _ngrid_tiles(dim, radius, gammas, wc, rot, def_gamma, box, min_corners)
	var singular: int = int(result["singular"])
	if dim == 7:
		host._hepta_last_singular = singular
	else:
		host._nona_last_singular = singular
	var raw: Array = result["tiles"]               # {vs: Array[Vector2]（环序）, d: int}
	for t in raw:
		var vs: Array = t["vs"]
		var c: Vector2 = ((vs[0] as Vector2) + (vs[2] as Vector2)) * 0.5
		t["ring"] = int(roundf(c.length() * 8.0))
		t["ang"] = c.angle()
	raw.sort_custom(func(x, y) -> bool:
		if int(x["ring"]) != int(y["ring"]):
			return int(x["ring"]) < int(y["ring"])
		return (x["ang"] as float) < (y["ang"] as float))

	var vert_map: Dictionary = {}
	var vlist: Array[Vector2] = []
	for r2 in raw:
		var ids: Array[int] = []
		for v2: Vector2 in r2["vs"]:
			ids.append(host._kite_vid(v2.x, v2.y, vert_map, vlist))
		host.tiles.append(ids)
		host.tile_colors.append(_ngrid_tile_color(int(r2["d"]), dim))
	host.vertices = vlist

	# 邻接：共享一条边（两端顶点相同）的两块互为邻居（与雪花/筝形同一套 edge_map 法）
	host.adjacency.resize(host.tiles.size())
	for i in range(host.tiles.size()):
		host.adjacency[i] = []
	var edge_map: Dictionary = {}
	for i in range(host.tiles.size()):
		var tt: Array = host.tiles[i]
		for k2 in range(4):
			var v1i: int = tt[k2]
			var v2i: int = tt[(k2 + 1) % 4]
			var ekey: String = "%d,%d" % [mini(v1i, v2i), maxi(v1i, v2i)]
			if not edge_map.has(ekey):
				edge_map[ekey] = []
			(edge_map[ekey] as Array).append(i)
	for ekey2 in edge_map:
		var own: Array = edge_map[ekey2]
		if own.size() == 2:                       # 内部边：恰好两块共享；边界边只有一块
			host.adjacency[own[0]].append(own[1])
			host.adjacency[own[1]].append(own[0])

	# ★ 边界角料：度 < 2 的瓷砖剔除（2026-11-24）。
	#   起因：把窗口口径从「瓷砖中心在圆内」改成「四角全在圆内」之后（用户要消掉边界七个突起），
	#   边界会剩下 1~3 块只挨着一条边的碎片（大档实测 3 块）。这种格子落一子立刻被提、
	#   对局里毫无意义，视觉上还是斜插出来的一根尖刺 ⇒ 直接剔掉。
	# ★ 2026-11-25：向日葵圆窗档把门槛提到 `nona_rim_min_deg`（默认 3）—— 只有 2 条边的格子
	#   就是"斜插在盘沿上的单块"，圆窗裁出来的外圈里它一抓一大把，正是用户说的"边缘乱了"。
	#   齐边档（box > 0）**不提高门槛**：那里的边界是一段直线，边上的格子天然只有 2~3 条边，
	#   剔掉反而会在直线边上啃出缺口。
	var min_deg: int = 2
	if box <= 0:
		if dim == 9:
			min_deg = host.nona_rim_min_deg
		elif dim == 7:
			min_deg = host.hepta_rim_min_deg
	var dropped: int = _hepta_drop_low_degree(min_deg, min_deg > 2)
	if dropped > 0:
		print("[ngrid] 边界角料剔除 ", dropped, " 块（度 < ", min_deg, "）")

	host.board.clear()
	for i in range(host.tiles.size()):
		host.board[i] = Stone.EMPTY


func _hepta_build(gammas: Array, wc: Vector2, radius: float, rot: float = 0.0) -> void:
	_ngrid_build(7, gammas, wc, radius, rot, _HEPTA_GAMMA)


func _nona_build(gammas: Array, wc: Vector2, radius: float, rot: float = 0.0,
		box: int = 0) -> void:
	_ngrid_build(9, gammas, wc, radius, rot, _NONA_GAMMA, box, host.nona_window_min_corners)


func _hepta_drop_low_degree(min_deg: int, once: bool = false) -> int:
	if once:
		var t: int = _hepta_drop_below(min_deg)
		# 之后按「度 < 2」循环到稳定：0 度块画不出来、1 度块落一子就被提，必须清干净。
		# 这一轮不会连锁吃光盘面（度 0/1 的是孤枝，剔掉不会让度 3 的块变成度 1）。
		while true:
			var d2: int = _hepta_drop_below(2)
			if d2 == 0:
				return t
			t += d2
	var total := 0
	while true:
		var d: int = _hepta_drop_below(min_deg)
		if d == 0:
			return total
		total += d
	return total



func _hepta_drop_below(deg: int) -> int:
	var keep: Array[int] = []
	for i in host.tiles.size():
		if host.adjacency[i].size() >= deg:
			keep.append(i)
	if keep.size() == host.tiles.size():
		return 0
	var removed: int = host.tiles.size() - keep.size()
	var remap: Dictionary = {}
	for ni in keep.size():
		remap[keep[ni]] = ni
	var new_tiles: Array = []
	var new_colors: Array[Color] = []
	var new_adj: Array = []
	for oi in keep:
		new_tiles.append(host.tiles[oi])
		new_colors.append(host.tile_colors[oi])
		var lst: Array = []
		for nb in host.adjacency[oi]:
			if remap.has(nb):
				lst.append(int(remap[nb]))
		new_adj.append(lst)
	host.tiles = new_tiles
	host.tile_colors = new_colors
	host.adjacency = new_adj
	# ★ 顶点压缩（2026-12-02）：被剔掉的块会把它们的顶点**留在 `vertices` 里变成孤立点**，
	#   而 `_board_bbox()` / `_adapt_to_screen` 的缩放与布局、盘边 `_rebuild_board_panel`
	#   都是遍历**整个 vertices 数组**的 ⇒ 孤立点会把包围盒撑到盘外、把缩放基准与
	#   视觉中心一起拽偏。小档（9×9）剔得比例最大，偏移就最明显
	#   —— 这正是用户报的「9*9 盘不在中心」。这里重新编号、丢弃孤立点，保证 vertices ⊆ 盘面。
	var vmap: Dictionary = {}
	var nv: Array[Vector2] = []
	for i in host.tiles.size():
		var ids: Array = host.tiles[i]
		var nids: Array[int] = []
		for vid in ids:
			if not vmap.has(vid):
				vmap[vid] = nv.size()
				nv.append(host.vertices[vid])
			nids.append(int(vmap[vid]))
		host.tiles[i] = nids
	host.vertices = nv
	return removed


func generate_hepta() -> void:
	if host._is_random_board():
		_generate_hepta_random()
		return
	# ★ 2026-12-02：必须走 fitted（剔盘沿块之后格数会少一截），且**居中**。
	#   居中：γ=0.35 时原点不是中央胞的对称中心 ⇒ 圆窗以原点为心裁出来的盘，重心偏离原点；
	#   大档看不出，小档（9×9）半径小，透出来的偏心就很明显（用户口令「9*9 盘不在中心」）。
	var radius: float = _hepta_build_fitted([], Vector2.ZERO, 0.0, host._hepta_target)
	_center_board_on_origin()
	host._cube_star_tiles = _hepta_star_current()
	print("生成七曜棋盘(七格网) 目标 ", host._hepta_target, " 实际 ", host.tiles.size(), " 落子格（半径 ",
		snappedf(radius, 0.001), "，奇异交点 ", host._hepta_last_singular,
		"），星位：", host._cube_star_tiles.size())


func _generate_hepta_random() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = host._rand_seed
	var target: int = host._random_shape_target(rng)
	host._rand_target = target
	var gammas: Array = _random_heptagrid_gammas(rng)
	var rot: float = rng.randf() * (TAU / 7.0)

	# 半径：先按同心圆窗估一次，定出偏心量后再带着偏心重估一次（收敛到目标格数）
	var radius: float = _fit_heptagrid_radius(gammas, Vector2.ZERO, target, rot)
	var dir := Vector2(rng.randf_range(-1.0, 1.0), rng.randf_range(-1.0, 1.0))
	if dir.length_squared() < 1e-9:
		dir = Vector2(1.0, 0.0)
	var wc: Vector2 = dir.normalized() * (host.random_window_offset * radius)
	# 带偏心重估半径，并用闭环把「剔盘沿块之后少掉的那一截」补回来（同固定档）
	radius = _hepta_build_fitted(gammas, wc, rot, target)

	var dropped: int = host._prune_to_largest_component()
	_center_board_on_origin()          # 随机 γ 会把整盘平移走，星位/判据都以原点为准
	host._cube_star_tiles = _hepta_star_current()
	print("生成随机七曜棋盘(七格网) 种子=", host._rand_seed, " 目标=", target, " 实际=", host.tiles.size(),
		" 落子格（半径=", snappedf(radius, 0.01), " 偏心=", snappedf(wc.length(), 0.01),
		" 朝向=", snappedf(rad_to_deg(rot), 1), "° 剔掉孤块=", dropped,
		"），星位：", host._cube_star_tiles.size())


func _random_heptagrid_gammas(rng: RandomNumberGenerator) -> Array:
	return _random_ngrid_gammas(7, _HEPTA_GAMMA, rng)


func _fit_ngrid_radius(dim: int, gammas: Array, wc: Vector2, target: int,
		rot: float, def_gamma: float, min_corners: int = 4) -> float:
	var lo := 0.5
	var hi := 24.0
	for _b in 26:
		var mid: float = (lo + hi) * 0.5
		if (_ngrid_tiles(dim, mid, gammas, wc, rot, def_gamma, 0, min_corners)["tiles"] as Array).size() < target:
			lo = mid
		else:
			hi = mid
	# hi = 刚好够、lo = 差一点；取离目标更近的那个
	var n_hi: int = (_ngrid_tiles(dim, hi, gammas, wc, rot, def_gamma, 0, min_corners)["tiles"] as Array).size()
	var n_lo: int = (_ngrid_tiles(dim, lo, gammas, wc, rot, def_gamma, 0, min_corners)["tiles"] as Array).size()
	return hi if absi(n_hi - target) <= absi(n_lo - target) else lo


func _fit_heptagrid_radius(gammas: Array, wc: Vector2, target: int, rot: float = 0.0) -> float:
	return _fit_ngrid_radius(7, gammas, wc, target, rot, _HEPTA_GAMMA)


func _fit_nona_radius(gammas: Array, wc: Vector2, target: int, rot: float = 0.0) -> float:
	return _fit_ngrid_radius(9, gammas, wc, target, rot, _NONA_GAMMA, host.nona_window_min_corners)


func _ngrid_box_count(dim: int, gammas: Array, rot: float, def_gamma: float, box: int) -> int:
	return (_ngrid_tiles(dim, 0.0, gammas, Vector2.ZERO, rot, def_gamma, box)["tiles"] as Array).size()


func _fit_ngrid_box(dim: int, gammas: Array, target: int, rot: float,
		def_gamma: float) -> int:
	var lo := 1
	var hi := 24
	for _b in 8:
		var mid: int = (lo + hi) / 2
		if _ngrid_box_count(dim, gammas, rot, def_gamma, mid) < target:
			lo = mid + 1
		else:
			hi = mid
	# hi = 刚好够、hi−1 = 差一点；邻域里取最接近的（含 hi+1，防止阶梯正好跨过目标）
	var best_k := maxi(hi, 1)
	var best_err := 1 << 30
	for k in range(maxi(hi - 1, 1), hi + 2):
		var err: int = absi(_ngrid_box_count(dim, gammas, rot, def_gamma, k) - target)
		if err < best_err:
			best_err = err
			best_k = k
	return best_k


func _fit_nona_box(gammas: Array, target: int, rot: float = 0.0) -> int:
	return _fit_ngrid_box(9, gammas, target, rot, _NONA_GAMMA)


func _nona_build_fitted(gammas: Array, wc: Vector2, rot: float, target: int) -> float:
	var radius: float = _fit_nona_radius(gammas, wc, target, rot)
	var best_r: float = radius
	var best_err: int = 1 << 30
	var tol: int = maxi(3, int(roundf(float(target) * 0.02)))
	for _pass in 4:
		_nona_clear()
		_nona_build(gammas, wc, radius, rot)
		var err: int = absi(host.tiles.size() - target)
		if err < best_err:
			best_err = err
			best_r = radius
		if err <= tol:
			return radius
		radius *= sqrt(float(target) / float(maxi(host.tiles.size(), 1)))
	if best_err < absi(host.tiles.size() - target):
		_nona_clear()
		_nona_build(gammas, wc, best_r, rot)
		return best_r
	return radius



func _hepta_build_fitted(gammas: Array, wc: Vector2, rot: float, target: int) -> float:
	var radius: float = _fit_heptagrid_radius(gammas, wc, target, rot)
	var best_r: float = radius
	var best_err: int = 1 << 30
	var tol: int = maxi(3, int(roundf(float(target) * 0.03)))
	for _pass in 5:
		_hepta_clear()
		_hepta_build(gammas, wc, radius, rot)
		var err: int = absi(host.tiles.size() - target)
		if err < best_err:
			best_err = err
			best_r = radius
		if err <= tol:
			return radius
		radius *= sqrt(float(target) / float(maxi(host.tiles.size(), 1)))
	if best_err < absi(host.tiles.size() - target):
		_hepta_clear()
		_hepta_build(gammas, wc, best_r, rot)
		return best_r
	return radius


func _ngrid_star_current(dim: int) -> Array[int]:
	var best: Array[int] = []
	var best_d: Array[float] = []
	for _i in dim:
		best.append(-1)
		best_d.append(-1.0)
	var center_id := -1
	var center_d := INF
	for k in host.tiles.size():
		var tt: Array = host.tiles[k]
		if tt.size() < 3:
			continue
		var c: Vector2 = _tile_center_quick(tt)
		var d: float = c.length()
		if d < center_d - 1e-9:
			center_d = d
			center_id = k
		var sec: int = posmod(int(roundi((c.angle() + PI) / (TAU / float(dim)))), dim)
		if d > best_d[sec]:
			best_d[sec] = d
			best[sec] = k
	var pts: Array[int] = []
	if center_id >= 0:
		pts.append(center_id)
	for i in dim:
		if best[i] >= 0 and best[i] != center_id:
			pts.append(best[i])
	return pts


func _hepta_star_current() -> Array[int]:
	return _ngrid_star_current(7)


func _nona_star_current() -> Array[int]:
	return _ngrid_star_current(9)


func generate_nona() -> void:
	_nona_clear()
	if host.nona_box_clip:
		var box: int = _fit_nona_box([], host._nona_target, 0.0)
		_nona_build([], Vector2.ZERO, 0.0, 0.0, box)
		host._cube_star_tiles = _nona_star_current()
		print("生成向日葵棋盘(九格网·齐边) 目标 ", host._nona_target, " 实际 ", host.tiles.size(),
			" 落子格（指标盒 ±", box, "，奇异交点 ", host._nona_last_singular,
			"），星位：", host._cube_star_tiles.size())
		return
	var radius: float = _nona_build_fitted([], Vector2.ZERO, 0.0, host._nona_target)
	host._cube_star_tiles = _nona_star_current()
	print("生成向日葵棋盘(九格网) 目标 ", host._nona_target, " 实际 ", host.tiles.size(), " 落子格（半径 ",
		snappedf(radius, 0.001), "，奇异交点 ", host._nona_last_singular,
		"），星位：", host._cube_star_tiles.size())


func _random_ngrid_gammas(dim: int, def_gamma: float, rng: RandomNumberGenerator) -> Array:
	var gs: Array = []
	var s := 0.0
	for _k in dim - 1:
		var g: float = rng.randf()
		gs.append(g)
		s += g
	gs.append(posmod(posmod(def_gamma * float(dim), 1.0) - s, 1.0))
	return gs
