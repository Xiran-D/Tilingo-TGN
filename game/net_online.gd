class_name OnlineNet
extends RefCounted

## 联机（客户端-服务器权威模型）+ 联机流程 UI：等待页 / 准备页 / 格数档 / 双方各选一张棋盘（picking）
## + 悔棋裁决弹窗 + 联机悔棋。
## 与 RulesKernel / BoardPenroseGen 同一形态：代码搬家、状态不搬 —— 联机状态字段、选盘状态、控件句柄
## 全部留在宿主 game.gd，经 host 读写；日志 / 绘制 / _process / _input 仍在宿主按原样调用（经薄委托）。
## 通道只走 Steam P2P（NetChannel = SteamTransport）；ENet / 自建中继已删除。

enum Stone { EMPTY, BLACK, WHITE }
enum { LOCAL, VS_AI, ONLINE }

const NET_PICK_RANDOM: int = -2
const PICK_FLIP_SECONDS: float = 1.0
const PICK_FLIP_STEP: float = 0.11
const PICK_FOCUS_SCALE: float = 0.22
const PICK_RESULT_SECONDS: float = 1.3
const PICK_SECONDS: float = 30.0
const PICK_SLOT_BODY_ALPHA: float = 0.80
const PICK_SNAP_SPEED: float = 14.0
const SIZE_TIERS: Array = [
	{"label": "小", "hint": "9×9 · 约 57~90 格", "range": [55, 115], "size": GameConfig.SMALL},
	{"label": "中", "hint": "13×13 · 约 144~183 格", "range": [135, 210], "size": GameConfig.STANDARD},
	{"label": "大", "hint": "19×19 · 约 288~408 格", "range": [280, 420], "size": GameConfig.ENHANCED},
]
const UNDO_LIMIT_ONLINE: int = 3

var host

func _opposite_stone(c: int) -> int:
	return Stone.WHITE if c == Stone.BLACK else Stone.BLACK



func _is_net_server() -> bool:
	# 仅表示「本端是否为权威方（房主）」；
	# 与 _net_connected（是否处于已连接对局）解耦，避免 _on_peer_joined 里出现
	# 「要先 _net_connected 才设 _net_connected」的循环依赖。
	# ★ 2026-09-30 §24 第 5 步：原先这里是 `if _chan != null: return _is_host`，
	#   兜底才是 `multiplayer.is_server()`（ENet）。自建中继 / ENet 双双下线后
	#   **只剩通道一条路**，而且 Steam 侧从来没有 `MultiplayerPeer`（P2P 是我们自己读包）
	#   ⇒ 兜底那一行是**永远走不到**的代码（留着会让"权威怎么定"看起来有两个来源）。
	return host._is_host


func _can_local_play() -> bool:
	if host.game_over or not host._net_connected:
		return false
	if host.game_mode != ONLINE:
		return true
	if host._net_phase != "playing":
		return false   # 双方准备阶段，禁止落子/停手/认输
	if host._net_awaiting:
		return false
	# ★ 悔棋请求在飞时冻结一切行动：对方正在决定要不要撤，我方此时落子/停手/认输，
	#   会让"退回到我上一手之前"这个语义当场失效（判据 `--undotest` ⑥ 盯着这条）。
	if host._undo_freeze:
		return false
	return host.current_player == host._net_color


func _start_network() -> bool:
	host._is_host = GameConfig.is_host
	# 抽签前的槽位：房主黑、加入方白。**真颜色由抽签定**（抽中谁选的盘谁执白，见
	# `_host_start_game()`）；加入方这里只是占位，房主会在 `init` 里下发。
	host._net_color = Stone.BLACK if host._is_host else Stone.WHITE
	host._net_phase = "waiting" if GameConfig.online else "playing"
	# ★ 2026-12-07：联机**先停在等待页**（`waiting`）—— 对手到齐后由
	#   `_on_peer_joined()`（房主）/ 收到 `init`（加入方）推进到 `ready`。
	#   `--onlinetest` 单进程自环没有真实对端，它自己下面那个分支会显式改回 `playing`。
	host._ready_set = {}
	# 选盘状态每局清空（铁律 8：清空点也是写点 —— 残留上一局的选盘会让"双方都选完了"假成立）
	host._board_pick = {}
	host._net_board_chosen = -1
	host._sized_tier = 1
	# ★ 2026-09-30 §24 第 5 步删掉了这里的 5 行：`Matchmaking.server_url = …` 与四条
	#   `NetworkManager.*.connect(…)`（peer_joined / peer_left / connected_to_host /
	#   disconnected_from_host）—— 前者属于自建信令服，后者属于 ENet 直连，双双下线。
	#   ⇒ 随之变成**死函数**的 `_on_peer_left` / `_on_net_connected` / `_on_net_disconnected`
	#     也一并删了（它们原本只被这四行引用）；`_on_peer_joined` **保留** ——
	#     Steam 侧的 `_on_relay_ready()` 会直接调它。
	if "--steamnet" in host._argv():
		# Steam P2P 自环自检：**同一 Steam 账号、同一台机器**下把对端强制设为自己。
		# ★ 为什么必须强制：实测（`--steamp2p`）同账号 `joinLobby` 自己建的房返回 OK，
		#   但**成员数仍是 1** —— 一个 SteamID 在一个房里只算一个成员 ⇒ 「等对端加入」
		#   这条路在单账号下永远不会成立；而 P2P **回环本身是通的**（发送返回 true、
		#   自己的 readP2PPacket 能收到，只是来源 id 报 0）⇒ 指定对端即可跑通整条链路。
		# ★★ **必须先初始化、再取自己的 id**：`my_id()` 在 `ensure_init()` 之前返回 **0**，
		#    于是 peer_override=0（=不覆盖）⇒ 自检退化成"等第二个成员"⇒ 永远等不到
		#    ⇒ 进程挂死到被 timeout 杀；而 stdout 走管道是块缓冲，被杀时不 flush
		#    ⇒ **日志一个字都没有**，看起来像"代码根本没跑"。实测踩了这一脚。
		host._steamnet_active = true
		if not SteamNet.ensure_init():
			print("[steamnet] 环境不可用：state=%s reason=%s" % [SteamNet.state(), SteamNet.reason()])
			print("[steamnet] 结论：失败 ✗（环境不可用 ≠ 代码坏；请先开 Steam 客户端并登录）")
			host.get_tree().quit()
			return false
		host._steam_peer_override = SteamNet.my_id()
		if host._steam_peer_override == 0:
			print("[steamnet] 结论：失败 ✗（初始化后仍拿不到自己的 SteamID64）")
			host.get_tree().quit()
			return false
		print("[steamnet] 自检：Steam 自环模式（对端强制为自己 =%d）" % host._steam_peer_override)
		_steamnet_watchdog()
	if "--onlinetest" in host._argv():
		# 单进程自环：跳过真实网络，直接模拟已连接（仅用于离线自检 _apply_action 路径）
		host._net_connected = true
		host._peer_white = 1
		# ★ 2026-12-07：没有真实对端 ⇒ 不进等待页（`_can_local_play()` 要求 playing）
		host._net_phase = "playing"
		print("联机自检：跳过真实网络，进入自环模式")
		return true
	var err: int
	if _use_steam():
		# Steam P2P（第 2 步）：NAT 穿透由 Steam 自己做，不需要我们运维中继服务器。
		# ★ 房主的 lobby_id 是**异步回调**给的 ⇒ 本函数返回 true 时它可能还是 0，
		#   这不是错误 —— 房间号要在 `_on_steam_lobby_ready()` 里回填（见那里的说明）。
		var sa := _steam_arg()
		var st := SteamTransport.new()
		host.add_child(st)
		st.relay_ready.connect(_on_relay_ready)
		st.message_received.connect(_on_relay_message)
		st.relay_failed.connect(_on_relay_failed)
		st.lobby_ready.connect(_on_steam_lobby_ready)
		# ★ 语音入站（2026-11-01）：只连**基类**那条信号 —— 将来再加通道时这一段零改动。
		st.voice_received.connect(host._on_voice_packet_in)
		err = st.start(int(sa["lobby"]), str(sa["role"]), int(sa["peer"]))
		if err != OK:
			st.queue_free()
			GameConfig.connection_error = "Steam 联机启动失败：%s（%s）" % [SteamNet.state(), SteamNet.reason()]
			printerr("联机启动失败：", GameConfig.connection_error)
			GameConfig.online = false
			Transition.change_scene("res://game/menu.tscn")
			return false
		host._chan = st
		print("联机启动（Steam P2P）：", sa["role"], " | lobby=", sa["lobby"], " | peer_override=", sa["peer"])
		# ★ 2026-12-07：把「等对手」变成屏幕上看得见的一屏（用户口令）。
		#   房间号由 `lobby_ready` 异步回填 ⇒ 本屏先显示"申请中"，`_on_steam_lobby_ready()`
		#   里再刷新一次（两处都调 `_refresh_wait_overlay()`，状态只有一个真源）。
		_show_wait_overlay()
		return true
	# ★★ 2026-09-30 §24 第 5 步：这里原本还有两路 ——
	#   ① `if _use_relay():` 自建 TCP 中继（`RelayTransport` + `Matchmaking.relay_host/port`）；
	#   ② 兜底的 ENet 直连（`NetworkManager.create_server / join_server`）。
	#   两条都随「删除自建联机代码」一起删掉了，所以走到这里 = **没有任何可用通道**。
	#   ★ 必须**显式报错回菜单**，不能静默返回 true：静默的话进程会停在"等初始盘面"，
	#     看起来像网络卡住（本工程在 `--steamnet` 看门狗那里踩过同一类坑：
	#     失败不打印 ⇒ 下游只能看到"没结论"，不知道卡在哪一步）。
	GameConfig.connection_error = "联机启动失败：未指定联机方式（第 5 步后线上只有 Steam P2P 一条通道）"
	printerr("联机启动失败：", GameConfig.connection_error)
	GameConfig.online = false
	Transition.change_scene("res://game/menu.tscn")
	return false



func _use_steam() -> bool:
	return not _steam_arg().is_empty()



func _steam_arg() -> Dictionary:
	# ★ `--onlinetest`（单进程自环，**不进网络**）显式返回空：它把 `mode` 置成 ONLINE
	#   （见 `_ready()` 开头的预处理），不排除就会命中下面那条菜单路径 ⇒ `_use_steam()` 为真。
	#   眼下虽然被 `_start_network()` 里那个 `--onlinetest` 分支抢先 `return true` 兜住，
	#   但那是**靠分支顺序**兜住的 —— 顺序一变就静默分叉，所以判据要写在判据自己身上。
	if "--onlinetest" in host._argv():
		return {}
	for a in host._argv():
		if a == "--steamhost":
			return {"role": "host", "lobby": 0, "peer": host._steam_peer_override}
		if a == "--steamnet":
			# 自检：同机同账号自环（对端强制为自己，见 _start_network 里的说明）
			return {"role": "host", "lobby": 0, "peer": host._steam_peer_override}
		if a.begins_with("--steamjoin="):
			# ⚠️ 解析失败（用户输错）时 lobby 会是 0 ⇒ 交给 SteamTransport 判错并给提示，
			#    不要在这里静默退化成"当房主"（那种错法最难查）。
			return {"role": "guest", "lobby": int(a.split("=", true, 1)[1]), "peer": 0}
	# ★★ 菜单路径（§21 第 3 步）：命令行没给参数时读 `GameConfig` —— **两边产出同一个字典**，
	#   所以 `_start_network()` 的第三路与 `SteamTransport` 一个字都不用改。
	# ★★ 两个条件**一个都不能少**（2026-09-30 §24 追修，P0 实测）：`mode` 回答"这一局
	#   **是不是**联机"，`net_channel` 回答"联机**走哪条通道**" —— 两者正交，只认一边必然误判另一边。
	#   · 只认 `net_channel`（首版写法）的代价：第 5 步后通道**恒为** `CHAN_STEAM`（自建档已删）
	#     ⇒ 判据恒真 ⇒ **单机/人机局**与**全部游戏侧自检**都被 `_ready()` 的预处理改写成
	#     ONLINE + Steam。Steam 客户端在跑时**真的建了个大厅**（`--hatdead` 实测建了 lobby，
	#     之后卡在"等对端"，退出时 `Stalled cross-thread pipe` ⇒ exit=1）；
	#     不在跑时自检**整条不跑**（日志零判据行）而 `exit` 仍是 0 ——
	#     `--captest` / `--gridtest` / `--randtest` / `--cubetest` 就是这样假绿过去的。
	#   · 只认 `mode` 的代价：菜单里选了 Steam 但没点"进入对局"时会被当成联机（同类静默分叉）。
	#   ★ `mode` 是**安全**的那一半：它由菜单在同一个必经点写（`_push_board_choice()` 旁，
	#     见 `menu.gd::_host_enter_game()` / `_steam_join_by_id()` / `_start_from_setup()`），
	#     铁律 8"一处写、一处读"。自检/直接启动 `game.tscn` 时它是 `-1` ⇒ 天然不联机。
	#   ⇒ 结构守卫 **S33** 钉的就是下面这一行（少写一半立即红）。
	if GameConfig.mode == GameConfig.ONLINE and GameConfig.net_channel == GameConfig.CHAN_STEAM:
		var as_host: bool = GameConfig.is_host
		return {
			"role": "host" if as_host else "guest",
			# 房主侧 lobby 恒 0（id 由 `createLobby` 的异步回调给出，见 `_on_steam_lobby_ready`）；
			# 加入方必须带真实 id —— 为 0 时 `SteamTransport.start()` 会判错，不会静默当房主。
			"lobby": 0 if as_host else GameConfig.steam_lobby,
			"peer": host._steam_peer_override,
		}
	return {}



func _on_steam_lobby_ready(lobby_id: int) -> void:
	# 房主显示 4 位短码（菜单建房时写进 lobby data）；读不到才退回 lobby_id
	var short: String = String(SteamNet.lobby_get_data(lobby_id, SteamNet.LOBBY_CODE_KEY))
	GameConfig.invite_code = short if short != "" else str(lobby_id)
	host._update_hud()
	_refresh_wait_overlay()      # 等待页上的房间号/邀请按钮在这一刻才派生得出（见 `_refresh_wait_overlay()`）
	# ★ 联机大厅（2026-10-01）：房主把自己的标识写进 lobby data，陌生人浏览大厅时读到并显示。
	#   只有房主写（加入方不建房、没有 lobby 可写）。`game` 是浏览时的过滤键（SteamNet.request_lobby_list）。
	SteamNet.lobby_set_data(lobby_id, SteamNet.LOBBY_GAME_KEY, SteamNet.LOBBY_GAME_TAG)
	SteamNet.lobby_set_data(lobby_id, SteamNet.LOBBY_NAME_KEY, SteamNet.my_persona())
	SteamNet.lobby_set_data(lobby_id, SteamNet.LOBBY_RECORD_KEY, GameConfig.record_str())
	# ★ 固定前缀的一行，便于自动化核对（阴性对照仪也靠它）
	print("[steamnet] 房间号 lobby_id=", lobby_id)



func _steam_net_selftest_finish() -> void:
	print("[steamnet] ---- 判据 ----")
	var checks: Array = []

	# ★★ 判据名的格式纪律（**必须遵守，否则这条红读不出来**）：
	#   名字里**不许用全角括号**，用 `｜` 分隔 —— 阴性对照仪靠 `line.split("（")[0]`
	#   切出"哪一条判据红了"，名字里带全角括号会把尾巴切掉，于是那条红退化成
	#   「无编号判据红，看结论」（第 1 步 `②a` / `④c` 就是这么被吞掉理由的，本轮又犯一次）。
	#   ★ 这条纪律现在有**静态守卫**：struct_guard.py 的 S26 扫 `append(["…` 里的第一段字符串。
	checks.append(["① 通道是 SteamTransport｜第三路真的接上了，不是退回中继/ENet",
			host._chan is SteamTransport, "类型=%s" % ("SteamTransport" if host._chan is SteamTransport else str(host._chan))])
	var st: SteamTransport = host._chan as SteamTransport
	checks.append(["② 通道已就绪 is_live()", st != null and st.is_live(),
			"is_live=%s" % str(st != null and st.is_live())])
	var lid := st.get_lobby_id() if st != null else 0
	checks.append(["③ 拿到有效 lobby_id｜建房回调真的回来了", lid != 0, "lobby_id=%d" % lid])
	var my := SteamNet.my_id()
	checks.append(["④ 对端是自己｜证明 peer_override 生效｜同账号自环",
			st != null and st.get_peer() == my, "peer=%d 自己=%d" % [
					st.get_peer() if st != null else -1, my]])
	# ★⑤ 最有牙齿的一条：初始盘面**真的经 P2P 回环被应用了** ——
	#   发送 / 编码 / Steam 投递 / 读取 / 解码 / 应用，任何一环断了都到不了这里。
	#   ⚠️ 口径必须是 `_init_applied`（只在收到 init 那一刻置真），**不能**读 `_net_connected`：
	#     后者是双向语义，房主在 `_on_relay_ready() → _on_peer_joined()` 里就把它置真了 ——
	#     实测（阴性对照 E3：收包全被过滤）卡在等盘面时它**依然是 true** ⇒ 读它 = 恒真式。
	checks.append(["⑤ 初始盘面经 P2P 回环送达且已应用｜_init_applied 置真", host._init_applied,
			"_init_applied=%s _net_connected=%s 瓷砖=%d" % [
					str(host._init_applied), str(host._net_connected), host.board.size()]])

	# ⑥ 业务消息真往返：临时再发一条**自定义**消息（不经对局业务路径），断言收到
	var got: Array = []
	var cb := func(m: Dictionary) -> void:
		got.append(str(m.get("m", "")))
	if st != null:
		st.message_received.connect(cb)
		st.send_message({"m": "probe_steamnet", "n": 42})
	var w := 0
	while got.is_empty() and w < 180:
		await host.get_tree().process_frame
		w += 1
	if st != null:
		st.message_received.disconnect(cb)
	checks.append(["⑥ 业务消息真往返｜发一条自定义消息，经 P2P 回环收到",
			got.has("probe_steamnet"), "等待 %d 帧 收到=%s" % [w, str(got)]])

	# ⑦ 房间号真的**回填进了配置** —— 第 3 步的菜单/大厅 UI 就挂在 `lobby_ready` 上。
	# ★ 为什么必须单列一条：③ 读的是 `st.get_lobby_id()`（传输层内部状态），
	#   本条读的是 `GameConfig.invite_code`（「信号 → 回调 → 回填」那一整条链路）。
	#   把 `st.lobby_ready.connect(_on_steam_lobby_ready)` 摘掉、或在 `_on_steam_lobby_ready`
	#   里把赋值删掉，**③ 照样绿** —— 只有本条会红。那种坏法在 UI 上的表现是
	#   "房主进对局后房间号永远是空的"，而其它判据一片绿（静默失效）。
	var lid_s := str(lid)
	checks.append(["⑦ 房间号已回填 GameConfig.invite_code｜lobby_ready 信号真接到了 handler",
			lid != 0 and GameConfig.invite_code == lid_s,
			"invite_code=%s 期望=%s" % [GameConfig.invite_code, lid_s]])

	# ⑦b 邀请好友按钮（2026-10-21 用户口令「在游戏里直接点击就能召唤 steam 邀请好友窗口」）：
	#   房主建房后它必须**真的出现在 HUD 上且可点**。
	#   ★ 为什么这条必须在这里（`--steamnet` 自环）而不是在 HUD 布局自检里：
	#     它是**联机专属**控件，只有走到"房主 + 房间号已回"这一刻才该出现 ——
	#     布局自检跑在本地档，永远看不到它（量不到 = 等于没有判据）。
	#   ★ 先重派生一次再量：可见性的唯一写点是 `_update_hud() → _refresh_invite_btn()`，
	#     判据要量的是**派生结果**，不是在别处手写一个 visible=true 来通过。
	#   ⚠️ 必须排在下面 ⑧ 的阴性对照**之前**：`close_relay()` 会退房 ⇒ 房间号归零 ⇒
	#     按钮按设计变成"不可点"，那时再量就是拿一个已失效的状态当被测物。
	host._update_hud()
	var inv_exists: bool = host._invite_btn != null and is_instance_valid(host._invite_btn)
	var inv_vis: bool = inv_exists and host._invite_btn.visible
	var inv_can: bool = inv_exists and not host._invite_btn.disabled
	checks.append(["⑦b 邀请好友按钮在房主态可见且可点｜用户口令的入口真的存在",
			inv_exists and inv_vis and inv_can,
			"存在=%s 可见=%s 可点=%s 房间号=%s 提示=%s" % [
					str(inv_exists), str(inv_vis), str(inv_can),
					GameConfig.invite_code,
					(host._invite_btn.tooltip_text if inv_exists else "")]])

	# ⑧ 阴性对照：证明 ② 不是恒真（关掉之后必须转 false）
	if st != null:
		st.close_relay()
	checks.append(["⑧ 关闭后 is_live() 转 false｜阴性对照：证明 ② 不是恒真",
			st != null and not st.is_live(), "关闭后 is_live=%s" % str(st != null and st.is_live())])

	var failed: Array = []
	for c in checks:
		var okc: bool = (c[1] is bool) and (c[1] as bool)
		if not okc:
			failed.append(str(c[0]))
		print("[steamnet] %s %s（%s）" % [c[0], "✓" if okc else "✗", c[2]])
	print("[steamnet] 判据 %d 条，失败 %d 条%s" % [checks.size(), failed.size(),
			"" if failed.is_empty() else "：" + ", ".join(failed)])
	print("[steamnet] 结论：", "通过 ✓" if failed.is_empty() and checks.size() > 0 else "失败 ✗")
	host.get_tree().quit()



func _steamnet_watchdog() -> void:
	await host.get_tree().create_timer(30.0).timeout
	var lid := -1
	var peer := -1
	var live := false
	if host._chan is SteamTransport:
		lid = (host._chan as SteamTransport).get_lobby_id()
		peer = (host._chan as SteamTransport).get_peer()
		live = host._chan.is_live()
	print("[steamnet] 看门狗：30 秒内没走完（卡在等建房回调 / 等 P2P 回环）")
	print("[steamnet] 现场：_chan=%s｜lobby_id=%d｜peer=%d｜is_live=%s｜_init_applied=%s｜_net_connected=%s" % [
			str(host._chan), lid, peer, str(live), str(host._init_applied), str(host._net_connected)])
	# ★★ 结论行的**前缀必须与主出口逐字一致**（`[steamnet] 结论：`）——
	#   这个自检有**两个出口**（正常跑完 / 看门狗兜底），而下游解析器（阴性对照仪、
	#   回归里的 grep）只认这一个前缀。首版写成「看门狗：… ⇒ 结论：失败 ✗」，
	#   字符串里**不含** `[steamnet] 结论` ⇒ 对照仪当场报「?? 没找到结论行（自检没跑起来 /
	#   进程挂了）」，把一条**明明打出来了的红**读成了"没有结论"（实测踩过）。
	#   ⇒ 第 1 步那条教训的新面孔：**同一个自检有多条出口时，每条出口的格式必须与
	#     解析器约定逐字一致**；多一条出口就要多验一次格式。
	print("[steamnet] 结论：失败 ✗（看门狗超时：等建房回调 / 等 P2P 回环没走完）")
	host.get_tree().quit()



func _net_send_action(action: Dictionary) -> void:
	if not host._net_connected:
		print("未连接到对局，无法发送动作")
		return
	if host._chan == null:
		# 通道未建立 ⇒ **不许退回"本地应用"**：那会让两端状态**静默分叉**（最难查的一类）。
		# 显式报错、丢弃动作。`--onlinetest` 自环虽然满足 `_net_connected=true` 却没有通道，
		# 但它从来不走本函数（判据里直接调 `_apply_action`），所以不受影响。
		printerr("对局通道未建立，动作被丢弃：", action)
		return
	# 房主本地即权威 → 应用 + 发给对端；加入方发给房主等待回放
	if host._is_host:
		# ★ 2026-11-03：**先归一化再应用/广播** —— 「随机」哨兵只在这里变成具体盘 id，
		#   广播出去的也是那一份（否则加入方会自己再掷一次，见 `_normalize_net_action()`）。
		var a: Dictionary = _normalize_net_action(action)
		_apply_action(a)
		host._chan.send_message({"m": "apply", "action": a})
	else:
		host._net_awaiting = true
		host._chan.send_message({"m": "request", "action": action})


func _on_relay_ready() -> void:
	if host._is_host:
		# 通道就绪 ⇒ 等价于「对方已加入」，房主随即下发初始盘面。
		# （`peer_id` 传 2 只是沿用中继时代的占位：真正用到的是 `_peer_white` 这个槽位，
		#   而且通道**从不拿它做 RPC 目标** —— 证据见 `_on_peer_joined()` 的函数体。）
		#   ★ 第 5 步后只有 Steam 一条通道，将来若把 2 改成别的值也**不该**改行为，
		#     它只是个"非负数"占位（`_peer_white < 0` 才是"还没有对端"的判据）。
		_on_peer_joined(2)
	else:
		print("[Chan] 已连上房主，等待初始盘面…")
		host._update_hud()
		# 加入方的等待页从"正在连接房主"切到"已连上，等房主开局"（同一派生点）
		_refresh_wait_overlay()


func _on_relay_message(msg: Dictionary) -> void:
	match msg.get("m", ""):
		# ---- 悔棋协议（2026-10-02）：请求 / 回执，两条都不是"权威动作" ----
		# ★ 刻意**不进** `_apply_action`/`_validate_action`：那套是"房主权威 → 直接执行"，
		#   而悔棋是**双方同意**语义 —— 收到 req 不能自顾自地撤，必须先问本机玩家。
		#   另起两个 m 值的原因就在这里（塞进 action 里就得给 `_validate_action` 加豁免，
		#   那会让"回合校验"这层多出一个例外口子）。
		"undo_req":
			var asker: int = int(msg.get("color", -1))
			if asker < 0 or asker == host._net_color:
				return
			if host._undo_pending_from >= 0:
				return      # 本机也有请求在飞 → 双方各提各的会打成死循环，忽略后到的那条
			_on_undo_req_received(asker)
		"undo_res":
			_on_undo_res_received(bool(msg.get("ok", false)), int(msg.get("target_color", -1)))
		# ⚰️ 2026-11-02 墓碑（名字不许回收）：这里原有 `"emote"` 分支（收到对端表情 ⇒
		#   `_play_emote(1, idx)`）。整套表情删除后这个 m 值不再有人发，也就不该有人收。
		# ★ 协议兼容性：老的客端（旧版本）仍可能发 `m="emote"` —— 落到本函数的 `_` 默认分支
		#   被忽略即可，**不需要**在这里留一条空分支（留了反而让人以为它还活着）。
		"chat":
			# ── 文字聊天（2026-11-01）──
			# ★ 与表情同一定位：不改棋盘状态、不要房主仲裁 ⇒ **不进** `_apply_action`。
			# ★ 清洗与截断的唯一实现在 `_sanitize_chat()`：这里**不再校验一遍**。
			#   两处各校验一次的话，删掉其中一处判据根本不会红（行为被另一处兜住）——
			#   那是"看着两道防线、实际只有一道"（§111 同一公式只许一处）。
			#   这里只负责把 Variant 收成 String（§109：Dictionary 取值赋给 String 形参前显式转）。
			host._append_chat(1, str(msg.get("t", "")))
		"request":
			# 仅房主处理：校验 → 本地应用 → 广播回放给对端
			if not host._is_host:
				return
			# ★ 2026-11-03：与 `_net_send_action()` 的房主分支**同一个归一化入口** ——
			#   加入方点「随机」时发来的是哨兵，这里换成具体 id 后再校验/应用/广播。
			#   两处各写一遍的话，只改一处就会让"加入方点随机"与"房主点随机"行为分叉。
			var action: Dictionary = _normalize_net_action(msg["action"])
			if not _validate_action(action, host._peer_white):
				print("拒绝非法/非当前回合动作：", action)
				return
			_apply_action(action)
			host._chan.send_message({"m": "apply", "action": action})
		"apply":
			_apply_action(msg["action"])
			host._net_awaiting = false
		"init":
			var data: Dictionary = msg["data"]
			# ★ 座位可选之后这一行是**加入方执色的唯一真源**（`_start_network()` 里那个
			#   `Stone.WHITE` 只是占位；房主执白时真值在这里覆盖成黑）。按本工程口径
			#   （§109）Dictionary 取值赋给 int 前显式 `int()` —— 解码层给的是 Variant。
			host._net_color = int(data["net_color"])
			_apply_snapshot(data)
			host._net_connected = true
			host._init_applied = true    # ★ `--steamnet` 判据 ⑤ 读这个（理由见变量声明处）
			host._update_hud()
			print("已接收房主初始盘面，开始对局")
			if host._steamnet_active:
				# Steam 自环自检：能走到这里就说明「建房 → lobby_id → P2P 回环 → 解码 →
				# _apply_snapshot → _net_connected」整条链已经跑通（判据见 _steam_net_selftest_finish）。
				_steam_net_selftest_finish()
				return
			# ★ 2026-09-30 §24 第 5 步：这里原有两条 `_matchtest_active`（自建中继
			#   邀请自检）分支 —— 客户端核对 `board[0]` 那条、以及下面 `if not …` 的
			#   "自检跳过准备阶段" 那条，随自检一起删除。现在**无条件**进准备阶段。
			#   Steam 自检（`_steamnet_active`）走的是上面那条 `return`，不受影响。
			# ★ 2026-12-07：加入方的等待页退场 —— 「已连上房主、拿到盘面」才会走到这里；
			#   此后由准备 / 格数档 / 选盘三屏接管（等待页不再出现）。
			_clear_wait_overlay()
			host._net_phase = "ready"
			_show_ready_overlay()


func _on_relay_failed() -> void:
	# ★ 这个回调是 `NetChannel` 基类的契约（各实现共用）。虽然第 5 步后线上只剩 Steam，
	#   这里**仍然保持"通道无关"的写法**、不硬编码 "Steam"：将来再加一条通道时它会自动跟上。
	#   反例就在眼前 —— 2026-09-30 §21 第 3 步之前这里写死的是"中继"，接上 Steam 后
	#   掉线提示会对玩家说"中继连接已丢失"（玩家根本不知道有中继这回事）。
	print("[Chan] 对局通道中断（%s）" % ("Steam" if host._chan is SteamTransport else "未知通道"))
	host._net_connected = false
	host._net_phase = "playing"
	host._net_awaiting = false
	_clear_wait_overlay()
	_clear_ready_overlay()
	# 选盘阶段掉线：覆盖层与已选的一半都要清 —— 留着会让"对方已选"挂在屏幕上
	# （而对手已经不在了），而且下一局 `_enter_board_pick()` 会以假的半数直接开局。
	_clear_size_tier_overlay()
	_clear_board_pick_overlay()
	host._board_pick = {}
	host._sized_tier = 1
	host._show_result_overlay("与对家断开", PackedStringArray(["与对家的连接已丢失"]))
	host._update_hud()


func _apply_action(action: Dictionary) -> void:
	match action["type"]:
		"place":
			host.place_stone(action["tile"])
		"pass":
			# 容错：正常路径上 color 必存在（_validate_action 已校验），
			# 缺失时退回当前回合方，避免畸形动作把对局打断
			_apply_pass(int(action.get("color", host.current_player)))
		"resign":
			host._resign_game(action["loser"])
		"reset":
			host.restart_game(int(action.get("seed", -1)))
		"ready":
			_on_ready(action["color"])
		"size_pick":
			# 格数档（2026-11-03）：房主单选 → 应用后广播 → 两端记同一档，然后进选盘阶段。
			# ★ 只有房主能发（`_validate_action()` 里拦）；这里是**唯一**写 `_sized_tier` 的地方。
			host._sized_tier = clampi(int(action.get("tier", 1)), 0, SIZE_TIERS.size() - 1)
			_clear_size_tier_overlay()
			_enter_board_pick()
		"board_pick":
			# 选盘（2026-11-03）：房主应用后广播，两端 `_board_pick` 同步；
			# 两边都齐了 ⇒ `_on_board_pick()` 里调 `_host_start_game()`（只有房主会走进去）。
			_on_board_pick(int(action.get("color", Stone.BLACK)), int(action.get("board", -1)))
		"start":
			# 抽中的盘随 start 一起下发：加入方的几何已经由 `init` 换好了，这里只记
			# 盘型/选盘结果 —— 谱头、启动日志、HUD 都要跟房主说同一件事。
			host._net_board_chosen = int(action.get("board", host._net_board_chosen))
			if host._net_board_chosen >= 0:
				GameConfig.board_type = host._net_board_chosen
			_begin_play()
	host._update_hud()
	host.queue_redraw()


func _apply_pass(passer: int = -1) -> void:
	var who_color: int = host.current_player if passer < 0 else passer
	# ★ 停一手也入悔棋栈：它同样把行棋权交给对方，同样"消耗一次机会"。
	#   只记落子不记停手 ⇒ 连着两次停手终局后点悔棋，会撤到"停过一手"的那个局面，
	#   而 passes 已经被终局收尾改过 ⇒ 回滚出来的 passes 与盘面对不上（症状：悔完又立刻终局）。
	var passes_before: int = host.passes
	host.passes += 1
	var who := "黑方" if who_color == Stone.BLACK else "白方"
	print("%s停一手（连续 %d 次）" % [who, host.passes])
	if not host._quiet_place:
		host._hist.append({
			"tile": -1,
			"color": who_color,
			"captured": [] as Array[int],
			"ko_before": host.ko_point,
			"passes_before": passes_before,
			"last_move_before": host._last_move,
			"pass_move": true,
		})
		# ★ 停一手**同样入谱**（tile = -1）：谱只记落子的话，按谱重放会在连停两手终局处
		#   少走两手 ⇒ 重放出来的局面根本到不了终局（差的是"谁停的、停了几次"这条信息）。
		#   ⚠ 同 `place_stone()`：守卫与 `_hist` 写在一起，负控刀 R5 盯的就是这一处。
		host._record_move(-1, who_color, 0, host.ko_point)
		# ★ 棋钟：停一手**同样算一手**（同样消耗时间、同样重置读秒）。
		#   不算的话，"钟快没了就停一手"会变成一条免费的续命漏洞（还在读秒里白赚 30 秒）。
		if host._clk != null:
			host._clk.on_move(who_color)
	host.queue_redraw()
	# ★ 残局：**停一手也算一手**（与棋钟 `on_move()` 同一口径 —— 不算的话"快没手了就停一手"
	#   会变成一条免费续命漏洞）。必须排在下面 `passes >= 2` 那条**之前**：那条会直接
	#   终局，晚一步这一手就不计入 ⇒ 残局永远差一手。
	#   ⚠️ 若 `_endgame_tick()` 已经因手数耗尽而结算，下面的 `_finish_game()`
	#   由它自己的 `if game_over: return` 挡住（不会结算两次）。
	if not host._quiet_place:
		host._endgame_tick()
	if host.passes >= 2:
		host._finish_game()
		return
	host.current_player = Stone.WHITE if host.current_player == Stone.BLACK else Stone.BLACK
	host._update_hud()
	# 轮到「人」来决定了 → 问一句要不要数子（自己点的停一手不会弹给自己）
	host._prompt_count_after_pass(who_color)


func undo_to_my_turn() -> int:
	if host._hist.is_empty():
		return 0
	# ★ `game_over` **不清栈**，而是允许悔棋把它收回 —— 终局后悔棋是真实需求
	#   （数子完觉得算错了，退回去接着下）。判据 `--undotest` ⑧ 盯着这条。
	#   `_ai_gen` 代次仍要递增：终局时 AI 的协程可能正在收尾，同族坑见下。
	# ★ 我（发起方）认定的颜色：联机是本机执色，其余是当前行棋方。
	#   LOCAL 的"我"= current_player，所以先记下来再改（下面会把 current_player 翻回去）。
	var me: int = host._net_color if host.game_mode == ONLINE else host.current_player
	var undone: int = 0
	# 第一步：撤销**对方**那手（若栈顶不是我落的，说明我还没走过 → 那就只能退到开局）。
	#   之后反复弹栈，直到「栈空」或「栈顶是我的手」为止 —— 那才是"我上一次落子"。
	while not host._hist.is_empty():
		var e: Dictionary = host._hist[host._hist.size() - 1]
		if int(e["color"]) == me:
			break
		_pop_history_entry(e)
		undone += 1
		if undone > 2:
			# 理论上不可能（我与对方交替落子），但**必须有这个刹车**：
			# 万一栈被某种路径污染成连续 3 手对方，`while` 会一路退到开局而无从察觉。
			# 宁可真源出错时立刻停下（后续判据会红），也不要静默把整局撤光。
			push_error("[悔棋] 栈中连续 %d 手都是对方所下，已中止回滚（历史可能异常）" % undone)
			break
	if host._hist.is_empty():
		# 退到开局：行棋方必须回黑（开局永远黑先），不能停在"被撤那手之前的那个 current_player"
		#   —— 那些值是对方手的前驱语义，与开局无关。
		host.current_player = Stone.BLACK
		host.ko_point = -1
		host.passes = 0
		host._last_move = -1
	else:
		_pop_history_entry(host._hist[host._hist.size() - 1])
		undone += 1
	host._place_anims.clear()
	host._capture_anims.clear()
	host._clear_count_prompt()
	# ★★ 三处必须由悔棋**主动**做，没有别处会替它做：
	#   ① `_ai_gen += 1`：AI 正在思考时，它的协程醒来只查 `gen != _ai_gen`
	#     （`_start_ai_turn` 第 799 行）⇒ 不递增的话，**正在算的那手会被落在已撤销的盘面上**
	#     —— 即"悔完棋 AI 又落一子"，而且是落在一个根本不存在的局面里。
	#   ② `is_ai_thinking = false`：思考态的收尾原本只在 `_start_ai_turn` 自己的收尾里做，
	#     悔棋把它掐断 ⇒ 那个标记会一直挂着（输入闸全吞、`can_undo()` 恒假）。
	#   ③ 末尾重新 `_start_ai_turn()`：**没人会因为"盘面变了"自动触发 AI 回合**
	#     （`_start_ai_turn()` 的四个调用点全是"玩家刚下完子"）⇒ 漏了这行，
	#     悔完棋 AI 就永远不再走（用户看到的是"悔棋没反应"）。
	host._ai_gen += 1
	host.is_ai_thinking = false
	# 终局态也要收回：悔棋的语义是"退回到我上次能走的时候"，那时这局还没结束。
	#   不收回的话 `game_over` 仍为 true → HUD 继续显示结算、`can_undo()` 恒 false、
	#   `_validate_action` 也拒收联机动作，等于"悔了但这局还锁着"。
	if host.game_over:
		host.game_over = false
		host._clear_result_overlay()
		host._terr_mark.clear()      # 终局描边是按终局盘面 flood fill 出来的，退回后全部作废
	# ★ `_undo_used` **刻意不清**：联机 3 次/局是"每局"的额度，悔棋不重置额度
	#   （否则联机方可以无限悔 —— 判据 `--undotest` ⑦ 咬着这条）。
	host.queue_redraw()
	host._update_hud()
	if host.game_mode == VS_AI and host.current_player == host.AI_COLOR and not host.game_over:
		host._start_ai_turn()
	return undone


func _pop_history_entry(e: Dictionary) -> void:
	host._hist.pop_back()
	# ★ superko 历史同步：撤掉的这一手若产生过一个新局面，要从历史里摘掉 ——
	#   否则那个局面**永久留档**，以后真的下到它会被误判成"同形再现"（悔棋把未来的棋禁了）。
	#   ⚠️ 必须在**回滚盘面之前**取 hash（此时 `_superko_hash()` 反映的正是"被撤那手之后"的局面）。
	#   ⚠️ 必须跳过 pass：pass 不产生新局面，盘面未变 ⇒ 取到的 hash 是**上一手落子后**的，
	#     不跳过就会把那一手的历史误摘（症状：悔完再重下同一手被判同形再现）。
	#   同一局面不可能由两手产生（superko 本就禁止重复）⇒ 直接 erase 是安全的。
	if not bool(e.get("pass_move", false)) and not host._quiet_place:
		host._superko_hist.erase(host._superko_hash())
	# ★ 棋谱同步截断**在同一个原语里**（不是各调用方自己记得截）：
	#   漏截的后果不是"谱多一行"而是"按谱重放走到末手时盘面与实际终局不同"，且**静默**。
	host._record_trim()
	var mover: int = int(e["color"])
	var dead: Array = e["captured"]
	if not bool(e["pass_move"]):
		var t: int = int(e["tile"])
		if t >= 0 and t < host.board.size():
			host.board[t] = Stone.EMPTY
		var opp: int = Stone.WHITE if mover == Stone.BLACK else Stone.BLACK
		for vid in dead:
			host.board[vid] = opp      # ① 放回原位，颜色是被提方
		if dead.size() > 0:        # ② 提子计数同步减回
			if mover == Stone.BLACK:
				host.black_prisoners = maxi(0, host.black_prisoners - dead.size())
			else:
				host.white_prisoners = maxi(0, host.white_prisoners - dead.size())
	host.current_player = mover           # ③ 行棋权交回落子方（它才可能改走这一手）
	host.ko_point = int(e["ko_before"])
	host.passes = int(e["passes_before"])
	host._last_move = int(e["last_move_before"])


func undo_used(color: int) -> int:
	return int(host._undo_used.get(color, 0))


func can_undo() -> bool:
	if host.game_over or host._hist.is_empty():
		return false
	if host._undo_pending_from >= 0:
		return false        # 有请求在飞：锁住，防止连点发出第二个请求
	if host.game_mode == ONLINE:
		if not host._net_connected:
			return false
		if undo_used(host._net_color) >= UNDO_LIMIT_ONLINE:
			return false
	return true


func _validate_action(action: Dictionary, sender: int) -> bool:
	if not host._net_connected or host.game_over:
		return false
	if not action.has("type") or not action.has("color"):
		return false
	var color: int = action["color"]
	if sender != _peer_of_color(color):
		# 房主自己发给自己的动作（peer 1）也视为合法
		if not (_is_net_server() and sender == 1):
			return false
	# 准备（ready）不校验回合：任意一方在自己准备阶段点「准备」都合法
	# ★ 2026-11-03：选盘（board_pick）同理 —— 它发生在 ready 之后的 picking 阶段，
	#   那时 `current_player` 恒为黑（还没落子），按回合校验会把**白方**的选盘全部拒收
	#   ⇒ 白方点了没反应、房主永远等不到第二张（静默失效：日志只有一行"拒绝非法动作"）。
	#   格数档（size_pick）同样跳过回合校验，但**另有更强的限制**（见下一条）。
	if action["type"] != "ready" and action["type"] != "board_pick" \
			and action["type"] != "size_pick":
		if host.current_player != color:
			return false
	# ★★ 格数档**只许房主定**（用户 2026-11-03 裁决「房主单选、加入方跟随」）：
	#   加入方改包发上来一条 size_pick 也必须拒 —— 否则"两人各定一档"会让盘面大小对不上，
	#   而两端的盘面靠"同一套配方 + 同一个种子"保持一致，一跳档就是两张不同的盘。
	if action["type"] == "size_pick" and not (_is_net_server() and sender == 1):
		return false
	match action["type"]:
		"place":
			var t: int = action.get("tile", -1)
			if not host.board.has(t) or host.board[t] != Stone.EMPTY:
				return false
			if t == host.ko_point:
				return false
		"pass", "resign", "reset", "ready", "start", "board_pick", "size_pick":
			pass
		_:
			return false
	return true


func _peer_of_color(color: int) -> int:
	if host._is_host:
		return 1 if color == host._net_color else host._peer_white
	# 加入方：房主是 peer 1。本函数主要在房主侧被 `_validate_action()` 调用，
	# 这里按同一口径兜住（不假设"房主=黑"）。
	return host._peer_white if color == host._net_color else 1


func _on_undo_pressed() -> void:
	if host.game_mode == ONLINE:
		_online_undo_pressed()
		return
	# 人机 / 本地双人：直接悔，无次数上限（用户口径「AI 对战可以自由悔棋」）
	if not can_undo():
		print("现在不能悔棋（棋局已终、尚无落子、或联机请求在飞）")
		return
	var n: int = undo_to_my_turn()
	print("悔棋：撤销 %d 手 → 回到%s行棋" % [n, "黑" if host.current_player == Stone.BLACK else "白"])


func _online_undo_pressed() -> void:
	if not host._net_connected:
		print("未连接，无法请求悔棋")
		return
	if host._undo_pending_from >= 0:
		print("已发出悔棋请求，等对方回应")
		return
	if undo_used(host._net_color) >= UNDO_LIMIT_ONLINE:
		print("悔棋次数已用完（每局 %d 次）" % UNDO_LIMIT_ONLINE)
		return
	if host._hist.is_empty():
		print("还没有落子，无从悔起")
		return
	host._undo_pending_from = host._net_color
	host._undo_freeze = true          # 冻结本机落子/停手/认输（`_can_local_play` 读它）
	host._chan.send_message({"m": "undo_req", "color": host._net_color})
	_show_undo_overlay("等待对方同意", "已向对方发出悔棋请求", false)
	host._update_hud()


func _on_undo_req_received(from_color: int) -> void:
	host._undo_pending_from = from_color
	host._undo_freeze = true
	_show_undo_overlay("对方请求悔棋", "对方希望退回到自己上一手之前", true)
	host._update_hud()


func _on_undo_res_received(ok: bool, target_color: int) -> void:
	if ok:
		# 额度记在**请求方**名下（`target_color` 由请求方给出，两端记同一个键）。
		host._undo_used[target_color] = undo_used(target_color) + 1
		# ★★★ 两端都必须以 **target_color（请求方）** 为"我"来退，**不能**各用各的 `_net_color`。
		#   这是本轮实测抓到的真 bug：`undo_to_my_turn()` 在联机取 `me = _net_color`，
		#   而请求方是黑、被请求方是白 ⇒ 黑端撤「白那手 + 黑上上手」、白端撤「黑那手 + 白上上手」
		#   ⇒ **两端退回不同局面**（判据 `--undotest` ⑨ 实测 turn=1 vs turn=2）。
		#   症状很隐蔽：两边盘面看着都合法、都能继续下，但从此两边的棋**已经不是同一盘**了
		#   —— 属于"联机静默分叉"，是这类改动最危险的一类故障。
		#   ⇒ 语义定死：**悔棋的落点由请求方决定，两端执行同一个决策**。
		host.undo_to_my_turn_as(target_color)
		_clear_undo_overlay()
	else:
		_clear_undo_overlay()
		host._show_result_overlay("对方拒绝了悔棋", PackedStringArray())
	host._undo_pending_from = -1
	host._undo_freeze = false
	host._update_hud()


func _on_undo_decide(agree: bool) -> void:
	var asker: int = host._undo_pending_from
	if asker < 0:
		_clear_undo_overlay()
		return
	host._chan.send_message({"m": "undo_res", "ok": agree, "target_color": asker})
	if agree:
		# 被请求方自己也撤，**同样以请求方 `asker` 为"我"** —— 与上面 `_on_undo_res_received`
		#   同一个理由：两端必须执行同一个决策，各自用自己的执色会退到不同局面。
		host._undo_used[asker] = undo_used(asker) + 1
		host.undo_to_my_turn_as(asker)
	_clear_undo_overlay()
	host._undo_pending_from = -1
	host._undo_freeze = false
	host._update_hud()


func _show_undo_overlay(title: String, body: String, askable: bool) -> void:
	_clear_undo_overlay()
	host._undo_layer = GameConfig.new_themed_layer()
	host._undo_layer.name = "UndoOverlay"
	host._undo_layer.layer = 45
	host.add_child(host._undo_layer)
	var panel := PanelContainer.new()
	host._undo_layer.add_child(panel)
	GameConfig.style_dialog_panel(panel)
	host._center_popup(panel)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	panel.add_child(vb)
	var t := Label.new()
	t.text = title
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	t.add_theme_font_size_override("font_size", 22)
	t.add_theme_color_override("font_color", GameConfig.dialog_title_color())
	vb.add_child(t)
	var b := Label.new()
	b.text = body
	b.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.add_theme_font_size_override("font_size", 16)
	b.add_theme_color_override("font_color", GameConfig.dialog_text_color())
	vb.add_child(b)
	if askable:
		var hb := HBoxContainer.new()
		hb.name = "UndoDecide"
		hb.add_theme_constant_override("separation", 12)
		hb.alignment = BoxContainer.ALIGNMENT_CENTER
		vb.add_child(hb)
		var ok_btn := Button.new()
		ok_btn.name = "AgreeBtn"
		ok_btn.text = "同意悔棋"
		ok_btn.focus_mode = Control.FOCUS_NONE
		ok_btn.custom_minimum_size = Vector2(150, 46)
		GameConfig.style_dialog_button(ok_btn)
		ok_btn.pressed.connect(_on_undo_decide.bind(true))
		hb.add_child(ok_btn)
		var no_btn := Button.new()
		no_btn.name = "RefuseBtn"
		no_btn.text = "拒绝"
		no_btn.focus_mode = Control.FOCUS_NONE
		no_btn.custom_minimum_size = Vector2(120, 46)
		GameConfig.style_dialog_button(no_btn)
		no_btn.pressed.connect(_on_undo_decide.bind(false))
		hb.add_child(no_btn)


func _clear_undo_overlay() -> void:
	if host._undo_layer != null and is_instance_valid(host._undo_layer):
		host._undo_layer.queue_free()
	host._undo_layer = null


func _show_wait_overlay() -> void:
	if DisplayServer.get_name() == "headless":
		return      # 自检 / 无头运行不需要界面（也不给布局判据添噪声）
	if host._steamnet_active:
		return      # `--steamnet` 自环自检没有真实"等对手"这一段（peer 是强制的）
	_clear_wait_overlay()
	host._wait_layer = GameConfig.new_themed_layer()
	host._wait_layer.name = "WaitOverlay"
	host._wait_layer.layer = 46      # HUD(25) 之上、暂停面板(50) 之下
	host.add_child(host._wait_layer)
	# 全屏底 = **页面底色**（不透明）：棋盘在这屏上不可见，也就不存在"看着能点"。
	var dim := ColorRect.new()
	dim.name = "WaitDim"
	dim.color = GameConfig.page_surface()
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	host._wait_dim = dim
	host._wait_layer.add_child(dim)
	var panel := PanelContainer.new()
	panel.name = "WaitPanel"
	host._wait_panel = panel
	GameConfig.style_dialog_panel(panel)
	host._wait_layer.add_child(panel)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	panel.add_child(vb)
	var title := Label.new()
	title.name = "WaitTitle"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 24)
	title.add_theme_color_override("font_color", GameConfig.dialog_title_color())
	vb.add_child(title)
	host._wait_title = title
	var hint := Label.new()
	hint.name = "WaitHint"
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_font_size_override("font_size", 15)
	hint.add_theme_color_override("font_color", GameConfig.dialog_text_color())
	vb.add_child(hint)
	host._wait_hint = hint
	# 房间号一行：房主用它邀请；加入方整行隐藏（它没有自己的房可分享）
	var room_row := HBoxContainer.new()
	room_row.name = "WaitRoomRow"
	room_row.alignment = BoxContainer.ALIGNMENT_CENTER
	room_row.add_theme_constant_override("separation", 10)
	vb.add_child(room_row)
	host._wait_room_row = room_row
	var room := Label.new()
	room.name = "WaitRoom"
	room.add_theme_font_size_override("font_size", 17)
	room.add_theme_color_override("font_color", GameConfig.dialog_text_color())
	room_row.add_child(room)
	host._wait_room = room
	var copy := Button.new()
	copy.name = "WaitCopy"
	copy.text = "复制房间号"
	copy.focus_mode = Control.FOCUS_NONE
	copy.custom_minimum_size = Vector2(112, 40)
	copy.add_theme_font_size_override("font_size", 15)
	GameConfig.style_dialog_button(copy)
	copy.pressed.connect(_on_wait_copy_pressed)
	room_row.add_child(copy)
	host._wait_copy_btn = copy
	# 按钮行
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	hb.alignment = BoxContainer.ALIGNMENT_CENTER
	vb.add_child(hb)
	var inv := Button.new()
	inv.name = "WaitInvite"
	inv.text = "邀请好友"
	inv.focus_mode = Control.FOCUS_NONE
	inv.custom_minimum_size = Vector2(130, 42)
	inv.add_theme_font_size_override("font_size", 15)
	GameConfig.style_dialog_button(inv)
	inv.pressed.connect(_on_wait_invite_pressed)
	hb.add_child(inv)
	host._wait_invite_btn = inv
	var leave := Button.new()
	leave.name = "WaitLeave"
	leave.text = "返回菜单"
	leave.focus_mode = Control.FOCUS_NONE
	leave.custom_minimum_size = Vector2(130, 42)
	leave.add_theme_font_size_override("font_size", 15)
	GameConfig.style_dialog_button(leave)
	leave.pressed.connect(host._on_return_to_menu_pressed)
	hb.add_child(leave)
	# 临时提示（复制成功 / 邀请失败）—— 不占 HUD 行：那行被本屏盖住了
	var note := Label.new()
	note.name = "WaitNote"
	note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	note.add_theme_font_size_override("font_size", 14)
	note.add_theme_color_override("font_color", GameConfig.dialog_text_color())
	vb.add_child(note)
	host._wait_note = note
	if not host.get_viewport().size_changed.is_connected(_refit_wait_overlay):
		host.get_viewport().size_changed.connect(_refit_wait_overlay)
	_refresh_wait_overlay()
	_refit_wait_overlay()
	_deferred_refit_wait()   # 首帧布局未完成 ⇒ 下一帧按实际尺寸再居中一次



func _deferred_refit_wait() -> void:
	await host.get_tree().process_frame
	_refit_wait_overlay()



func _refresh_wait_overlay() -> void:
	if host._wait_layer == null or not is_instance_valid(host._wait_layer):
		return
	var code: String = GameConfig.invite_code if host._is_host else ""
	var linked: bool = host._chan != null and host._chan.is_live()
	if host._is_host:
		host._wait_title.text = "等待对手加入"
		if code == "":
			host._wait_hint.text = "正在申请 Steam 房间号…"
			host._wait_room.text = "房间号：申请中…"
		else:
			host._wait_hint.text = "请将房间号发送给好友，或点「邀请好友」。"
			host._wait_room.text = "房间号：%s" % code
	else:
		host._wait_title.text = "已连上房主" if linked else "正在连接房主"
		host._wait_hint.text = "等待房主开始对局…" if linked else "正在加入房间…"
	# 房间号行只对房主有意义（加入方没有自己的房可分享 ⇒ 整行隐藏，不显示一个空壳）
	if host._wait_room_row != null and is_instance_valid(host._wait_room_row):
		host._wait_room_row.visible = host._is_host
	if host._wait_copy_btn != null and is_instance_valid(host._wait_copy_btn):
		host._wait_copy_btn.disabled = code == ""
	if host._wait_invite_btn != null and is_instance_valid(host._wait_invite_btn):
		var show_inv: bool = host._is_host and code != ""
		host._wait_invite_btn.visible = show_inv
		if show_inv:
			# 可点性走 `SteamNet.invite_capability()`（与 HUD 上那颗同一个真源）
			var cap: Dictionary = SteamNet.invite_capability()
			var can: bool = bool(cap.get("ok", false))
			host._wait_invite_btn.disabled = not can
			host._wait_invite_btn.tooltip_text = str(cap.get("warn", "")) if can else str(cap.get("reason", ""))



func _on_wait_copy_pressed() -> void:
	var code: String = GameConfig.invite_code
	if code == "":
		return
	DisplayServer.clipboard_set(code)
	host._wait_note.text = "房间号已复制"
	print("[wait] 房间号已复制：", code)



func _on_wait_invite_pressed() -> void:
	var r: Dictionary = SteamNet.open_invite_dialog()
	if not bool(r.get("ok", false)):
		host._wait_note.text = "邀请失败：%s" % str(r.get("reason", "未知原因"))
		return
	var warn := str(r.get("warn", ""))
	host._wait_note.text = "已打开邀请窗口" + ("；" + warn if warn != "" else "")



func _refit_wait_overlay() -> void:
	if host._wait_layer == null or not is_instance_valid(host._wait_layer):
		return
	var vs: Vector2 = host.get_viewport_rect().size
	if host._wait_dim != null and is_instance_valid(host._wait_dim):
		host._wait_dim.position = Vector2.ZERO
		host._wait_dim.size = vs
	if host._wait_panel != null and is_instance_valid(host._wait_panel) and host._wait_panel.size.x > 0.0:
		host._wait_panel.position = (vs - host._wait_panel.size) * 0.5



func _clear_wait_overlay() -> void:
	if host.get_viewport().size_changed.is_connected(_refit_wait_overlay):
		host.get_viewport().size_changed.disconnect(_refit_wait_overlay)
	if host._wait_layer != null and is_instance_valid(host._wait_layer):
		host._wait_layer.queue_free()
	host._wait_layer = null
	host._wait_panel = null
	host._wait_dim = null
	host._wait_title = null
	host._wait_hint = null
	host._wait_room_row = null
	host._wait_room = null
	host._wait_invite_btn = null
	host._wait_copy_btn = null
	host._wait_note = null



func _on_peer_joined(peer_id: int) -> void:
	if _is_net_server() and host._peer_white < 0:
		host._peer_white = peer_id
		host._net_connected = true
		_send_init()
		host._update_hud()
		print("对方已加入（peer ", peer_id, "），已发送初始盘面")
		# 进入「双方准备」阶段：双方都点「准备」后才开始对局
		# （`--steamnet` 自检跳过准备，直接开始，以验证落子与初始盘面的跨端同步）
		# ★ 2026-09-30 §24 第 5 步：这里原有 `if _matchtest_active and _is_host:`（自建中继
		#   邀请自检：房主自动落子 0 → 打印 → 退出）随自检一并删除。
		#   同时删掉的还有**三个只被 ENet 用的生命周期回调** ——
		#     `_on_peer_left` / `_on_net_connected` / `_on_net_disconnected`，
		#   它们的唯一订阅点就是 `_start_network()` 里那四行 `NetworkManager.*.connect()`。
		#   ★ 删 `_on_net_disconnected()` **不会**丢掉"对端断开"的提示：Steam 掉线走的是
		#     `_on_relay_failed()`（`NetChannel.relay_failed` 契约）—— 别再把它加回来。
		if not host._steamnet_active:
			# ★ 2026-12-07：对手到齐 ⇒ 等待页退场（这是"能进选盘"的唯一入口）
			_clear_wait_overlay()
			host._net_phase = "ready"
			host._ready_set = {}
			_show_ready_overlay()


func _send_init() -> void:
	# ★ 第 5 步后通道是**唯一**路径，`if _chan != null:` 这个分支没有意义了。
	host._chan.send_message({"m": "init", "data": _init_payload()})



func _init_payload() -> Dictionary:
	return {
		# ★ 加入方的颜色 = 房主的**相反色**（2026-10-21 座位可选）。
		#   旧版写死 `Stone.WHITE`（房主恒黑那套）。现在房主可能执白，写死就会让双方同色 ——
		#   症状是"两人都能落同一个色"，而 `_validate_action` 只校验回合，不会拦住。
		"net_color": _opposite_stone(host._net_color),
		"vertices": host.vertices,
		"tiles": host.tiles,
		"tile_colors": host.tile_colors,
		"board": host.board,
		"current_player": host.current_player,
		"passes": host.passes,
		"komi": host.komi,
		"game_over": host.game_over,
		"rand_seed": host._rand_seed,     # 随机盘的种子：客户端存下来，之后 reset 才能跟房主同步换盘
		# 几何必须整套下发，不能只发顶点/瓷砖：
		# 邻接表（气路）与盘型标记（星位 / 立方体三面 / 网格）也是盘面的一部分。
		# 固定盘时两边各自生成的结果完全一致，漏发也不会出错；
		# 随机盘下两边开局各有各的种子，只发一半就会让客户端拿着自己那张盘的邻接
		# 去访问房主的 board（实测报 Invalid access to property or key '197'）。
		"adjacency": host.adjacency,
		"is_cube": host._is_cube,
		"cube_star": host._cube_star_tiles,
		"cube_hex_r": host._cube_hex_r,
		"is_kite": host._is_kite,
		"kite_r": host._kite_r_actual,
		"is_snow": host._is_snow,
		"snow_r": host._snow_r_actual,
		# ★ 2026-11-03：盘型 + 尺寸档也下发。几何本来就在载荷里（顶点/瓷砖/邻接），
		#   但 `GameConfig.board_type/board_size` 是**加入方谱头与启动日志的真源**
		#   （`_record_begin()` 读它）—— 不下发的话，加入方那本谱记的是"自己菜单选的那张盘"，
		#   而实际下的是房主的盘 ⇒ 复盘重放出一张别的盘（而且一直没报错）。
		#   选盘阶段（各选一张）之后这条更硬：加入方选的盘可能根本没被抽中。
		"board_type": GameConfig.board_type,
		"board_size": GameConfig.board_size,
	}


func _apply_snapshot(data: Dictionary) -> void:
	host.vertices = data["vertices"]
	host.tiles = data["tiles"]
	host.tile_colors = data["tile_colors"]
	host.board = data["board"]
	host.current_player = data["current_player"]
	host.passes = data["passes"]
	host.komi = data["komi"]
	host.game_over = data["game_over"]
	# 盘面是一整套：邻接表 + 盘型标记也要跟着换，否则客户端会拿着自己那张盘的拓扑
	# 去访问房主的 board（越键）。见 _send_init 里的说明。
	if data.has("adjacency"):
		host.adjacency = data["adjacency"]
	host._is_cube = bool(data.get("is_cube", host._is_cube))
	host._cube_hex_r = int(data.get("cube_hex_r", host._cube_hex_r))
	host._is_kite = bool(data.get("is_kite", host._is_kite))
	host._kite_r_actual = int(data.get("kite_r", host._kite_r_actual))
	host._is_snow = bool(data.get("is_snow", host._is_snow))
	host._snow_r_actual = int(data.get("snow_r", host._snow_r_actual))
	# 盘型 / 尺寸档：加入方的谱头与启动日志的真源（见 `_init_payload()` 里那一段）。
	# 载荷里没有它（旧版本房主）时保留本机值 —— 与 `hat_kind` 那条同一个退化口径。
	if data.has("board_type"):
		GameConfig.board_type = int(data["board_type"])
	if data.has("board_size"):
		GameConfig.board_size = int(data["board_size"])
	host._cube_star_tiles = _int_array(data.get("cube_star", null))
	host._rand_seed = int(data.get("rand_seed", host._rand_seed))
	# 房主已按视口缩放过顶点，但两边窗口尺寸未必相同 → 按本机视口重新适配一次。
	# 固定盘时这一步是幂等的（同样的盘、同样的算法），随机盘则能保证不因盘面大小差异画歪。
	host._adapt_to_screen()
	# 加入方开局时是按「自己那张盘」建的引擎，收到房主盘面后必须按新邻接重建，
	# 否则 AI 拿着旧拓扑搜索（随机盘下两张盘格数/编号都不一样）。
	if host.ai_engine:
		host.ai_engine.setup(host.adjacency, host.AI_COLOR)
		host.ai_engine.time_budget_ms = host.ai_time_ms
		host.ai_engine.threads = GameConfig.ai_threads
		host.ai_engine.root_width = GameConfig.ai_root_width
	# ★★ superko 的**指纹表是按盘建的**（`_superko_zob[i]`，i 取遍 0..`tiles.size()-1`），
	#   而快照换的是**整套**盘面（vertices/tiles/adjacency/board 一起换）—— 沿用加入方
	#   自己那张盘的旧表，`_superko_hash()` 会去取**新盘**才有的 tile_id ⇒ 越界/取空
	#   （是**报错**，不是"判定不准"）。故必须按新盘重建。
	#   重建顺带把"加入那一刻的既成局面"并入历史（`_superko_init()` 末尾那行把当前局面
	#   记档）—— 否则加入方下一手若恰好重复自己刚收到的局面，会被自己误拒。
	#   ⚠️ 已知遗留（2026-10-14 留档）：快照**不携带历史** ⇒ 加入方的 superko 判定弱于
	#   房主（它不知道"开局 → 加入"之间的那些局面）。superko 局面本身罕见，影响面小；
	#   要做到底需让快照带上历史指纹（或改为由房主裁定落子合法性）。本轮只做上面两步。
	host._superko_init()
	# ★ 2026-09-30 §24 第 5 步：这里原有 `if _net_init_tiles >= 0: _remember_board_size()`
	#   （给 `--nettest-*` 自检刷新"终局要看的那张盘"），随两个变量与自检一起删除。
	host._update_hud()
	host.queue_redraw()


func _int_array(v: Variant) -> Array[int]:
	var out: Array[int] = []
	if v == null:
		return out
	for x in v:
		out.append(int(x))
	return out


func _on_ready(color: int) -> void:
	host._ready_set[color] = true
	_update_ready_overlay()
	# ★★ 这里**不许**带 `_is_net_server()`：进入下一阶段是**两端都要做**的事
	#   （房主应用 ready + 广播，加入方回放同一条 apply ⇒ 两边 `_ready_set` 同时凑齐）。
	#   只在房主那侧进入的话，加入方会永远停在"准备"浮层上 —— 而且不报错
	#   （它只是"再也没往下走"，日志里连一行拒绝都没有）。
	# ★ 2026-11-03：双方准备齐后先进**格数档**（`sizing`），那一档只有房主能定（见 `_enter_size_tier`）。
	# ★ 2026-12-21：快速匹配在建房前就选好了格数（写进房间数据 ⇒ 两端 `GameConfig.online_size_tier` 同值）
	#   ⇒ 不再弹选档，直接进选盘。
	if host._ready_set.has(Stone.BLACK) and host._ready_set.has(Stone.WHITE):
		if GameConfig.online_size_tier >= 0:
			host._sized_tier = clampi(GameConfig.online_size_tier, 0, SIZE_TIERS.size() - 1)
			_clear_size_tier_overlay()
			_enter_board_pick()
		else:
			_enter_size_tier()


func _host_start_game() -> void:
	var pick: Dictionary = _draw_net_board()
	var chosen: int = int(pick["value"])
	var picker: int = int(pick["color"])
	host._net_board_chosen = chosen
	host._net_color = _net_color_after_pick(host._net_color, picker)
	_apply_net_board(chosen)
	_send_init()
	_begin_play()
	# `start` 带上抽中的盘：加入方只做记账（几何已经由上面那条 init 换好了），
	# 但**谱头 / HUD / 日志**要跟房主写同一个盘型，否则加入方那侧的"本局是什么盘"是假的。
	# ★ `color` 带的是**互换之后**的房主颜色（加入方不据此改色 —— 它的颜色来自 init）。
	host._chan.send_message({"m": "apply",
		"action": {"type": "start", "color": host._net_color, "board": chosen}})
	var who: String = "黑方" if picker == Stone.BLACK else "白方"
	print("[联机] 各选一张 → 抽中「%s」（%s选的）⇒ %s执白" % [
		MenuModel.board_label(chosen), who, who])


func _net_color_after_pick(cur: int, picker: int) -> int:
	return _opposite_stone(cur) if picker == Stone.BLACK else cur


func _draw_between(b: int, w: int) -> Dictionary:
	if b < 0:
		return {"value": w, "color": Stone.WHITE}
	if w < 0:
		return {"value": b, "color": Stone.BLACK}
	# 两张不同 ⇒ 抽一张；两张相同 ⇒ 抽"算谁的"。**同一条流程**（2026-11-09 用户口令）。
	var picker: int = Stone.BLACK if (randi() % 2) == 0 else Stone.WHITE
	return {"value": b if picker == Stone.BLACK else w, "color": picker}



func _draw_net_board() -> Dictionary:
	return _draw_between(int(host._board_pick.get(Stone.BLACK, -1)), int(host._board_pick.get(Stone.WHITE, -1)))


func _size_tier_label(tier: int) -> String:
	var t: int = clampi(tier, 0, SIZE_TIERS.size() - 1)
	return str(SIZE_TIERS[t]["label"]) + "档"


func _size_tier_size(tier: int) -> int:
	var t: int = clampi(tier, 0, SIZE_TIERS.size() - 1)
	return int(SIZE_TIERS[t]["size"])


func _size_tier_range(tier: int) -> Array:
	var t: int = clampi(tier, 0, SIZE_TIERS.size() - 1)
	return SIZE_TIERS[t]["range"]


func _apply_size_tier(tier: int) -> void:
	GameConfig.board_size = _size_tier_size(tier)
	host._apply_board_size(GameConfig.board_size)


func _apply_net_board(bid: int) -> void:
	GameConfig.board_type = bid
	# ★★ 2026-11-06：联机**一律固定形状**。
	#   为什么必须在这里显式清零：`board_random_shape` 是**本机菜单**的选择，两端各自不同 ——
	#   房主选了「彭罗斯随机」而加入方没选，就会一端生随机形状、一端生固定盘，
	#   而载荷里的顶点/邻接只在 `_send_init()` 时才覆盖 ⇒ 抽签那一刻两端**已经分叉**了。
	#   （联机的"随机"由各自选盘 + 抽签表达，不是形状随机；见 `_pick_items()`。）
	GameConfig.board_random_shape = false
	# 格数档（2026-11-03）：盘型先落，再按这一档写 `board_size` + 让 `_apply_board_size()`
	# 算出该盘该档的环数/层数/裁剪半径/目标格数（**阶梯只有那一份**）。
	_apply_size_tier(host._sized_tier)
	# ★★ 2026-11-06：**无条件**重抽机器种子（原来只在随机档抽）。
	#   理由：爱因斯坦三档现在全走**非随机**枚举（为了用 `hat_tiles` 精确指定格数），
	#   而它的"选片"是由 `_rand_seed` 驱动的 ⇒ 不抽种子的话，同一档每次开局都是**同一张盘**
	#   （"每局一张新盘"就没了）。其它盘型的固定档几何不吃种子 ⇒ 抽了也无副作用。
	host._rand_seed = host._fresh_seed()
	host.generate_board()
	host._adapt_to_screen()
	if host.ai_engine:
		host.ai_engine.setup(host.adjacency, host.AI_COLOR)
		host.ai_engine.time_budget_ms = host.ai_time_ms
		host.ai_engine.threads = GameConfig.ai_threads
		host.ai_engine.root_width = GameConfig.ai_root_width
	# ★ 这里**不需要**为"0 手谱"额外加守卫：`reset_game()` 一开头的
	#   `_record_close_if_unfinished() → _record_flush(true) → GameRecord.mark_interrupted()`
	#   自己就会对 0 手谱直接 return（"空谱不必入库"）。
	#   2026-11-03 我先在这里写过一条 `if moves.is_empty(): _record = {}` —— 阴性对照把它拆掉后
	#   判据**一条都没红**（棋谱目录条数不变）⇒ 那条守卫是**重复防线**（两道防线实际只有一道），
	#   判据也是恒真式。按本工程口径：拆掉，不留"看着更安全"的死代码。
	# 清盘面 + 重开谱（`reset_game()` 是"清盘面重下一局"的唯一入口，谱头随之读新的盘型/种子）
	host.reset_game(true)
	print("[联机] 本局棋盘已切到：%s｜%s（%d 格）｜种子 %d" % [
		MenuModel.board_label(bid), _size_tier_label(host._sized_tier), host.tiles.size(), host._rand_seed])


func _begin_play() -> void:
	host._net_phase = "playing"
	_clear_wait_overlay()      # 进对局这一屏绝不与等待页并存（等待页只在 waiting 档存在）
	_clear_ready_overlay()
	_clear_size_tier_overlay()
	_clear_board_pick_overlay()
	host._update_hud()
	host.queue_redraw()


func _on_ready_pressed() -> void:
	if host._net_phase != "ready":
		return
	_net_send_action({"type": "ready", "color": host._net_color})


func _show_ready_overlay() -> void:
	_clear_ready_overlay()
	host._ready_layer = GameConfig.new_themed_layer()
	host._ready_layer.name = "ReadyOverlay"
	host._ready_layer.layer = 40
	host.add_child(host._ready_layer)
	var panel := PanelContainer.new()
	host._ready_layer.add_child(panel)
	GameConfig.style_dialog_panel(panel)
	host._center_popup(panel)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	panel.add_child(vb)
	var title := Label.new()
	title.text = "双方准备后开始"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 22)
	title.add_theme_color_override("font_color", GameConfig.dialog_title_color())
	vb.add_child(title)
	var hint := Label.new()
	hint.name = "ReadyHint"
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_font_size_override("font_size", 15)
	hint.add_theme_color_override("font_color", GameConfig.dialog_text_color())
	vb.add_child(hint)
	host._ready_hint = hint
	var ready_btn := Button.new()
	ready_btn.name = "ReadyBtn"
	ready_btn.text = "准备"
	ready_btn.focus_mode = Control.FOCUS_NONE
	ready_btn.custom_minimum_size = Vector2(220, 48)
	# ★ "已准备"那一档要**禁用**（`_update_ready_overlay()` 会写 `disabled = true`），
	#   所以这里必须用带 `disabled` 态的样式 —— 页面档 `style_theme_button()` 已经补过这一态，
	#   而下面 `_ready_btn` 那处修好之前，那个禁用态**根本走不到**（见那里的注）。
	GameConfig.style_dialog_button(ready_btn)
	ready_btn.pressed.connect(_on_ready_pressed)
	vb.add_child(ready_btn)
	host._ready_btn = ready_btn
	_update_ready_overlay()


func _update_ready_overlay() -> void:
	if host._ready_layer == null:
		return
	var btn: Button = host._ready_btn
	if btn == null or not is_instance_valid(btn):
		return
	var me_ready: bool = host._ready_set.get(host._net_color, false)
	if me_ready:
		btn.text = "已准备（等待对方）"
		btn.disabled = true
	else:
		btn.text = "准备"
		btn.disabled = false
	# ★ 2026-10-21：这一行要把「谁执哪一色」和「两边各自准备好没有」都说清楚。
	#   座位可选之后，"你执黑还是白"不再是恒定事实（房主可能执白），而准备阶段正是
	#   玩家唯一能确认这件事的时刻；只写「等待双方都点击准备」会让执白的人一直以为
	#   自己执黑（进局后 HUD 才纠正，已经落子了）。
	# ★ 2026-11-02：删掉第三行「双方都点「准备」后才开始对局」—— 上方那个按钮就叫
	#   「准备」、两色状态行已经把"谁好了 / 谁没好"列出来，再说一遍是纯啰嗦。
	# ★ 2026-11-03：但**下一阶段要做什么**必须说出来 —— 准备之后不再是直接开局，
	#   而是「各选一张棋盘」（见 `_enter_board_pick()`）。不写这一句，玩家点完准备会以为卡住了。
	# ★ 2026-11-09：这一行必须写明「颜色还会变」—— 新规则下抽中谁的盘谁执白，
	#   准备阶段显示的颜色只是**抽签前**的暂定值。不写这一句，被翻色的那一方进局后
	#   会以为 HUD 出错了（它明明记得自己是黑）。
	if host._ready_hint != null and is_instance_valid(host._ready_hint):
		var mine: String = "黑" if host._net_color == Stone.BLACK else "白"
		var theirs: String = "白" if host._net_color == Stone.BLACK else "黑"
		host._ready_hint.text = "你执%s，对方执%s\n抽中谁选的棋盘，谁执白\n黑方%s，白方%s\n准备后各选一张棋盘" % [
				mine, theirs,
				"已准备" if host._ready_set.has(Stone.BLACK) else "未准备",
				"已准备" if host._ready_set.has(Stone.WHITE) else "未准备"]


func _clear_ready_overlay() -> void:
	if host._ready_layer != null and is_instance_valid(host._ready_layer):
		host._ready_layer.queue_free()
	host._ready_layer = null
	# ★ 清空点也是写点（铁律 8）：成员跟着一起清 —— 留着指向已 `queue_free()` 的按钮，
	#   下一轮 `_update_ready_overlay()` 就会写到一个死节点上（`is_instance_valid` 兜住，
	#   但那是兜底、不是契约）。
	host._ready_btn = null
	host._ready_hint = null


func _enter_size_tier() -> void:
	if host._net_phase == "sizing":
		return
	host._net_phase = "sizing"
	host._sized_tier = -1            # -1 = 还没选（`_apply_size_tier()` 的默认值 1 只兜漏选路径）
	_show_size_tier_overlay()


func _on_size_tier_pressed(tier: int) -> void:
	if host._net_phase != "sizing":
		return
	if not _is_net_server():
		return
	_net_send_action({"type": "size_pick", "color": host._net_color,
		"tier": clampi(tier, 0, SIZE_TIERS.size() - 1)})


func _show_size_tier_overlay() -> void:
	_clear_ready_overlay()
	_clear_size_tier_overlay()
	host._size_layer = GameConfig.new_themed_layer()
	host._size_layer.name = "SizeTierOverlay"
	host._size_layer.layer = 40
	host.add_child(host._size_layer)
	var panel := PanelContainer.new()
	host._size_layer.add_child(panel)
	GameConfig.style_dialog_panel(panel)
	host._center_popup(panel)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	panel.add_child(vb)
	var title := Label.new()
	title.text = "先定本局格数"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 22)
	title.add_theme_color_override("font_color", GameConfig.dialog_title_color())
	vb.add_child(title)
	var hint := Label.new()
	hint.name = "SizeHint"
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_font_size_override("font_size", 15)
	hint.add_theme_color_override("font_color", GameConfig.dialog_text_color())
	vb.add_child(hint)
	host._size_hint = hint
	host._size_btns.clear()
	# 加入方：只有等待文字，**不画按钮**（画了又点不动 = "点了没反应"，本项目最忌讳那一家）
	if _is_net_server():
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 10)
		row.alignment = BoxContainer.ALIGNMENT_CENTER
		vb.add_child(row)
		for i in SIZE_TIERS.size():
			var b := Button.new()
			b.name = "SizeTier%d" % i
			b.set_meta("tier", i)
			b.focus_mode = Control.FOCUS_NONE
			b.custom_minimum_size = Vector2(132, 56)
			GameConfig.style_dialog_button(b)
			b.pressed.connect(_on_size_tier_pressed.bind(i))
			row.add_child(b)
			host._size_btns.append(b)
	var note := Label.new()
	note.text = "格数决定对局时长；同一档在不同盘型下格数不同（见各档范围）。"
	note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	note.add_theme_font_size_override("font_size", 14)
	note.add_theme_color_override("font_color", GameConfig.dialog_text_color())
	vb.add_child(note)
	_update_size_tier_overlay()


func _update_size_tier_overlay() -> void:
	if host._size_layer == null or not is_instance_valid(host._size_layer):
		return
	for i in host._size_btns.size():
		var b: Button = host._size_btns[i]
		if b == null or not is_instance_valid(b):
			continue
		var tier: int = int(b.get_meta("tier", i))
		b.text = "%s\n%s" % [str(SIZE_TIERS[tier]["label"]), str(SIZE_TIERS[tier]["hint"])]
	if host._size_hint != null and is_instance_valid(host._size_hint):
		host._size_hint.text = "由房主选定，双方使用同一档" if _is_net_server() \
			else "等待房主选择格数…"


func _clear_size_tier_overlay() -> void:
	if host._size_layer != null and is_instance_valid(host._size_layer):
		host._size_layer.queue_free()
	host._size_layer = null
	host._size_hint = null
	host._size_btns.clear()


func _enter_board_pick() -> void:
	if host._net_phase == "picking":
		return
	host._net_phase = "picking"
	host._board_pick = {}
	_open_pick_ui()


func _on_board_pick_pressed(bid: int) -> void:
	if host._net_phase != "picking":
		return
	_net_send_action({"type": "board_pick", "color": host._net_color, "board": bid})


func _on_board_pick(color: int, bid: int) -> void:
	if host._net_phase != "picking":
		return
	# 「随机」哨兵**只许房主消化**（见 `_normalize_net_action()`）。加入方在这里收到哨兵 =
	# 归一化那一步断了 ⇒ 直接丢弃：宁可少一张选盘，也不要两端各掷一次——
	# 那会让抽签结果不同，而对局从第一手就分叉，且一条错都不报。
	if bid == NET_PICK_RANDOM:
		return
	# 非法 id 静默丢弃（脏包 / 旧版本端）：宁可少一条选盘，也不许把一张不存在的盘交给生成器
	# （`generate_board()` 的 `_` 分支会把它当成彭罗斯 —— 那就成了"抽到第三张"）。
	# ★ 2026-11-06：这里判 `board_id_valid()` 就够 —— 别名「随机」盘型已删除
	#   （棋盘栏改成「盘型 × 随机形状」，随机由各自选盘 + 抽签表达）。id 无效仍静默丢弃。
	if not MenuModel.board_id_valid(bid):
		return
	host._board_pick[color] = bid
	host.queue_redraw()
	if _is_net_server() and host._board_pick.has(Stone.BLACK) and host._board_pick.has(Stone.WHITE):
		_host_start_game()


func _roll_board_pick() -> int:
	var ids: Array = MenuModel.board_ids()
	if ids.is_empty():
		return GameConfig.BOARD_PENROSE
	return int(ids[randi() % ids.size()])



func _normalize_net_action(action: Dictionary) -> Dictionary:
	if str(action.get("type", "")) != "board_pick":
		return action
	if int(action.get("board", -1)) != NET_PICK_RANDOM:
		return action
	var a: Dictionary = action.duplicate()
	a["board"] = _roll_board_pick()
	print("[联机] 「随机」已代抽：%s" % MenuModel.board_label(int(a["board"])))
	return a


func _open_pick_ui() -> void:
	_clear_ready_overlay()
	host._pick_open = true
	host._pick_hover = -1
	host._pick_time_left = PICK_SECONDS
	host._pick_scroll = 0.0
	host._pick_scroll_target = 0.0
	host._pick_draw_phase = 0
	host._pick_draw_t = 0.0
	host._pick_drawn.clear()
	host._pick_dragging = false
	# HUD 与左右抽屉都是 CanvasLayer（恒画在本 Node2D 之上）⇒ 不收起的话选盘画面上会浮着
	# 身份槽 / 聊天区 / 一排按钮。可见性**不在这里写**：它由 `_update_hud()` 按 `_pick_open`
	# 统一派生（唯一写点），这里只负责喊一声。
	host._update_hud()
	_pick_layout()
	# 轮盘一进来就停在"当前待选"那张上（座位0 预填了菜单里选的盘 ⇒ 它就在正中），
	# 不让玩家面对一个停在第一张的空轮盘。
	var fi: int = _pick_index_for_value(int(host._local_pick.get(host._local_pick_turn, -1)))
	if fi >= 0:
		host._pick_scroll = _pick_scroll_for_index(fi)
		host._pick_scroll_target = host._pick_scroll
		# ★ 改了滚动量必须**重排一遍**：`_pick_cards` 里的 rect 是上一次布局按旧滚动量算出来的，
		#   不重排的话第一帧的命中会按"旧位置"判 ⇒ 一进来点正中的卡点不中（静默）。
		_pick_layout()
	host.queue_redraw()


func _clear_board_pick_overlay() -> void:
	if not host._pick_open and host._pick_cards.is_empty():
		return
	host._pick_open = false
	host._pick_hover = -1
	host._pick_time_left = 0.0
	host._pick_cards.clear()
	host._pick_slots.clear()
	host._pick_strip = Rect2()
	host._pick_confirm = Rect2()
	host._pick_prev = Rect2()
	host._pick_next = Rect2()
	host._pick_scroll = 0.0
	host._pick_total = 0.0
	host._pick_scroll_target = 0.0
	host._pick_card_w = 0.0
	host._pick_card_gap = 0.0
	host._pick_name_h = 0.0
	host._pick_draw_phase = 0
	host._pick_draw_t = 0.0
	host._pick_drawn.clear()
	host._pick_dragging = false
	# ★ 盘要重排一次：选盘期间抽屉/HUD 是收起的（`board_area()` 因此按整页算），而盘通常是在
	#   **收界面之前**生成的（`_apply_local_board()` / `_apply_net_board()` 都排在前面）——
	#   不重排的话盘会按"没有抽屉"的宽度摆好，抽屉一回来就被压掉两条边。
	#   `_adapt_to_screen()` 幂等（同一个 bbox 缩放两次结果不变），所以多调一次只花一次重算。
	if not host.tiles.is_empty():
		host._adapt_to_screen()
	host._update_hud()
	host.queue_redraw()


func _tick_board_pick(delta: float) -> void:
	# 轮盘滑行**不受倒计时影响**：抽签开始后倒计时归零，但"滑到抽中的那张"还要继续走完。
	if host._pick_open:
		_tick_pick_glide(delta)
	if host._pick_draw_phase != 0:
		_tick_pick_draw(delta)
		return
	if not host._pick_open or host._pick_time_left <= 0.0:
		return
	host._pick_time_left = maxf(host._pick_time_left - delta, 0.0)
	host.queue_redraw()          # 秒数与进度环每帧都在动
	if host._pick_time_left <= 0.0:
		_pick_timeout()


func _tick_pick_glide(delta: float) -> void:
	if host._pick_dragging or is_equal_approx(host._pick_scroll, host._pick_scroll_target):
		return
	host._pick_scroll = lerpf(host._pick_scroll, host._pick_scroll_target, 1.0 - exp(-PICK_SNAP_SPEED * delta))
	if absf(host._pick_scroll - host._pick_scroll_target) < 0.4:
		host._pick_scroll = host._pick_scroll_target      # 收尾：不留一个永远差 0.3px 的残量
	host.queue_redraw()


func _tick_pick_draw(delta: float) -> void:
	if host._pick_freeze:
		return                  # 截图目检：定格在揭晓那一帧
	host._pick_draw_t += delta
	if host._pick_draw_phase == 1 and host._pick_draw_t >= PICK_FLIP_SECONDS:
		host._pick_draw_phase = 2
		host._pick_draw_t = 0.0
		var fi: int = _pick_index_for_value(int(host._pick_drawn.get("value", -1)))
		if fi >= 0:
			host._pick_scroll_target = _pick_scroll_for_index(fi)
	elif host._pick_draw_phase == 2 and host._pick_draw_t >= PICK_RESULT_SECONDS:
		host._pick_draw_phase = 0
		host._pick_draw_t = 0.0
		host._local_apply_pick()
		return
	host.queue_redraw()


func _pick_timeout() -> void:
	if host.game_mode == ONLINE:
		if not _is_net_server():
			return
		for seat in [Stone.BLACK, Stone.WHITE]:
			if host._net_phase != "picking":
				return      # 上一条代抽已经把局面推进到 playing 了
			if host._board_pick.has(int(seat)):
				continue
			print("[联机] 选盘超时 ⇒ %s 由房主代抽一张" % _pick_seat_name(int(seat)))
			_net_send_action({"type": "board_pick", "color": int(seat), "board": NET_PICK_RANDOM})
		return
	# 人机：**没有"未选的座位"** —— 布局上是"一张盘（预填=上一局那张）+ 一个执色
	#   （默认黑）"，两样一进来就都有值 ⇒ 超时的语义只能是"就按现在显示的开局"。
	#   ★ **不许**在这里换成随机：用户口令「倒计时结束仍不选则默认随机」说的是"没选"，
	#     而人机这边预填的那张**就是**当前的选择；再掷一次骰子会让"我盯着看的那张盘"
	#     变成另一张（而且没有任何提示）。
	if host.game_mode == VS_AI:
		print("[本局] 选盘超时 ⇒ 人机按当前显示的那张落地：%s ｜ 你执%s" % [
			host._local_opt_label(int(host._local_pick.get(Stone.BLACK, -1))),
			"黑" if host._ai_pick_color == Stone.BLACK else "白"])
		host._local_finish_pick()
		return
	# 本地：先补**当前轮次**那张（预填的那份不算「选过了」—— 玩家一下都没点）
	host._local_pick[host._local_pick_turn] = host._roll_local_pick()
	for seat in [Stone.BLACK, Stone.WHITE]:
		if not host._local_pick.has(int(seat)):
			host._local_pick[int(seat)] = host._roll_local_pick()
	print("[本局] 选盘超时 ⇒ 未选的座位随机落地，抽签开局")
	host._local_pick_maybe_finish()


func _setup_shot_pick_draw(phase: int) -> void:
	if not host._pick_open:
		return
	host.game_mode = LOCAL
	host._local_pick[Stone.BLACK] = 0
	host._local_pick[Stone.WHITE] = 2
	host._pick_drawn = {"value": 2, "color": Stone.WHITE}
	host._pick_time_left = 0.0
	host._pick_freeze = true
	host._pick_draw_phase = clampi(phase, 1, 2)
	host._pick_draw_t = 0.0
	var fi: int = _pick_index_for_value(2)
	if fi >= 0:
		host._pick_scroll_target = _pick_scroll_for_index(fi)
		host._pick_scroll = host._pick_scroll_target
	_pick_layout()
	host.queue_redraw()


func _setup_shot_pick_focus(i: int) -> void:
	if not host._pick_open or host._pick_cards.is_empty():
		return
	host._pick_scroll_target = _pick_scroll_for_index(clampi(i, 0, host._pick_cards.size() - 1))
	host._pick_scroll = host._pick_scroll_target
	_pick_layout()
	host.queue_redraw()


func _setup_shot_pick_color(which: int) -> void:
	if not host._pick_open:
		return
	host.game_mode = VS_AI
	_set_ai_pick_color(Stone.BLACK if which == 0 else Stone.WHITE)
	_pick_layout()
	host.queue_redraw()


func _shot_color_arg() -> int:
	for a in host._argv():
		if a.begins_with("--shotcolor="):
			return int(a.split("=")[1])
	return -1


func _shot_focus_arg() -> int:
	for a in host._argv():
		if a.begins_with("--shotfocus="):
			return int(a.split("=")[1])
	return -1



func _shot_pick_phase() -> int:
	for a in host._argv():
		if a == "--shotdraw":
			return 2
		if a.begins_with("--shotdraw="):
			return int(a.split("=")[1])
	return -1


func _pick_items() -> Array:
	var out: Array = []
	if host.game_mode == ONLINE:
		for k in MenuModel.board_ids():
			var bid: int = int(k)
			out.append({"kind": "board", "board": bid, "random": false,
				"value": bid, "label": MenuModel.board_label(bid)})
	else:
		for i in MenuModel.board_options().size():
			var o: Dictionary = MenuModel.board_option_at(i)
			out.append({"kind": "board", "board": int(o["board"]), "random": bool(o["random"]),
				"value": i, "label": MenuModel.board_option_label(int(o["board"]), bool(o["random"]))})
	out.append({"kind": "random", "board": NET_PICK_RANDOM, "random": false,
		"value": NET_PICK_RANDOM, "label": "随机"})
	return out


func _pick_area() -> Rect2:
	var vs: Vector2 = host.get_viewport_rect().size
	var m: float = GameConfig.board_margin() + (host.board_panel_pad if host.board_panel_enabled else 0.0)
	return Rect2(m, m, maxf(vs.x - 2.0 * m, 1.0), maxf(vs.y - 2.0 * m, 1.0))



func _pick_layout() -> void:
	var items: Array = _pick_items()
	var area: Rect2 = _pick_area()
	var n: int = items.size()
	var gap: float = 18.0
	var head_h: float = 104.0                        # 标题 + 两行说明（倒计时环在这一带的右端）
	var foot_h: float = 16.0 if host.game_mode == ONLINE else 78.0
	var body_h: float = maxf(area.size.y - head_h - foot_h, 120.0)
	# ---- 中上部：两个座位槽（座位0 左 / 座位1 右）----
	var slot_h: float = clampf(body_h * 0.34, 96.0, 300.0)
	var slot_gap: float = 18.0
	var slot_w: float = maxf((area.size.x - slot_gap) * 0.5, 80.0)
	var sy: float = area.position.y + head_h
	host._pick_slots = [
		Rect2(area.position.x, sy, slot_w, slot_h),
		Rect2(area.position.x + slot_w + slot_gap, sy, slot_w, slot_h),
	]
	# ---- 中下部：可横向滚动的棋盘栏 ----
	# ★ 栏高由**卡片**定，不是"吃掉剩下的全部高度"：后者在竖屏上会把卡片孤立在一块
	#   八百像素的空地中间（实测），上下两片空白比卡片还大。先定卡高，再让栏包住它。
	var lower_y: float = sy + slot_h + gap
	var lower_h: float = maxf(area.position.y + area.size.y - foot_h - lower_y, 90.0)
	# 卡片 = **一个圆形棋盘 + 下面一行字**（不再有卡片底板），所以宽度就是棋盘的直径。
	# 大小仍按页宽定标，但被栏高夹的时候要把"正中放大"的余量与名字带一起算进去，
	# 否则放大后的棋盘会顶出栏外、被 clip 削掉一条边。
	var name_h: float = 26.0
	var avail: float = maxf(lower_h - 14.0, 90.0) / (1.0 + PICK_FOCUS_SCALE) - name_h
	var cw: float = minf(clampf(area.size.x / 2.8, 100.0, 300.0), maxf(avail, 72.0))
	var ch: float = cw + name_h
	var strip_h: float = ch * (1.0 + PICK_FOCUS_SCALE) + 14.0
	var strip_y: float = lower_y + maxf((lower_h - strip_h) * 0.5, 0.0)
	host._pick_strip = Rect2(area.position.x, strip_y, area.size.x, strip_h)
	# 循环轮盘几何：一圈 = n 张卡 + **n 个**间距（首尾之间也要留缝 —— 它是圈，不是排）。
	# ★ "两端各留半张卡"那一套（旧 `_pick_side_pad`）在这里是**多余**的：圈上任何一张
	#   都能滚到正中，不存在"第一张停不到中间"的问题。
	host._pick_card_w = cw
	host._pick_card_gap = gap
	host._pick_name_h = name_h
	host._pick_cards_y = strip_y + (strip_h - ch) * 0.5
	host._pick_total = (cw + gap) * float(maxi(n, 1))
	# 位置没有上下限 ⇒ 每帧把"当前"和"目标"一起减掉整数圈：差值不变，
	# 滑行方向不会被归一打断，数值也不会无限长大。
	if host._pick_total > 1.0:
		var k: float = floorf(host._pick_scroll / host._pick_total) * host._pick_total
		host._pick_scroll -= k
		host._pick_scroll_target -= k
	host._pick_cards.clear()
	host._pick_cards.append_array(items)
	# ---- 轮盘左右两颗切换按钮（贴在栏的两端，竖直居中）----
	var ab: float = clampf(ch * 0.30, 40.0, 56.0)
	var ay: float = host._pick_strip.get_center().y - ab * 0.5
	host._pick_prev = Rect2(area.position.x + 4.0, ay, ab, ab)
	host._pick_next = Rect2(area.end.x - ab - 4.0, ay, ab, ab)
	# ---- 底部：提交（联机没有这一颗 —— 选完就是选完）----
	if host.game_mode == ONLINE:
		host._pick_confirm = Rect2()
	else:
		var bw: float = minf(260.0, area.size.x * 0.44)
		host._pick_confirm = Rect2(Vector2(area.position.x + (area.size.x - bw) * 0.5,
			area.position.y + area.size.y - foot_h + 16.0), Vector2(bw, 46.0))



func _pick_card_at(p: Vector2) -> int:
	if not host._pick_strip.has_point(p):
		return -1
	var best: int = -1
	var best_d: float = INF
	for i in host._pick_cards.size():
		var rr: Rect2 = _pick_card_rect(i)
		if rr.size.x <= 0.0 or not rr.has_point(p):
			continue
		var d: float = absf(p.x - rr.get_center().x)
		if d < best_d:
			best_d = d
			best = i
	return best



func _pick_card_rect(i: int) -> Rect2:
	if i < 0 or i >= host._pick_cards.size() or host._pick_card_w <= 0.0:
		return Rect2()
	var k: float = _pick_card_scale(i)
	var base := Vector2(host._pick_card_w, host._pick_card_w + host._pick_name_h)
	var s: Vector2 = base * k
	var c := Vector2(_pick_card_center_x(i), host._pick_cards_y + base.y * 0.5)
	return Rect2(c - s * 0.5, s)



func _pick_card_center_x(i: int) -> float:
	var cx: float = host._pick_strip.get_center().x
	if host._pick_total <= 1.0 or host._pick_card_w <= 0.0:
		return cx
	var raw: float = float(i) * (host._pick_card_w + host._pick_card_gap) - host._pick_scroll
	var t: float = raw - floorf((raw + host._pick_total * 0.5) / host._pick_total) * host._pick_total
	return cx + t



func _pick_card_scale(i: int) -> float:
	if host._pick_card_w <= 0.0:
		return 1.0
	var d: float = absf(_pick_card_center_x(i) - host._pick_strip.get_center().x)
	var span: float = maxf(host._pick_card_w * 1.35, 1.0)
	return 1.0 + PICK_FOCUS_SCALE * clampf(1.0 - d / span, 0.0, 1.0)



func _pick_scroll_for_index(i: int) -> float:
	if host._pick_total <= 1.0 or host._pick_cards.is_empty():
		return host._pick_scroll
	var step: float = host._pick_card_w + host._pick_card_gap
	var want: float = float(posmod(i, host._pick_cards.size())) * step
	# 差值归一到 (-total/2, total/2]：正数=往后滚，负数=往前滚，绝对值 ≤ 半圈。
	var d: float = fposmod(want - host._pick_scroll + host._pick_total * 0.5, host._pick_total) - host._pick_total * 0.5
	return host._pick_scroll + d



func _pick_index_at_scroll(s: float) -> int:
	if host._pick_cards.is_empty():
		return -1
	var step: float = host._pick_card_w + host._pick_card_gap
	if step <= 0.0:
		return 0
	return posmod(int(round(s / step)), host._pick_cards.size())



func _pick_focus_index() -> int:
	if host._pick_cards.is_empty():
		return -1
	return _pick_index_at_scroll(host._pick_scroll_target)



func _pick_index_for_value(v: int) -> int:
	for i in host._pick_cards.size():
		if str(host._pick_cards[i]["kind"]) == "board" and int(host._pick_cards[i]["value"]) == v:
			return i
	return -1



func _pick_click(p: Vector2) -> void:
	if host._pick_draw_phase != 0:
		return                      # 抽签动画期间不接受选择（结果已经定了）
	if host._pick_confirm.has_area() and host._pick_confirm.has_point(p):
		host._on_local_pick_next()
		return
	# 人机：中上部两个槽是**执色卡**（左黑右白）—— 点一下就是"我要执这个色"。
	# ★ 命中读的是 `_pick_slots`（与绘制**同一份**几何），别另算一遍矩形。
	if host.game_mode == VS_AI:
		for si in host._pick_slots.size():
			if (host._pick_slots[si] as Rect2).has_point(p):
				_set_ai_pick_color(Stone.BLACK if si == 0 else Stone.WHITE)
				return
	if host._pick_prev.has_area() and host._pick_prev.has_point(p):
		_pick_step(-1)
		return
	if host._pick_next.has_area() and host._pick_next.has_point(p):
		_pick_step(1)
		return
	var i: int = _pick_card_at(p)
	if i < 0:
		return
	_pick_select_index(i)



func _pick_step(d: int) -> void:
	if host._pick_cards.is_empty() or host._pick_draw_phase != 0:
		return
	# 循环：第 1 张往回一格 = 最后一张（`posmod` 而不是 `clampi`，后者会把轮盘钉死两头）
	_pick_select_index(posmod(_pick_focus_index() + d, host._pick_cards.size()))



func _pick_select_index(i: int) -> void:
	if i < 0 or i >= host._pick_cards.size():
		return
	host._pick_scroll_target = _pick_scroll_for_index(i)
	_pick_commit_index(i)



func _pick_commit_index(i: int) -> void:
	if i < 0 or i >= host._pick_cards.size():
		return
	var c: Dictionary = host._pick_cards[i]
	if str(c["kind"]) == "random":
		# 「随机」：联机 = 让房主代抽（哨兵）；本地 = 当场替这一轮掷一个选项。
		if host.game_mode == ONLINE:
			_on_board_pick_pressed(NET_PICK_RANDOM)
		else:
			host._on_local_pick_pressed(host._roll_local_pick())
		return
	if host.game_mode == ONLINE:
		_on_board_pick_pressed(int(c["board"]))
	else:
		host._on_local_pick_pressed(int(c["value"]))



func _pick_snap() -> void:
	if host._pick_cards.is_empty() or host._pick_draw_phase != 0:
		return
	var i: int = _pick_index_at_scroll(host._pick_scroll)
	host._pick_scroll_target = _pick_scroll_for_index(i)
	if host.game_mode != ONLINE:
		_pick_commit_index(i)



func _pick_motion(p: Vector2) -> void:
	var i: int = -1 if host._pick_dragging else _pick_card_at(p)
	if i != host._pick_hover:
		host._pick_hover = i
		host.queue_redraw()



func _pick_scroll_by(dx: float) -> void:
	if host._pick_cards.is_empty():
		return
	# 循环轮盘没有"到头"：位置不加限，`_pick_layout()` 每帧把整圈减掉（数值不会长大）。
	host._pick_scroll += dx
	host._pick_scroll_target = host._pick_scroll
	host.queue_redraw()



func _pick_thumb_path(bid: int) -> String:
	match bid:
		GameConfig.BOARD_CUBE: return "res://game/art/thumb/cube.png"
		GameConfig.BOARD_KITE: return "res://game/art/thumb/kite.png"
		GameConfig.BOARD_SNOWFLAKE: return "res://game/art/thumb/snow.png"
		GameConfig.BOARD_HEPTA: return "res://game/art/thumb/hepta.png"
		GameConfig.BOARD_NONA: return "res://game/art/thumb/nona.png"
		_: return "res://game/art/thumb/penrose.png"



func _pick_thumb_tex(bid: int) -> Texture2D:
	if host._pick_thumb_cache.has(bid):
		return host._pick_thumb_cache[bid]
	var path: String = _pick_thumb_path(bid)
	if not ResourceLoader.exists(path):
		push_warning("[pick] 缩略图缺失：%s（棋盘缩略图由 --thumbout= 预生成，见 art/thumb/）" % path)
		host._pick_thumb_cache[bid] = null
		return null
	var tex: Texture2D = load(path)
	host._pick_thumb_cache[bid] = tex
	return tex



func _draw_pick_thumb_placeholder(r: Rect2, ink: Color) -> void:
	var col := Color(ink.r, ink.g, ink.b, 0.16)
	var side: float = minf(r.size.x, r.size.y)
	host.draw_arc(r.get_center(), side * 0.34, 0.0, TAU, 32, col, 2.0, true)
	host.draw_circle(r.get_center(), 3.0, col)



func _draw_pick_slot(i: int, ink: Color, accent: Color, page: Color) -> void:
	if i < 0 or i >= host._pick_slots.size():
		return
	# ★ 人机：这两块不是"谁选了哪张盘"，而是**执黑 / 执白**（见 `_draw_pick_color_slot()`）。
	if host.game_mode == VS_AI:
		_draw_pick_color_slot(i, ink, accent, page)
		return
	var r: Rect2 = host._pick_slots[i]
	var seat: int = Stone.BLACK if i == 0 else Stone.WHITE
	var turn_seat: int = host._net_color if host.game_mode == ONLINE else host._local_pick_turn
	var active: bool = (seat == turn_seat) and host.game_mode != ONLINE
	var bid: int = -1
	var opt: int = -1
	var picked: bool = false
	if host.game_mode == ONLINE:
		if host._board_pick.has(seat):
			bid = int(host._board_pick[seat])
			picked = MenuModel.board_id_valid(bid)
	else:
		if host._local_pick.has(seat):
			opt = int(host._local_pick[seat])
			picked = opt >= 0
			if picked:
				bid = int(MenuModel.board_option_at(opt)["board"])
	var base: Color = page.lerp(GameConfig.board_color, 0.08)
	var bg: Color = base.lightened(0.10) if page.get_luminance() < 0.35 else base.darkened(0.05)
	var border: Color = accent if active else Color(ink.r, ink.g, ink.b, 0.12)
	var bw: int = 2 if active else 1
	var ink_on: Color = ink
	# ---- 抽签动画：阶段1 两个槽轮流亮（"在两人所选之间切换"）；阶段2 定格成结果 ----
	if host._pick_draw_phase == 1:
		var lit: int = Stone.BLACK if int(host._pick_draw_t / PICK_FLIP_STEP) % 2 == 0 else Stone.WHITE
		if seat == lit:
			# 亮的那一侧：描边加粗 + 底色掺一点 accent。只改描边太细，放在两个大槽上读不出来。
			bg = bg.lerp(accent, 0.16)
			border = accent
			bw = 3
		else:
			border = Color(ink.r, ink.g, ink.b, 0.10)
			bw = 1
	elif host._pick_draw_phase == 2:
		# ★ 结果用**棋子颜色**当底色：黑方那张就是黑底白字，白方那张是白底黑字。
		#   这是"谁执黑谁执白"最不容易看错的说法 —— 颜色本身就是答案，不用再读一行字。
		var final_col: int = _pick_final_color(seat)
		if final_col != 0:
			bg = GameConfig.stone_color_black if final_col == Stone.BLACK \
				else GameConfig.stone_color_white
			ink_on = GameConfig.readable_ink_on(bg)
			border = accent if seat == int(host._pick_drawn.get("color", 0)) else ink_on
			bw = 3 if seat == int(host._pick_drawn.get("color", 0)) else 1
	host.draw_style_box(_pick_box(bg, border, bw, 14), r)
	var pad: float = clampf(r.size.y * 0.13, 8.0, 18.0)
	var th: float = maxf(r.size.y - pad * 2.0, 24.0)
	var tr := Rect2(r.position + Vector2(pad, pad), Vector2(th, th))
	if picked and bid >= 0:
		var tex: Texture2D = _pick_thumb_tex(bid)
		if tex != null:
			host.draw_texture_rect(tex, tr, false)
		else:
			_draw_pick_thumb_placeholder(tr, ink)
	else:
		_draw_pick_thumb_placeholder(tr, ink)
	var f: Font = _pick_font(false)
	var tx: float = tr.end.x + pad
	var tw: float = maxf(r.end.x - tx - pad, 20.0)
	var fs_head: int = clampi(int(r.size.y * 0.15), 13, 19)
	var fs_body: int = clampi(fs_head + 3, 15, 23)
	var head: String = _pick_seat_name(seat)
	var body: String = "未选"
	if picked:
		body = MenuModel.board_label(bid) if host.game_mode == ONLINE else host._local_opt_label(opt)
	host.draw_string(f, Vector2(tx, r.position.y + r.size.y * 0.44),
		host._ellipsize(f, head, tw, fs_head), HORIZONTAL_ALIGNMENT_LEFT, tw, fs_head,
		accent if (active and host._pick_draw_phase != 2) else Color(ink_on.r, ink_on.g, ink_on.b, 0.80))
	host.draw_string(f, Vector2(tx, r.position.y + r.size.y * 0.76),
		host._ellipsize(f, body, tw, fs_body), HORIZONTAL_ALIGNMENT_LEFT, tw, fs_body,
		ink_on if picked else Color(ink_on.r, ink_on.g, ink_on.b, 0.45))


func _pick_color_slot_bg(col: int, mine: bool, page: Color) -> Color:
	if mine:
		return GameConfig.stone_color_black if col == Stone.BLACK \
			else GameConfig.stone_color_white
	return page


func _draw_pick_color_slot(i: int, ink: Color, accent: Color, page: Color) -> void:
	var r: Rect2 = host._pick_slots[i]
	var col: int = Stone.BLACK if i == 0 else Stone.WHITE
	var mine: bool = (host._ai_pick_color == col)
	var bg: Color = _pick_color_slot_bg(col, mine, page)
	var ink_on: Color = GameConfig.readable_ink_on(bg)
	host.draw_style_box(_pick_box(bg, accent if mine else Color(ink.r, ink.g, ink.b, 0.18),
		3 if mine else 1, 14), r)
	var f: Font = _pick_font(false)
	var fs_head: int = clampi(int(r.size.y * 0.26), 17, 34)
	var fs_body: int = clampi(int(r.size.y * 0.13), 12, 18)
	var head: String = "执黑" if col == Stone.BLACK else "执白"
	# 「谁 + 先手」：黑先手是规则本身（不是这一局的随机结果），所以它跟着**颜色**走。
	var who: String = "你" if mine else host._local_seat_name(Stone.WHITE)
	var body: String = who + (" · 先手" if col == Stone.BLACK else "")
	var c: Vector2 = r.get_center()
	var hw: float = f.get_string_size(head, HORIZONTAL_ALIGNMENT_LEFT, -1, fs_head).x
	host.draw_string(f, Vector2(c.x - hw * 0.5, c.y + float(fs_head) * 0.18), head,
		HORIZONTAL_ALIGNMENT_LEFT, -1, fs_head, ink_on)
	var bw: float = f.get_string_size(body, HORIZONTAL_ALIGNMENT_LEFT, -1, fs_body).x
	host.draw_string(f, Vector2(c.x - bw * 0.5, c.y + r.size.y * 0.26), body,
		HORIZONTAL_ALIGNMENT_LEFT, -1, fs_body,
		Color(ink_on.r, ink_on.g, ink_on.b, PICK_SLOT_BODY_ALPHA))


func _pick_seat_name(seat: int) -> String:
	if host.game_mode == ONLINE:
		return "你" if seat == host._net_color else "对方"
	return host._local_seat_name(seat)


func _pick_confirm_label() -> String:
	if host.game_mode == VS_AI:
		return "开始对局"
	if host.game_mode == LOCAL and host._local_pick_turn == Stone.BLACK:
		return "交给对手"
	return "选定此盘"


func _pick_card_seats(c: Dictionary) -> Array:
	var out: Array = []
	if str(c["kind"]) != "board":
		return out
	if host.game_mode == VS_AI:
		return out
	if host.game_mode == ONLINE:
		var bid: int = int(c["board"])
		for seat in [Stone.BLACK, Stone.WHITE]:
			if int(host._board_pick.get(int(seat), -99)) == bid:
				out.append(int(seat))
	else:
		var opt: int = int(c["value"])
		for seat in [Stone.BLACK, Stone.WHITE]:
			if int(host._local_pick.get(int(seat), -99)) == opt:
				out.append(int(seat))
	return out


func _pick_title_text() -> String:
	if host.game_mode == VS_AI:
		return "选择棋盘与执色"
	return "各选一张棋盘" if host.game_mode == ONLINE else "选一张棋盘"


func _pick_sub_text() -> String:
	if host._pick_draw_phase == 1:
		return "抽签中…"
	if host._pick_draw_phase == 2:
		var picker: int = int(host._pick_drawn.get("color", 0))
		return "抽中%s的棋盘，%s执白" % [_pick_seat_name(picker), _pick_seat_name(picker)]
	if host.game_mode == VS_AI:
		return "选择一张棋盘；上方两块用于选择执黑或执白"
	if host.game_mode == ONLINE:
		return "双方各选一张；格数 %s" % _size_tier_label(host._sized_tier)
	return "轮到%s，滚动选择一张" % host._local_seat_name(host._local_pick_turn)


func _pick_final_color(seat: int) -> int:
	if host.game_mode == VS_AI:
		return host._ai_pick_color if seat == Stone.BLACK else _opposite_stone(host._ai_pick_color)
	if host.game_mode == LOCAL:
		# ★★ 2026-11-24：练习侧不再抽签 ⇒ 没有"抽中谁的盘"这个提名人可读。
		#   座位0（本机先手方）**恒执黑**，座位1 执白 —— 与 `reset_game()` 把
		#   `current_player` 归到黑是同一个口径（否则本地局开局轮到白，而白先手是错的）。
		return Stone.BLACK if seat == Stone.BLACK else Stone.WHITE
	# 联机：抽中谁选的盘，谁执白（`_pick_drawn["color"]` = 提名人）。
	var picker: int = int(host._pick_drawn.get("color", 0))
	if picker != Stone.BLACK and picker != Stone.WHITE:
		return 0
	var seat0: int = _net_color_after_pick(Stone.BLACK, picker)
	return seat0 if seat == Stone.BLACK else _opposite_stone(seat0)


func _set_ai_pick_color(col: int) -> void:
	if col != Stone.BLACK and col != Stone.WHITE:
		return
	if host._ai_pick_color == col:
		return
	host._ai_pick_color = col
	host.queue_redraw()


func _pick_rule_text() -> String:
	if host.game_mode == ONLINE and host._pick_time_left <= 0.0 and not _is_net_server():
		return "等待房主代抽…"
	if host.game_mode == VS_AI:
		# 人机不抽签（执色由玩家定）⇒ 这里**不许**再写"抽中谁的盘谁执白"，
		#   那句话在人机里既不成立、也会让人以为自己的执色还会被翻一次。
		return "双方同盘；%d 秒内未定则按当前这张开局" % int(PICK_SECONDS)
	return "抽中谁的棋盘，谁执白；%d 秒内未选则随机" % int(PICK_SECONDS)


func _pick_font(display: bool) -> Font:
	var f: Font = UITheme.display_font() if display else UITheme.body_font()
	return f if f != null else ThemeDB.fallback_font


func _pick_box(bg: Color, border: Color, bw: int, radius: int) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(bw)
	sb.set_corner_radius_all(radius)
	sb.anti_aliasing = true
	return sb


func _pick_center_text(txt: String, r: Rect2, col: Color, fs: int) -> void:
	var f: Font = _pick_font(false)
	var sz: Vector2 = f.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs)
	host.draw_string(f, Vector2(r.position.x + (r.size.x - sz.x) * 0.5,
		r.position.y + (r.size.y + sz.y * 0.66) * 0.5), txt,
		HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col)


func _pick_center_text_outlined(txt: String, r: Rect2, col: Color, halo: Color, fs: int,
		px: int) -> void:
	var f: Font = _pick_font(false)
	var sz: Vector2 = f.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs)
	var at := Vector2(r.position.x + (r.size.x - sz.x) * 0.5,
		r.position.y + (r.size.y + sz.y * 0.66) * 0.5)
	host.draw_string_outline(f, at, txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, px, halo)
	host.draw_string(f, at, txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col)



func _draw_pick_clock(center: Vector2, accent: Color, ink: Color) -> void:
	var radius: float = 26.0
	var ratio: float = clampf(host._pick_time_left / PICK_SECONDS, 0.0, 1.0)
	host.draw_arc(center, radius, 0.0, TAU, 48, Color(ink.r, ink.g, ink.b, 0.10), 3.0, true)
	if ratio > 0.001:
		host.draw_arc(center, radius, -PI * 0.5, -PI * 0.5 + TAU * ratio, 48, accent, 4.0, true)
	var sec: int = int(ceil(host._pick_time_left))
	var f: Font = _pick_font(false)
	var txt: String = str(sec)
	var sz: Vector2 = f.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 20)
	# ★ 最后 5 秒只换**明度极性**（用 ink），不换色相 —— 换色会破坏「全部走主题色」这条要求。
	var col: Color = accent if sec > 5 else ink
	host.draw_string(f, center + Vector2(-sz.x * 0.5, sz.y * 0.34), txt,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 20, col)


func _draw_board_pick() -> void:
	var vs: Vector2 = host.get_viewport_rect().size
	var page: Color = GameConfig.page_surface()
	host.draw_rect(Rect2(Vector2.ZERO, vs), page)
	_pick_layout()
	var area: Rect2 = _pick_area()
	var ink: Color = GameConfig.ink_color()
	var accent: Color = GameConfig.accent_color()
	var muted := Color(ink.r, ink.g, ink.b, 0.62)
	var faint := Color(ink.r, ink.g, ink.b, 0.42)
	var f_title: Font = _pick_font(true)
	var f_body: Font = _pick_font(false)
	var top: float = area.position.y
	# 文字宽度让出右侧倒计时环那一块（环半径 26 + 边距），否则长状态行会压到环上
	var text_w: float = maxf(area.size.x - 120.0, 120.0)
	host.draw_string(f_title, Vector2(area.position.x, top + 38.0), _pick_title_text(),
		HORIZONTAL_ALIGNMENT_LEFT, text_w, 30, accent)
	host.draw_string(f_body, Vector2(area.position.x, top + 70.0), _pick_sub_text(),
		HORIZONTAL_ALIGNMENT_LEFT, text_w, 16, muted)
	host.draw_string(f_body, Vector2(area.position.x, top + 96.0), _pick_rule_text(),
		HORIZONTAL_ALIGNMENT_LEFT, text_w, 15, faint)
	_draw_pick_clock(Vector2(area.end.x - 34.0, top + 44.0), accent, ink)
	# ---- 中上部：双方的选择 ----
	for i in host._pick_slots.size():
		_draw_pick_slot(i, ink, accent, page)
	# ---- 中下部：可滚动的棋盘栏（canvas clip 只在本段生效）----
	var ci: RID = host.get_canvas_item()
	# ★ 裁剪矩形**只夹横向**（高度给满一屏）：正中那张的柔光要能往上下溢出，
	#   否则光晕会在栏的上下沿被切出一条硬边 —— 那比没有光晕更难看。
	var clip_on: bool = not host._pick_cards.is_empty()
	if clip_on:
		RenderingServer.canvas_item_set_custom_rect(ci, true,
			Rect2(host._pick_strip.position.x, 0.0, host._pick_strip.size.x, vs.y))
		RenderingServer.canvas_item_set_clip(ci, true)
	for i in host._pick_cards.size():
		_draw_pick_card(i, ink, accent, page)
	if clip_on:
		RenderingServer.canvas_item_set_clip(ci, false)
		RenderingServer.canvas_item_set_custom_rect(ci, false)
	_draw_pick_arrows(ink, accent, page)
	# ---- 底部：提交（联机没有这一颗 —— 选完就是选完；抽签动画期间也不画）----
	if host._pick_confirm.has_area() and host._pick_draw_phase == 0:
		var pal: Dictionary = GameConfig.button_palette(page)
		var fill: Color = pal["fill_sel"]
		if host._pick_confirm.has_point(host.get_local_mouse_position()):
			fill = fill.lightened(0.08) if fill.get_luminance() < 0.6 else fill.darkened(0.06)
		host.draw_style_box(_pick_box(fill, pal["border_sel"], 1,
			maxi(int(host._pick_confirm.size.y * 0.5) - 2, 2)), host._pick_confirm)
		_pick_center_text(_pick_confirm_label(), host._pick_confirm, pal["ink_sel"], 19)



func _draw_pick_arrows(ink: Color, accent: Color, page: Color) -> void:
	if not host._pick_prev.has_area() or host._pick_cards.is_empty():
		return
	for pair in [[host._pick_prev, -1], [host._pick_next, 1]]:
		var r: Rect2 = pair[0]
		var dir: float = float(pair[1])
		var col: Color = accent
		var bg: Color = page
		bg.a = 0.94                                  # 半透：压在棋盘上也读得出是"一颗钮"
		var edge: Color = Color(col.r, col.g, col.b, 0.55)
		# ★ 圆角半径必须**严格小于半个边**：等于半个边时 `StyleBoxFlat` 的内缩环退化，
		#   三角化失败 —— headless 下刷一串 error、真窗口里偶发崩溃（本工程 `_tile_relief_bevel`
		#   同一个坑，2026-11-11 咬过一次）。所以再减 2（描边宽 + 1）。
		var rr: int = maxi(int(r.size.y * 0.5) - 2, 2)
		host.draw_style_box(_pick_box(bg, edge, 1, rr), r)
		var c: Vector2 = r.get_center()
		var s: float = r.size.y * 0.17
		host.draw_colored_polygon(PackedVector2Array([
			Vector2(c.x - dir * s * 0.85, c.y - s * 1.05),
			Vector2(c.x - dir * s * 0.85, c.y + s * 1.05),
			Vector2(c.x + dir * s, c.y)]), col)



func _draw_pick_card(i: int, ink: Color, accent: Color, page: Color) -> void:
	var c: Dictionary = host._pick_cards[i]
	# ★ 用**放大后**的矩形画（与命中同一份）：正中的那张因此看起来更大、字也更大。
	var r: Rect2 = _pick_card_rect(i)
	if r.size.x <= 1.0:
		return
	var hovered: bool = (i == host._pick_hover)
	var focus: bool = (i == _pick_focus_index())
	var seats: Array = _pick_card_seats(c)
	var my_seat: int = host._net_color if host.game_mode == ONLINE else host._local_pick_turn
	var picked: bool = seats.has(my_seat)
	# 抽签动画阶段1：**亮着的那一方选中的盘**跟着亮。不这么做的话来回闪的只是两个槽的边框，
	# 玩家看不出"在我俩挑的这两张之间抽"——而那正是这一步要公告的事。
	var lit_here: bool = false
	if host._pick_draw_phase == 1:
		var lit: int = Stone.BLACK if int(host._pick_draw_t / PICK_FLIP_STEP) % 2 == 0 else Stone.WHITE
		lit_here = seats.has(lit)
	# ---- 圆形棋盘本体（**没有卡片底板**：直接就是一块盘，靠光效立起来）----
	var disc := Rect2(r.position, Vector2(r.size.x, r.size.x))
	var dim: float = 1.0                       # 越靠外的盘压一点透明度，正中那张自然最亮
	if not focus:
		dim = 0.82
	var is_random: bool = str(c["kind"]) == "random"
	# ① 投影：贴着盘边的一圈接地阴影。
	#   ★ 用**边缘陡**的那张圆片纹理（`_pick_disc_tex`）而不是光斑那张：光斑那张全程衰减，
	#     铺到盘后面会在四周散出一大片灰雾（用户口令「中间那个的阴影效果有点大了」）。
	#     外扩只留 3%，往下探 4% —— 看着是"离纸面一毫米"，不是"悬着"。
	_pick_soft_disc(disc, Color(0.0, 0.0, 0.0, 0.20 if focus else 0.10), 0.03,
		disc.size.x * 0.04, true)
	# ② 只有**抽签交替亮**那一拍才给 accent 光晕（短暂的一闪）。
	#   ★ 平视状态（正中/悬停）**不给** accent 光晕 —— 浅色主题上 accent 是深棕，围一圈
	#     会在盘的四周压出一圈灰，读起来像"凹进去的坑"，而不是"这一张在正中"。
	#     "正中"改用**放大 + 不压暗 + 影子更深**三件事说（离观察者越近，影子越实在），
	#     这也正好兑现「选择的棋盘不需要再用圈圈出来」。用户口令：「阴影效果有点大了」
	#     「如果是随机显示也会很奇怪」—— 两句话指的都是这圈光。
	if lit_here:
		_pick_soft_disc(disc, Color(accent.r, accent.g, accent.b, 0.46), 0.09, 0.0)
	# ③ 本体
	if is_random:
		# 「随机」= 一枚**边界模糊的实心圆** + 一个问号。不画任何盘面图案
		# （画什么都会像一张假盘）。
		# ★ 颜色取 `ink`：浅主题下墨色近黑、深主题下近白 ⇒「深色背景就用相反的」自动成立，
		#   问号色由 `readable_ink_on()` 定，不写死黑白。
		var disc_col: Color = Color(ink.r, ink.g, ink.b, 0.94 * dim)
		host.draw_texture_rect(_pick_disc_tex(), disc, false, disc_col)
		_pick_center_text("?", disc, GameConfig.readable_ink_on(disc_col),
			maxi(int(disc.size.x * 0.56), 18))
	else:
		var tex: Texture2D = _pick_thumb_tex(int(c["board"]))
		if tex != null:
			host.draw_texture_rect(tex, disc, false, Color(1.0, 1.0, 1.0, dim))
		elif dim > 0.95:
			_draw_pick_thumb_placeholder(disc, ink)
		# ④ 「XX随机」（形状随机的那几个盘）：**只叠一个问号**，不加任何圆底（用户口令）。
		#   压在密铺图案上要读得出，靠的是**描边**而不是底衬：
		#   白字压浅盘糊、黑字压深盘糊 ⇒ 按**盘色**挑字色，再用反色勾一圈边。
		if bool(c["random"]):
			var q: float = disc.size.x * 0.52
			var qr := Rect2(disc.get_center() - Vector2(q, q) * 0.5, Vector2(q, q))
			var qmark: Color = GameConfig.readable_ink_on(GameConfig.board_color)
			var qhalo: Color = Color(0.0, 0.0, 0.0, 0.55) if qmark.get_luminance() > 0.5 \
				else Color(1.0, 1.0, 1.0, 0.85)
			_pick_center_text_outlined("?", qr, qmark, qhalo, maxi(int(q * 0.90), 16),
				maxi(int(q * 0.045), 2))
	# ---- 盘名（在盘的**下方**，居中）+「谁选了它」----
	var f: Font = _pick_font(false)
	var fs: int = clampi(int(r.size.x * 0.11), 12, 19)
	var badge_txt: String = ""
	if not seats.is_empty():
		var names: PackedStringArray = PackedStringArray()
		for s2 in seats:
			names.append(_pick_seat_name(int(s2)))
		badge_txt = "、".join(names)
	var badge_fs: int = maxi(fs - 4, 10)
	var name_y: float = r.end.y - 6.0
	var label: String = str(c["label"])
	var lw: float = f.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	var bw: float = 0.0
	if badge_txt != "":
		bw = f.get_string_size(badge_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, badge_fs).x + 8.0
	# 一行装不下就只留盘名 —— 名字比"谁选的"重要，挤在一起两样都读不清
	if lw + bw > r.size.x:
		bw = 0.0
	var total_w: float = lw + bw
	var tx: float = r.get_center().x - total_w * 0.5
	host.draw_string(f, Vector2(tx, name_y), label, HORIZONTAL_ALIGNMENT_LEFT, -1, fs,
		ink if focus or picked else Color(ink.r, ink.g, ink.b, 0.72))
	if bw > 0.0:
		host.draw_string(f, Vector2(tx + lw + 8.0, name_y), badge_txt, HORIZONTAL_ALIGNMENT_LEFT,
			-1, badge_fs, accent)



func _pick_soft_disc(r0: Rect2, col: Color, spread: float, dy: float,
		edge_steep: bool = false) -> void:
	var tex: Texture2D = _pick_disc_tex() if edge_steep else _pick_glow_tex()
	if tex == null or r0.size.x <= 2.0:
		return
	var d: float = r0.size.x * (1.0 + spread * 2.0)
	var box := Rect2(r0.get_center() - Vector2(d, d) * 0.5 + Vector2(0.0, dy), Vector2(d, d))
	host.draw_texture_rect(tex, box, false, col)



func _pick_glow_tex() -> Texture2D:
	if host._pick_glow_cache != null:
		return host._pick_glow_cache
	var g := Gradient.new()
	g.set_color(0, Color(1, 1, 1, 1.0))
	g.set_color(1, Color(1, 1, 1, 0.0))
	g.add_point(0.45, Color(1, 1, 1, 0.34))
	var t := GradientTexture2D.new()
	t.gradient = g
	t.fill = GradientTexture2D.FILL_RADIAL
	t.fill_from = Vector2(0.5, 0.5)
	t.fill_to = Vector2(0.5, 0.0)          # 半径 = 半个纹理 ⇒ 边缘正好散尽
	t.width = 96
	t.height = 96
	host._pick_glow_cache = t
	return t



func _pick_disc_tex() -> Texture2D:
	if host._pick_disc_cache != null:
		return host._pick_disc_cache
	var g := Gradient.new()
	g.set_color(0, Color(1, 1, 1, 1.0))
	g.set_color(1, Color(1, 1, 1, 0.0))          # ★ 先设两端再插点（`set_color` 按**下标**取，不是按偏移）
	g.add_point(0.86, Color(1, 1, 1, 1.0))        # ★ 过渡带宽 14%：再宽就不是"边界模糊"而是"一团雾"
	g.add_point(0.95, Color(1, 1, 1, 0.45))
	var t := GradientTexture2D.new()
	t.gradient = g
	t.fill = GradientTexture2D.FILL_RADIAL
	t.fill_from = Vector2(0.5, 0.5)
	t.fill_to = Vector2(0.5, 0.0)
	t.width = 96
	t.height = 96
	host._pick_disc_cache = t
	return t
