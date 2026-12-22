class_name BoardKiteGen
extends RefCounted

## 「筝形」棋盘生成器（3 块筝形钝角相对拼成正三角形，正三角形再密铺成六边形块）。
## 与 RulesKernel / BoardPenroseGen 同一形态：代码搬家、状态不搬 —— 盘面数组/旋钮留在宿主 game.gd，经 host 读写。

enum Stone { EMPTY, BLACK, WHITE }

const _KITE_EPS: float = 1e-5
const _KITE_SQ3: float = 1.7320508075688772

var host

func _kite_vid(x: float, y: float, vert_map: Dictionary, vlist: Array[Vector2]) -> int:
	var qx: int = int(round(x / _KITE_EPS))
	var qy: int = int(round(y / _KITE_EPS))
	for dx in range(-1, 2):
		for dy in range(-1, 2):
			var key: String = "%d,%d" % [qx + dx, qy + dy]
			if vert_map.has(key):
				var vid: int = int(vert_map[key])
				if (vlist[vid] as Vector2).distance_squared_to(Vector2(x, y)) <= _KITE_EPS * _KITE_EPS * 4.0:
					return vid
	var key2: String = "%d,%d" % [qx, qy]
	var id: int = vlist.size()
	vlist.append(Vector2(x, y))
	vert_map[key2] = id
	return id



func _kite_patch_coords(R: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for q in range(-R, R + 1):
		for r in range(-R, R + 1):
			var s: int = -q - r
			if maxi(maxi(absi(q), absi(r)), absi(s)) > R:
				continue
			out.append(Vector2i(q, r))
	return out



func _kite_hex_cells(R: float) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var a := 1.0
	var h: float = _KITE_SQ3 * 0.5 * a
	# 候选池要留足余量：三角形中心比菱形中心偏半格，六边形外还要往外扩一圈
	var lim: int = int(ceil(R / h)) + 3
	for q in range(-lim, lim + 1):
		for r in range(-lim, lim + 1):
			var cx: float = float(q) * a + float(r) * a * 0.5
			var cy: float = float(r) * h
			for half in 2:
				var sy: float = 1.0 if half == 0 else -1.0
				# 三角形三顶点（与 _kite_quad_pts 的展开同源）：A(c)、B(c+(a,0))、V(c+(a/2, ±h))
				var vs: Array = [
					Vector2(cx, cy),
					Vector2(cx + a, cy),
					Vector2(cx + a * 0.5, cy + sy * h),
				]
				var inside := true
				for v: Vector2 in vs:
					if _kite_hex_dist(v.x, v.y) > R + 1e-9:
						inside = false
						break
				if inside:
					out.append(Vector3i(q, r, half))
	return out



func _kite_hex_dist(x: float, y: float) -> float:
	var k: float = _KITE_SQ3 * 0.5
	return maxf(maxf(absf(y), absf(y * 0.5 - k * x)), absf(y * 0.5 + k * x))



func _kite_hex_patch(R: float) -> Array:
	var cells := _kite_hex_cells(R)
	var mask: Dictionary = {}
	var order: Array[Vector2i] = []
	for c in cells:
		var key: String = "%d,%d" % [c.x, c.y]
		if not mask.has(key):
			mask[key] = 0
			order.append(Vector2i(c.x, c.y))
		# half 0 → bit0（上三角形）；half 1 → bit1（下三角形）
		mask[key] = int(mask[key]) | (1 << c.z)
	# 稳定排序：先按环号、再按角度，保证同一 R 下盘面编号确定（联机快照要一致）
	order.sort_custom(func(x: Vector2i, y: Vector2i) -> bool:
		var dx: int = maxi(maxi(absi(x.x), absi(x.y)), absi(-x.x - x.y))
		var dy: int = maxi(maxi(absi(y.x), absi(y.y)), absi(-y.x - y.y))
		if dx != dy:
			return dx < dy
		return atan2(float(x.y), float(x.x)) < atan2(float(y.y), float(y.x)))
	return [order, mask]



func _kite_quad_pts(gidx: int, sgn: float, a: float, b: float) -> Array[Vector2]:
	var h2: float = _KITE_SQ3 * 0.5 * a          # √3a/2（三角形高 = 长边）
	var h6: float = _KITE_SQ3 / 6.0 * a          # √3a/6（中心到水平边的距离）
	var h4: float = _KITE_SQ3 * 0.25 * a         # √3a/4（上/下半边高）
	var c2: float = a * 0.5
	var c4: float = a * 0.25
	var c34: float = a * 0.75
	match gidx:
		0:
			return [Vector2(-c2, sgn * h2), Vector2(-c34, sgn * h4),
				Vector2(-c2, sgn * h6), Vector2(-c4, sgn * h4)]
		1:
			return [Vector2(-a, 0.0), Vector2(-c34, sgn * h4),
				Vector2(-c2, sgn * h6), Vector2(-c2, 0.0)]
		_:
			return [Vector2(0.0, 0.0), Vector2(-c4, sgn * h4),
				Vector2(-c2, sgn * h6), Vector2(-c2, 0.0)]



func _build_kite_from_coords(coords: Array, mirror: bool = false, rot_step: int = 0,
		mask: Dictionary = {}) -> Dictionary:
	var a := 1.0                                  # 等边三角形边长（= 筝形长边）
	var b: float = a * 0.5 / _KITE_SQ3             # 筝形短边 = a/(2√3)
	var h: float = _KITE_SQ3 * 0.5 * a             # 等边三角形高 = √3a/2 = 半个菱形高
	# 密铺基向量 —— **60/120 菱形（= 两条等边三角形沿一条边对贴）的晶格**：
	#   菱形四顶点 = A(c)、B(c+(a,0))、V_上(c+(a/2, h))、V_下(c+(a/2, -h))。
	#   它沿 bu=(a,0) 与 bv=(a/2,h) 平移即密铺整平面（已验证：重叠边 0）。
	#   ⚠️ 别把它当成「1.5a/h」那套 30° 菱形：那套的 r 步长是 2h，
	#   配出的三角形成对关系不是「共享 A-B」，自检会看到连通块 == 三角形数。
	var bu := Vector2(a, 0.0)                     # 菱形晶格基向量（水平，长 a）
	var bv := Vector2(a * 0.5, h)                 # 菱形晶格基向量（60° 方向，长 a）

	var vert_map: Dictionary = {}
	var vlist: Array[Vector2] = []
	var tri_first_tile: Dictionary = {}           # 三角形号 (int) → 第一块筝形的 tile id
	var rot_n: int = posmod(rot_step, 6)

	for cd in coords:
		var q: int = cd.x
		var r: int = cd.y
		var c: Vector2 = float(q) * bu + float(r) * bv
		# 上三角形（sgn=+1，编号 0/1/2）与下三角形（sgn=-1，编号 3/4/5）。
		#
		# **两个三角形共用同一个原点 c** —— 这是整块几何的关键：
		#   上三角形的顶点朝上（V 在 c+(a/2,+h)），下三角形的顶点朝下（V 在 c+(a/2,-h)），
		#   两者的水平边都是同一条 A-B = c→c+(a,0)，于是天然共边、合起来正好是一个
		#   60/120 菱形（四顶点 A、B、V_上、V_下，四条边都长 a）。
		#   （筝形短边 b = a/(2√3) 只出现在「钝角点到两腰中点」的内部棱上，不参与跨块拼合。）
		for half in 2:
			# 半边掩码：正六边形边缘的「半菱形」只收其中一个三角形。
			# 掩码为空（旧行为）→ 两位都收，与改动前完全一致。
			if not mask.is_empty():
				var mkey: String = "%d,%d" % [q, r]
				if not mask.has(mkey) or (int(mask[mkey]) & (1 << half)) == 0:
					continue
			var sgn: float = 1.0 if half == 0 else -1.0
			var tri_no: int = (q * 3 + r) * 2 + half
			tri_first_tile[tri_no] = host.tiles.size()
			var org: Vector2 = c
			# 轮换 3 块筝形的位置 = 三角形绕自己中心转 120° 的整数倍；镜像再翻一次侧向
			var start: int = posmod(-rot_n, 3)
			var step: int = 1 if rot_n < 3 else -1
			var m_sgn: float = -sgn if mirror else sgn
			for j in 3:
				var gidx: int = posmod(start + step * j, 3)
				var ids: Array[int] = []
				for p in _kite_quad_pts(gidx, m_sgn, a, b):
					# 镜像时 x 也要翻（否则每块是镜像的、整盘却不是）
					var px: float = -p.x if mirror else p.x
					ids.append(_kite_vid(org.x + px, org.y + p.y, vert_map, vlist))
				host.tiles.append(ids)
				host.tile_colors.append(host.thin_color)

	host.vertices = vlist

	# 邻接：共享一条边（两端顶点相同）的两块筝形互为邻居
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
			(edge_map[ekey] as Array).append(i)
	for ekey2 in edge_map:
		var own: Array = edge_map[ekey2]
		if own.size() == 2:                       # 内部边：恰好两块共享；边界边只有一块
			host.adjacency[own[0]].append(own[1])
			host.adjacency[own[1]].append(own[0])

	host.board.clear()
	for i in range(host.tiles.size()):
		host.board[i] = Stone.EMPTY
	return tri_first_tile



func generate_kite() -> void:
	host.vertices.clear()
	host.adjacency.clear()
	host.board.clear()
	host.tiles.clear()
	host.tile_colors.clear()
	host._cube_star_tiles.clear()
	host._is_cube = false
	host._is_kite = true
	host._is_snow = false

	# 固定盘用 `_kite_r_actual`（由 `_apply_board_size()` 按尺寸档设定：迷你 2 / 标准 3 / 加强 4），
	# **不能**直接用 @export 的 `_kite_r` —— 那是编辑器调参用的，菜单尺寸档不会去改它。
	#
	# **正六边形边界**：选区走 `_kite_hex_patch(R)`（三角形级 pointy-top 正六边形），
	# 而不是 `_kite_patch_coords(R)`（菱形级）—— 后者轮廓必然带锯齿，见前者注释里的证明。
	var R: int = host._kite_r_actual if host._kite_r_actual > 0 else host._kite_r
	var patch := _kite_hex_patch(float(R))
	var coords: Array = patch[0]
	var mask: Dictionary = patch[1]
	var tri_first := _build_kite_from_coords(coords, false, 0, mask)
	host._cube_star_tiles = _kite_star_coords(R, tri_first)
	print("生成筝形棋盘 环数 ", R, "，菱形：", coords.size(),
		"，瓷砖：", host.tiles.size(), "（落子格），星位：", host._cube_star_tiles.size())



func _kite_star_coords(R: int, tri_first: Dictionary) -> Array[int]:
	# 固定盘不旋转也不镜像（rotate=0 / mirror=+1 是恒等变换）
	return _kite_star_sectors(_kite_hex_patch(float(R))[0], tri_first, 1.0, 0.0)



func _kite_star_sectors(coords: Array, tri_first: Dictionary, mirror: float, rot: float) -> Array[int]:
	var a := 1.0
	var bu := Vector2(a, 0.0)                     # 菱形晶格基向量（与 _build_kite_from_coords 同源）
	var bv := Vector2(a * 0.5, _KITE_SQ3 * 0.5 * a)   # 与 _build_kite_from_coords 同源，别写成 √3a
	var best: Array[int] = [-1, -1, -1, -1, -1, -1]
	var best_d: Array[float] = [-1.0, -1.0, -1.0, -1.0, -1.0, -1.0]
	var center_id := -1
	for cd in coords:
		var p: Vector2 = Vector2(float(cd.x) * bu.x + float(cd.y) * bv.x,
			float(cd.x) * bu.y + float(cd.y) * bv.y)
		p = Vector2(p.x * mirror, p.y).rotated(rot)
		var t: int = _kite_center_tri(cd.x, cd.y)
		if not tri_first.has(t):
			continue
		if cd.x == 0 and cd.y == 0:
			center_id = int(tri_first[t])
			continue
		var d: float = p.length()
		# 扇区判定必须用 **roundi 而非 floori**：正六边形的 6 个角方向（0°/60°/…/300°）
		# 恰好落在扇区**边界**上，floor 对浮点 ε 敏感 —— R=2 时 60° 方向的角三角形
		#（中心精确在 60°）实测被 floor 划进 0° 的扇区，6 个角只占 5 个扇区 → 星位只剩 6。
		# round 让边界角稳定归入「其角度对应」的扇区：0°→sec3、60°→sec4、…、300°→sec2，
		# 六角与六扇区构成双射，R=2/3/4 恒 7 星。
		var sec: int = posmod(int(roundi((p.angle() + PI) / (PI / 3.0))), 6)
		if d > best_d[sec]:
			best_d[sec] = d
			best[sec] = int(tri_first[t])
	var pts: Array[int] = []
	if center_id >= 0:
		pts.append(center_id)
	for i in 6:
		if best[i] >= 0:
			pts.append(best[i])
	return pts



func _kite_center_tri(q: int, r: int) -> int:
	return (q * 3 + r) * 2



func n_border_edges(edge_count: Dictionary) -> int:
	var n := 0
	for key in edge_count:
		if int(edge_count[key]) == 1:
			n += 1
	return n



func _kite_hex_boundary_report() -> Dictionary:
	var res: Dictionary = {"vertices": 0, "cycles": 0, "sides": 0,
		"uniform_sides": false, "six_dirs": false, "is_hex": false}
	if not host._is_kite or host.tiles.is_empty():
		return res

	# 收集「只被 1 块占用」的边（= 边界边），并统计每块筝形的 4 条边被谁占用
	var owner: Dictionary = {}
	for i in range(host.tiles.size()):
		var tt: Array = host.tiles[i]
		if tt.size() < 3:
			continue
		for k in range(tt.size()):
			var v1i: int = tt[k]
			var v2i: int = tt[(k + 1) % tt.size()]
			var ekey: String = "%d,%d" % [mini(v1i, v2i), maxi(v1i, v2i)]
			owner[ekey] = int(owner.get(ekey, 0)) + 1
	var nb: Dictionary = {}                      # 顶点 id → 相邻顶点 id 列表（只沿边界边）
	for ekey in owner:
		if int(owner[ekey]) != 1:
			continue
		var parts: PackedStringArray = (ekey as String).split(",")
		var a2: int = int(parts[0])
		var b2: int = int(parts[1])
		if not nb.has(a2):
			nb[a2] = []
		if not nb.has(b2):
			nb[b2] = []
		(nb[a2] as Array).append(b2)
		(nb[b2] as Array).append(a2)
	if nb.is_empty():
		return res
	res["vertices"] = nb.size()

	# 串环（边界是单一闭合环；若串出多环说明盘面有洞/有孤岛，直接判非六边形）
	var seen: Dictionary = {}
	var cycles: Array = []
	for s in nb:
		if seen.has(s):
			continue
		var ring: Array[int] = [s]
		seen[s] = true
		var prev: int = -1
		var cur: int = s
		var closed := false
		while true:
			var nxt: int = -1
			for cand: int in (nb[cur] as Array):
				if cand != prev:
					nxt = cand
					break
			if nxt < 0:
				break
			if nxt == s:
				closed = true
				break
			if seen.has(nxt):
				break
			ring.append(nxt)
			seen[nxt] = true
			prev = cur
			cur = nxt
		if closed:
			cycles.append(ring)
	res["cycles"] = cycles.size()
	if cycles.size() != 1:
		print("[hex] 边界不是单一闭合环（环数=", cycles.size(), "）→ 非正六边形")
		return res
	var ring2: Array = cycles[0]
	var n: int = ring2.size()
	if n < 6:
		return res

	# 逐边方向 + 长度
	var dirs: Array[float] = []
	var lens: Array[float] = []
	for i in range(n):
		var p: Vector2 = host.vertices[ring2[i]]
		var q2: Vector2 = host.vertices[ring2[(i + 1) % n]]
		var dv: Vector2 = q2 - p
		lens.append(dv.length())
		dirs.append(rad_to_deg(atan2(dv.y, dv.x)))

	# ② 同向段：连续方向相同的边归为一段（方向容差 1°，且考虑 ±180° 等价）
	var runs: Array = []                        # [{dir, count, len}]
	for i in range(n):
		var d: float = dirs[i]
		var merged := false
		if not runs.is_empty():
			var last: Dictionary = runs[runs.size() - 1]
			var dd: float = absf(fposmod(d - float(last["dir"]) + 180.0, 360.0) - 180.0)
			if dd < 1.0:
				last["count"] = int(last["count"]) + 1
				last["len"] = float(last["len"]) + lens[i]
				merged = true
		if not merged:
			runs.append({"dir": d, "count": 1, "len": lens[i]})
	# 首尾同向则合并（环是闭合的）
	if runs.size() > 1:
		var first: Dictionary = runs[0]
		var last2: Dictionary = runs[runs.size() - 1]
		var dd2: float = absf(fposmod(float(first["dir"]) - float(last2["dir"]) + 180.0, 360.0) - 180.0)
		if dd2 < 1.0:
			last2["count"] = int(last2["count"]) + int(first["count"])
			last2["len"] = float(last2["len"]) + float(first["len"])
			runs.remove_at(0)
	res["sides"] = runs.size()

	# ② 六段等长
	var uni := runs.size() == 6
	if uni:
		var l0: float = float(runs[0]["len"])
		var c0: int = int(runs[0]["count"])
		for r in runs:
			if absf(float(r["len"]) - l0) > 1e-4 or int(r["count"]) != c0:
				uni = false
	res["uniform_sides"] = uni

	# ③ 六段方向等差 60° 走满一圈
	var six := uni
	if six:
		var ds: Array[float] = []
		for r in runs:
			ds.append(fposmod(float(r["dir"]), 180.0))
		ds.sort()
		# 折到 [0,180) 后，正六边形的边方向 = {0, 60, 120} 各出现两次
		var want: Array[float] = [0.0, 60.0, 120.0]
		for w: float in want:
			var hit := 0
			for d2: float in ds:
				if absf(fposmod(d2 - w + 90.0, 180.0) - 90.0) < 1.0:
					hit += 1
			if hit != 2:
				six = false
	res["six_dirs"] = six

	res["is_hex"] = uni and six and cycles.size() == 1
	print("[hex] 边界环：顶点 %d | 环 %d | 同向段 %d | 各段等长 %s | 方向谱 {0,60,120}×2 %s | 正六边形 %s" % [
		n, cycles.size(), runs.size(), "✓" if uni else "✗", "✓" if six else "✗",
		"✓" if res["is_hex"] else "✗"])
	if not res["is_hex"]:
		var txt := ""
		for r in runs:
			txt += "%.0f°×%d " % [float(r["dir"]), int(r["count"])]
		print("[hex] 实际同向段：", txt)
	return res


