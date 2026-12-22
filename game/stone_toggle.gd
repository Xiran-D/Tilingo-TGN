class_name StoneToggle
extends CheckButton

## 棋子开关：凹槽轨道 + 滑动的黑白棋子。
## 继承 CheckButton 只为保住既有调用面（`button_pressed` / `toggled` / `is CheckButton` 判据），
## 外观全靠自绘；引擎图标与样式盒一律换成透明/空（否则会盖在自绘上）。
const TOGGLE_W: float = 68.0
const TOGGLE_H: float = 36.0
const KNOB_R: float = 12.0
const TRACK_H: float = 18.0
const MOVE_SEC: float = 0.16

var _knob_t: float = 0.0
static var _blank_tex: ImageTexture = null


func _init() -> void:
	flat = true
	focus_mode = Control.FOCUS_NONE
	text = ""
	custom_minimum_size = Vector2(TOGGLE_W, TOGGLE_H)
	size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_knob_t = 1.0 if button_pressed else 0.0
	toggled.connect(_on_toggled)
	draw.connect(_paint)
	mouse_entered.connect(queue_redraw)
	mouse_exited.connect(queue_redraw)


func _ready() -> void:
	refresh_theme()


func _on_toggled(_on: bool) -> void:
	set_process(true)
	queue_redraw()


func _process(delta: float) -> void:
	var target: float = 1.0 if button_pressed else 0.0
	_knob_t = move_toward(_knob_t, target, delta / MOVE_SEC)
	queue_redraw()
	if is_equal_approx(_knob_t, target):
		set_process(false)


func refresh_theme() -> void:
	if _blank_tex == null:
		var img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
		img.fill(Color(0, 0, 0, 0))
		_blank_tex = ImageTexture.create_from_image(img)
	for ic in ["checked", "unchecked", "checked_disabled", "unchecked_disabled",
			"checked_mirrored", "unchecked_mirrored",
			"checked_disabled_mirrored", "unchecked_disabled_mirrored"]:
		add_theme_icon_override(StringName(ic), _blank_tex)
	var empty := StyleBoxEmpty.new()
	for st in ["normal", "hover", "pressed", "disabled", "hover_pressed", "focus"]:
		add_theme_stylebox_override(StringName(st), empty)
	queue_redraw()


func _paint() -> void:
	var w: float = maxf(size.x, TOGGLE_W)
	var h: float = maxf(size.y, TOGGLE_H)
	var surf: Color = GameConfig.page_surface()
	var ink: Color = GameConfig.ink_color()
	var acc: Color = GameConfig.accent_color()
	var dis: bool = disabled
	var hover: bool = is_hovered() and not dis
	var t: float = clampf(_knob_t, 0.0, 1.0)
	var cy: float = h * 0.5
	var tx0: float = 2.0
	var tw: float = w - 4.0
	var ty: float = cy - TRACK_H * 0.5
	var light_surf: bool = surf.get_luminance() > 0.5

	# 凹槽：比页面略深一点的槽，打开时渗入主题强调色
	var base: Color = surf.lerp(Color(0, 0, 0) if light_surf else Color(1, 1, 1),
			0.14 if light_surf else 0.10)
	if dis:
		base = base.lerp(surf, 0.45)
	var fill: Color = base.lerp(acc, 0.36 * t)
	var border: Color = ink.lerp(acc, t)
	border.a = (0.26 + 0.42 * t) * (1.0 if hover else 0.85) * (0.45 if dis else 1.0)
	var track := StyleBoxFlat.new()
	track.bg_color = fill
	track.border_color = border
	track.set_border_width_all(1)
	track.set_corner_radius_all(int(TRACK_H * 0.5))
	track.anti_aliasing = true
	draw_style_box(track, Rect2(tx0, ty, tw, TRACK_H))
	# 槽口上沿的一线内阴影
	draw_line(Vector2(tx0 + TRACK_H * 0.5, ty + 1.5), Vector2(tx0 + tw - TRACK_H * 0.5, ty + 1.5),
			Color(0, 0, 0, 0.16 if light_surf else 0.22), 1.0, true)

	# 棋子手柄：关 = 黑子，开 = 白子
	var kx: float = lerpf(tx0 + KNOB_R + 5.0, tx0 + tw - KNOB_R - 5.0, t)
	var r: float = KNOB_R + (0.6 if hover else 0.0)
	# 椭圆投影
	draw_set_transform(Vector2(kx, cy + 3.0), 0.0, Vector2(1.0, 0.5))
	draw_circle(Vector2.ZERO, r * 1.04, Color(0, 0, 0, 0.30 if not dis else 0.16))
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
	var stone: Color = GameConfig.stone_color_black.lerp(GameConfig.stone_color_white, t)
	if dis:
		stone = stone.lerp(surf, 0.55)
	BoardPanel.round_stone(self, Vector2(kx, cy), stone, r)
	var rim: Color = ink.lerp(acc, t)
	rim.a = (0.38 if t < 0.5 else 0.62) * (1.0 if hover else 0.85) * (0.45 if dis else 1.0)
	draw_arc(Vector2(kx, cy), r + 0.8, 0.0, TAU, 40, rim, 1.4, true)
	# 打开的指示灯：轨道两端各一颗小亮点（inactive 端不画）
	var dot_a: float = maxf(t, 1.0 - t)
	var dot_x: float = tx0 + tw - 8.0 if t >= 0.5 else tx0 + 8.0
	var dot_col: Color = (acc if t >= 0.5 else ink)
	dot_col.a = 0.38 * dot_a * (0.4 if dis else 1.0)
	draw_circle(Vector2(dot_x, cy), 1.6, dot_col)
