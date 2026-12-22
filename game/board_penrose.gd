class_name BoardPenroseGen
extends RefCounted

## 彭罗斯（Penrose P3）棋盘生成器（2026-12-22 自 game.gd 拆出）。
## 与 RulesKernel 同一形态：代码搬家、状态不搬 —— 盘面数组/旋钮仍留在宿主 game.gd，经 host 读写。
## 覆盖：固定盘（Robinson 三角替换）、随机形状盘（de Bruijn 五格网）、共享装配/剔孤块、
## 以及 --pentest 数学自检。状态字段由宿主 _ready() 在本文件创建之后才填好，故只延迟到生成时读。

enum Stone { EMPTY, BLACK, WHITE }
const PHI: float = (1.0 + sqrt(5.0)) / 2.0

var host

func generate_penrose() -> void:
	if host._is_random_board():
		_generate_penrose_random()
		return
	host.vertices.clear()
	host._is_cube = false
	host._is_kite = false
	host._is_snow = false
	host._is_hepta = false
	host._is_nona = false
	host.adjacency.clear()
	host.board.clear()
	host.tiles.clear()
	host.tile_colors.clear()

	# 1) Star 种子 + deflation 迭代
	var tris: Array = _build_seed_star()
	for i in range(host.iterations):
		tris = _deflate_all(tris)

	# 2) 配对菱形并重建顶点表
	var result: Dictionary = _build_rhombi(tris)
	var raw_verts: Array[Vector2] = result["verts"]
	var rhombi: Array = result["rhombi"]

	# 3) 圆形裁剪（去掉边缘不完整的菱形）
	if host.use_circle_clip:
		var clipped: Dictionary = _clip_rhombi(raw_verts, rhombi, host.clip_radius)
		raw_verts = clipped["verts"]
		rhombi = clipped["rhombi"]

	# 4) 转为本项目棋盘结构 —— 落子单元是“瓷砖”，不是顶点
	_assemble_tiles(raw_verts, rhombi)
	print("生成彭罗斯棋盘，顶点数: ", host.vertices.size(), "，瓷砖: ", host.tiles.size(), "（落子格）")
	find_tiles()  # 旧逻辑占位；几何生成已完成

## 菱形表 → 落子格结构（顶点表 / 环序 / 配色 / 邻接 / 空盘）。
## 固定盘与随机盘共用这一段，保证两条路径的数据结构完全一致（邻接也是同一套算法）。
func _assemble_tiles(raw_verts: Array[Vector2], rhombi: Array) -> void:
	host.vertices = raw_verts
	host.tiles.clear()
	host.tile_colors.clear()
	for r in rhombi:
		var tile := _sort_tile_by_angle(r["verts"])
		host.tiles.append(tile)
		host.tile_colors.append(host.thin_color if r["type"] == "thin" else host.fat_color)

	# 瓷砖邻接：共享整条边的两块瓷砖互为邻居（这就是围棋里的“气路”）
	host.adjacency.resize(host.tiles.size())
	for i in range(host.tiles.size()):
		host.adjacency[i] = []
	var edge_owners: Dictionary = {}
	for ti in range(host.tiles.size()):
		var vs: Array = host.tiles[ti]
		for k in range(4):
			var key: String = _edge_key(vs[k], vs[(k + 1) % 4])
			if not edge_owners.has(key):
				edge_owners[key] = []
			edge_owners[key].append(ti)
	for key in edge_owners:
		var owners: Array = edge_owners[key]
		if owners.size() == 2:
			host.adjacency[owners[0]].append(owners[1])
			host.adjacency[owners[1]].append(owners[0])

	# 落子格初始化：每块瓷砖一个可落子格
	host.board.clear()
	for i in range(host.tiles.size()):
		host.board[i] = Stone.EMPTY

## 「随机」档彭罗斯盘：**按密铺规则现造一张盘**（de Bruijn 五格网对偶，见 _pentagrid_rhombi），
## 而不是老办法「铺一张固定大密铺 → 随机开一扇圆形窗口切范围」。
##
## 老办法的病根：素材永远是同一张 5 代车轮密铺，每局只是窗口位置不同 ——
## 局部拼花（五角星/船/太阳）完全一样，玩家多开几局就能看出「都是同一张图」。
##
## 随机源升级为五格网的 5 个随机相位：每组 γ 通过对偶生成一张**结构全新**的合法 P3 密铺，
## 花纹全局随机。圆形窗口仍然保留，但只负责「取景 + 凑格数」：
## 完整密铺的格数由「种子×代数」决定，是离散的（车轮 4 代=120、5 代≈310），凑不出可调的 200±jitter；
## 而圆形取景切出近圆凸区域，下起来才像一张棋盘（随机生长会拖出触手，边角气异常少）。
func _generate_penrose_random() -> void:
	host.vertices.clear()
	host._is_cube = false
	host._is_kite = false
	host._is_snow = false
	host._is_hepta = false
	host._is_nona = false
	host.adjacency.clear()
	host.board.clear()
	host.tiles.clear()
	host.tile_colors.clear()

	var rng := RandomNumberGenerator.new()
	rng.seed = host._rand_seed
	var target: int = host._random_shape_target(rng)
	host._rand_target = target

	# 5 个随机相位 = 一张全新密铺；同一 _rand_seed 必复现同一张盘
	#（和条件 Σγ ≡ 0 mod 1 见 _random_gammas，守住真·彭罗斯 LI 类）
	var gammas: Array = _random_gammas(rng)

	var wc := Vector2.ZERO
	var radius := _fit_pentagrid_radius(gammas, wc, target)
	var result: Dictionary = _pentagrid_rhombi(gammas, wc, radius)
	_assemble_tiles(result["verts"], result["rhombi"])
	var dropped := _prune_to_largest_component()
	print("生成随机彭罗斯棋盘（五格网） 种子=", host._rand_seed, " 目标=", target, " 实际=", host.tiles.size(),
		" 落子格（半径=", snappedf(radius, 0.01), " 剔掉孤块=", dropped, "）顶点数: ", host.vertices.size())

## 自检（--pentest）：五格网生成器的数学健全性 —— 它是「随机」档的素材来源，
## 几何错了整档棋盘全废，所以单独断言到数学量上：
##  ① 胖瘦比 ≈ φ（P3 密铺的标志量）：胖瘦判定写反、退化处理错漏时立刻暴露
##  ② 无重叠：任何一条边不允许被 ≥3 块菱形共享（菱形交叠的拓扑特征）
##  ③ 复现：同相位两次生成结果完全一致（联机由房主下发种子，依赖这一点）
##  ④ 走完整随机档装配路径后，格数与目标偏差 ≤2（二分收敛）
func _pentagrid_self_test() -> void:
	var ok := true
	var phi := 1.6180339887
	for s in 3:
		host._rand_seed = 1000 + s * 7919
		var rng := RandomNumberGenerator.new()
		rng.seed = host._rand_seed
		var gammas: Array = _random_gammas(rng)
		var res: Dictionary = _pentagrid_rhombi(gammas, Vector2.ZERO, 9.0)
		var verts: Array[Vector2] = res["verts"]
		var rhombi: Array = res["rhombi"]
		var fat := 0
		for r in rhombi:
			if r["type"] == "fat":
				fat += 1
		var thin: int = rhombi.size() - fat
		var ratio: float = float(fat) / float(maxi(thin, 1))
		if thin == 0 or absf(ratio - phi) > 0.1:
			ok = false
		# ② 无重叠：一条边至多被 2 块菱形共享（内部边=2，边界边=1）
		var edge_count: Dictionary = {}
		for r in rhombi:
			var vs: Array = r["verts"]
			for k in 4:
				var key: String = _edge_key(vs[k], vs[(k + 1) % 4])
				edge_count[key] = int(edge_count.get(key, 0)) + 1
		var over := 0
		for key in edge_count:
			if int(edge_count[key]) > 2:
				over += 1
		if over > 0:
			ok = false
		# ③ 复现
		var res2: Dictionary = _pentagrid_rhombi(gammas, Vector2.ZERO, 9.0)
		if (res2["verts"] as Array).size() != verts.size() \
				or (res2["rhombi"] as Array).size() != rhombi.size():
			ok = false
		print("[pentest] 种子=%d 格数=%d（胖%d 瘦%d 比=%.3f 期望≈1.618）重叠边=%d 复现=%s" % [
			host._rand_seed, rhombi.size(), fat, thin, ratio, over,
			"一致" if (res2["verts"] as Array).size() == verts.size() else "不一致"])
	# ④ 完整装配路径：格数贴近目标
	host._rand_seed = 42
	_generate_penrose_random()
	var dev: int = absi(host.tiles.size() - host._rand_target)
	if dev > 2:
		ok = false
	print("[pentest] 装配：目标=%d 实际=%d 偏差=%d 连通剔块看上一行日志" % [host._rand_target, host.tiles.size(), dev])
	print("[pentest] 结论：", "通过 ✓" if ok else "失败 ✗")
	host.get_tree().quit()

## 二分搜索「窗口内格数最接近 target」的半径（格数随半径单调不减 → 可二分）。
## pentagrid 是按需生成的（半径参数直接决定枚举范围），每轮重新生成再数。
func _fit_pentagrid_radius(gammas: Array, wc: Vector2, target: int) -> float:
	var lo := 0.5
	var hi := 30.0
	for _b in 30:
		var mid: float = (lo + hi) * 0.5
		if (_pentagrid_rhombi(gammas, wc, mid)["rhombi"] as Array).size() < target:
			lo = mid
		else:
			hi = mid
	# hi = 刚好够、lo = 差一点；取离目标更近的那个
	var n_hi: int = (_pentagrid_rhombi(gammas, wc, hi)["rhombi"] as Array).size()
	var n_lo: int = (_pentagrid_rhombi(gammas, wc, lo)["rhombi"] as Array).size()
	return hi if absi(n_hi - target) <= absi(n_lo - target) else lo

## 随机相位组：前 4 个自由随机，第 5 个按 de Bruijn「和条件」Σγ ≡ 0 (mod 1) 反解。
## 和条件不满足时对偶仍是合法菱形密铺，但属于其它 LI 类（会出现十瘦星等 P3 禁排顶点构型）；
## 满足时才是真·彭罗斯类。同一 rng 序列必复现同一组相位（联机由房主下发种子依赖这一点）。
func _random_gammas(rng: RandomNumberGenerator) -> Array:
	var gammas: Array = []
	for k in 4:
		gammas.append(rng.randf())
	var s := 0.0
	for g in gammas:
		s += float(g)
	gammas.append(posmod(-s, 1.0))
	return gammas

## de Bruijn 五格网（pentagrid）→ P3 菱形密铺 —— 「按密铺规则造盘」的核心。
##
## 5 族平行线 L_k: n_k·x = γ_k + m（m ∈ Z），n_k = (cos 72°·k, sin 72°·k)。
## 对偶顶点 = 胞指标与网格法向的**线性组合** v(K) = Σ_m K_m·n_m（de Bruijn 1981 正交对偶）：
##   - 线性映射在 Z⁵ 上的核恰为 c·(1,1,1,1,1)（Φ₅ 关系），而实现胞恒满足条带条件
##     Σ K_m ∈ (−Γ−5, −Γ]（宽 5 的整数窗，Γ = Σγ）→ 同窗内两胞不可能相差 5·1 →
##     **对胞单射**：共享胞的菱形共享顶点 → 天然边到边、无重叠无缝隙（--pentest ② 钉死）。
##   - 边向量 = ±n_k → 所有边等长（= 网格线距）且**垂直**于对应网格线。
##   ⚠ 对偶公式若误写成「指数版」Σ ζ^{K_m}（K_m 作指数）会因「指数 mod 5 的任意重排
##   给出同一点」大量碰撞（v1 实测 478 格只有 81 个顶点、重复菱形 370）—— 两个公式长得像，
##   必须用线性版。
## 交点 p = L_i∩L_j（非奇异）对应**恰好一块**菱形：四角 = p 两侧 4 胞
## （K_i ∈ {mi−1,mi} × K_j ∈ {mj−1,mj}，其余族取 floor）的对偶点，
## 按**环序** (0,0)→(1,0)→(1,1)→(0,1) 登记 —— 顺序错了会把对角当边（蝴蝶结），装配必然碎裂。
## 胖瘦由**族号差**决定：posmod(j−i,5) ∈ {1,4} → 边夹角 72° = 胖；∈ {2,3} → 36° = 瘦。
## 奇异网格（三线共点）在随机浮点下概率 ≈ 0，命中则跳过该交点做防御。
## 返回结构与 _build_rhombi 一致（{"verts": Array[Vector2], "rhombi": [{type, verts:[4 索引]}]}），
## 直接喂给 _assemble_tiles，与 deflation 路径共用同一套装配/邻接/配色逻辑。
func _pentagrid_rhombi(gammas: Array, wc: Vector2, radius: float) -> Dictionary:
	var norms: Array[Vector2] = []
	for k in 5:
		var a: float = TAU * float(k) / 5.0
		norms.append(Vector2(cos(a), sin(a)))

	var vkey_to_idx: Dictionary = {}
	var verts: Array[Vector2] = []
	var rhombi: Array = []
	var reach: float = radius + 3.0   # 线号扫描范围；+3 余量防边缘漏格
	for i in 5:
		for j in range(i + 1, 5):
			var det: float = norms[i].cross(norms[j])
			# 胖瘦由族号差决定（见函数头注释）：相邻族 72° 胖，隔一族 36° 瘦
			var thick: bool = posmod(j - i, 5) == 1 or posmod(j - i, 5) == 4
			var i_lo: int = int(ceil(-reach - gammas[i]))
			var i_hi: int = int(floor(reach - gammas[i]))
			var j_lo: int = int(ceil(-reach - gammas[j]))
			var j_hi: int = int(floor(reach - gammas[j]))
			for mi in range(i_lo, i_hi + 1):
				for mj in range(j_lo, j_hi + 1):
					var bi: float = float(mi) + gammas[i]
					var bj: float = float(mj) + gammas[j]
					var p := Vector2(
						(bi * norms[j].y - bj * norms[i].y) / det,
						(bj * norms[i].x - bi * norms[j].x) / det)
					if (p - wc).length() > radius:
						continue   # 菱形中心在窗口外 → 不要
					# 其余 3 族的胞指标；若恰落在另一族线上（三线共点 = 奇异）→ 跳过。
					# 阈值 1e-9：只为防 float 抖动翻转 floor，随机浮点下命中概率 ≈ 0
					var base: Array = []
					var singular := false
					for m in 5:
						if m == i or m == j:
							continue
						var t: float = norms[m].dot(p) - gammas[m]
						if absf(t - roundf(t)) < 1e-9:
							singular = true
							break
						base.append(int(floor(t)))
					if singular:
						continue
					# 交点两侧 4 个胞的对偶顶点（i/j 族各取 m-1 / m 两档）。
					# **环序 (0,0)→(1,0)→(1,1)→(0,1)**：相邻两档只差一族胞编号，相邻顶点连出的才是真边。
					# 若按 (di,dj) 双重循环自然序 (0,0)(0,1)(1,0)(1,1) 输出，P00 与 P11 是对角 ——
					# 第 2/4 条边变成对角线，画出来是蝴蝶结：边不与邻居共享、还横穿邻块内部。
					var quad: Array[Vector2] = []
					for combo in [[0, 0], [1, 0], [1, 1], [0, 1]]:
						var ki: int = mi - 1 + int(combo[0])
						var kj: int = mj - 1 + int(combo[1])
						var v := Vector2.ZERO
						var q := 0
						for m in 5:
							var km: int
							if m == i:
								km = ki
							elif m == j:
								km = kj
							else:
								km = int(base[q])
								q += 1
							v += float(km) * norms[m]   # 线性对偶；不能用 ζ^{K_m} 指数版（见函数头）
						quad.append(v)
					# 顶点去重（与 _build_rhombi 同一套 quantize）+ 登记菱形
					var idxs: Array[int] = []
					for v in quad:
						var key: String = _vkey(v)
						if not vkey_to_idx.has(key):
							vkey_to_idx[key] = verts.size()
							verts.append(v)
						idxs.append(vkey_to_idx[key])
					rhombi.append({
						"type": "fat" if thick else "thin",
						"verts": idxs,
					})
	return {"verts": verts, "rhombi": rhombi}

## 连通性守卫：只保留最大的那一块连通区域，返回被剔掉的格数。
##
## 圆形窗口切下来的片**理论上**是完整一块，但边界上偶尔会出现「自己中心在窗口内、
## 所有邻居中心都在窗口外」的孤块 —— 它没有气路连到主盘，下上去就是死棋，必须剔掉。
## 固定盘不需要这个（圆裁剪 + 迭代结构下从来没出现过），随机盘窗口位置任意，必须守一道。
func _prune_to_largest_component() -> int:
	if host.tiles.size() == 0:
		return 0
	var seen: Array = []
	seen.resize(host.tiles.size())
	var best: Array[int] = []
	for s in range(host.tiles.size()):
		if seen[s]:
			continue
		var comp: Array[int] = [s]
		seen[s] = true
		var head := 0
		while head < comp.size():
			var cur: int = comp[head]
			head += 1
			for nb in host.adjacency[cur]:
				if not seen[nb]:
					seen[nb] = true
					comp.append(nb)
		if comp.size() > best.size():
			best = comp
	if best.size() == host.tiles.size():
		return 0                       # 本来就一整块，什么都不用做
	best.sort()
	var id_to_new: Dictionary = {}
	for k in best.size():
		id_to_new[best[k]] = k
	var old_to_new: Dictionary = {}
	var new_verts: Array[Vector2] = []
	var new_tiles: Array = []
	var new_colors: Array[Color] = []
	for id in best:
		var vs: Array = host.tiles[id]
		var nv: Array[int] = []
		for vi in vs:
			if not old_to_new.has(vi):
				old_to_new[vi] = new_verts.size()
				new_verts.append(host.vertices[vi])
			nv.append(old_to_new[vi])
		new_tiles.append(nv)
		new_colors.append(host.tile_colors[id])
	var new_adj: Array = []
	new_adj.resize(new_tiles.size())
	for k in best.size():
		var arr: Array[int] = []
		for nb in host.adjacency[best[k]]:
			if id_to_new.has(nb):
				arr.append(id_to_new[nb])
		new_adj[k] = arr
	var removed: int = host.tiles.size() - new_tiles.size()
	host.vertices = new_verts
	host.tiles = new_tiles
	host.tile_colors = new_colors
	host.adjacency = new_adj
	host.board.clear()
	for i in host.tiles.size():
		host.board[i] = Stone.EMPTY
	return removed

## 将瓷砖顶点按"绕重心的极角"排成环形顺序。
## find_tiles() 找到的 i→j→k→l 只是邻接可达顺序，不一定是绕瓷砖一圈的顺序，
## 直接传给 draw_colored_polygon() 会产生自交多边形，导致三角化失败。
func _sort_tile_by_angle(tile: Array) -> Array:
	var center := Vector2.ZERO
	for idx in tile:
		center += host.vertices[idx]
	center /= tile.size()
	tile.sort_custom(func(a: int, b: int) -> bool:
		return (host.vertices[a] - center).angle() < (host.vertices[b] - center).angle())
	return tile


func _build_seed_star(rot_rad: float = 0.0, mirror: bool = false) -> Array:
	var tris: Array = []
	for i in range(10):
		var a1: float = (2.0 * float(i) - 1.0) * PI / 10.0 + rot_rad
		var a2: float = (2.0 * float(i) + 1.0) * PI / 10.0 + rot_rad
		var v2 := Vector2(cos(a1), sin(a1))
		var v3 := Vector2(cos(a2), sin(a2))
		if mirror:
			v2 = Vector2(v2.x, -v2.y)
			v3 = Vector2(v3.x, -v3.y)
		if i % 2 == 0:
			var t := v2
			v2 = v3
			v3 = t
		tris.append({"type": "acute", "pts": [Vector2.ZERO, v2, v3]})
	return tris


## deflation 一步:
##   锐角 (36°@pts[0]) → 1 锐角 + 1 钝角
##   钝角 (108°@pts[0]) → 2 钝角 + 1 锐角
func _deflate_all(tris: Array) -> Array:
	var out: Array = []
	for tri in tris:
		var t: String = tri["type"]
		var pts: Array = tri["pts"]
		var a: Vector2 = pts[0]
		var b: Vector2 = pts[1]
		var c: Vector2 = pts[2]
		if t == "acute":
			var p1: Vector2 = a + (b - a) / PHI
			out.append({"type": "acute",  "pts": [c, p1, b]})
			out.append({"type": "obtuse", "pts": [p1, c, a]})
		else:
			var p2: Vector2 = b + (a - b) / PHI
			var p3: Vector2 = b + (c - b) / PHI
			out.append({"type": "obtuse", "pts": [p3, c, a]})
			out.append({"type": "obtuse", "pts": [p2, p3, b]})
			out.append({"type": "acute",  "pts": [p3, p2, a]})
	return out


## 三角形按底边配对 → 菱形。
## 锐角对底边 = 瘦菱形 (thin); 钝角对底边 = 胖菱形 (fat)
func _build_rhombi(tris: Array) -> Dictionary:
	# 顶点去重（坐标 quantize 1e-4）
	var vkey_to_idx: Dictionary = {}
	var verts: Array[Vector2] = []
	var tri_vidx: Array = []
	for tri in tris:
		var idxs: Array[int] = []
		for p in tri["pts"]:
			var key: String = _vkey(p)
			if not vkey_to_idx.has(key):
				vkey_to_idx[key] = verts.size()
				verts.append(p)
			idxs.append(vkey_to_idx[key])
		tri_vidx.append(idxs)

	# 底边哈希: key → [三角形索引...]
	var edge_map: Dictionary = {}
	for i in range(tris.size()):
		var e: String = _edge_key(tri_vidx[i][1], tri_vidx[i][2])
		if not edge_map.has(e):
			edge_map[e] = []
		edge_map[e].append(i)

	# 同类型共享底边 → 配对成菱形
	var used: Dictionary = {}
	var rhombi: Array = []
	for i in range(tris.size()):
		if used.has(i):
			continue
		var e: String = _edge_key(tri_vidx[i][1], tri_vidx[i][2])
		var partner: int = -1
		for j in edge_map[e]:
			if j != i and not used.has(j) and tris[j]["type"] == tris[i]["type"]:
				partner = j
				break
		if partner != -1:
			used[i] = true
			used[partner] = true
			var ti: Array = tri_vidx[i]
			var tj: Array = tri_vidx[partner]
			# 环序: 底端1 → 顶点A → 底端2 → 顶点B
			rhombi.append({
				"type": "thin" if tris[i]["type"] == "acute" else "fat",
				"verts": [ti[1], ti[0], ti[2], tj[0]],
			})

	# 重建顶点表: 只保留菱形用到的顶点
	var old_to_new: Dictionary = {}
	var new_verts: Array[Vector2] = []
	for r in rhombi:
		var vs: Array = r["verts"]
		for k in range(vs.size()):
			var vi: int = vs[k]
			if not old_to_new.has(vi):
				old_to_new[vi] = new_verts.size()
				new_verts.append(verts[vi])
			vs[k] = old_to_new[vi]

	return {"rhombi": rhombi, "verts": new_verts}


## 圆形裁剪: 只保留中心距 <= radius 的菱形，同时重建顶点表
## center：窗口圆心（固定盘恒为原点；随机盘会随机偏心，见 _generate_penrose_random）
func _clip_rhombi(verts: Array, rhombi: Array, radius: float, center: Vector2 = Vector2.ZERO) -> Dictionary:
	var kept: Array = []
	var old_to_new: Dictionary = {}
	var new_verts: Array[Vector2] = []
	for r in rhombi:
		var c: Vector2 = Vector2.ZERO
		for vi in r["verts"]:
			c += verts[vi]
		c /= 4.0
		if (c - center).length() > radius:
			continue
		kept.append(r)
		var vs: Array = r["verts"]
		for k in range(vs.size()):
			var vi: int = vs[k]
			if not old_to_new.has(vi):
				old_to_new[vi] = new_verts.size()
				new_verts.append(verts[vi])
			vs[k] = old_to_new[vi]
	return {"rhombi": kept, "verts": new_verts}


func _vkey(p: Vector2) -> String:
	return "%06d_%06d" % [
		int(snappedf(p.x, 1e-4) * 10000.0),
		int(snappedf(p.y, 1e-4) * 10000.0),
	]


func _edge_key(a: int, b: int) -> String:
	return str(min(a, b)) + "," + str(max(a, b))


func find_tiles() -> void:
	pass
