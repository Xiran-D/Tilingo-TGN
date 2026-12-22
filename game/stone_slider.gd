class_name StoneSlider
extends HSlider

## 棋子滑条：凹槽轨道 + 主题强调色进度 + 白棋子手柄。
## 继承 HSlider 只为保住既有调用面（`value` / `value_changed` / `editable` / `is HSlider` 判据），
## 外观全靠自绘；引擎轨道/手柄图标与样式盒一律换成透明/空。
const KNOB_R: float = 12.0
const TRACK_H: float = 8.0
const PAD: float = 13.0

static var _blank_tex: ImageTexture = null
var _hover: bool = false


func _init() -> void:
	focus_mode = Control.FOCUS_NONE
	custom_minimum_size = Vector2(0.0, 40.0)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_SHRINK_CENTER
	value_changed.connect(_on_value_changed)
	draw.connect(_paint)
	resized.connect(queue_redraw)
	mouse_entered.connect(_on_hover.bind(true))
	mouse_exited.connect(_on_hover.bind(false))


func _on_hover(on: bool) -> void:
	if _hover == on:
		return
	_hover = on
	queue_redraw()


func _ready() -> void:
	refresh_theme()


func _on_value_changed(_v: float) -> void:
	queue_redraw()


func refresh_theme() -> void:
	if _blank_tex == null:
		var img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
		img.fill(Color(0, 0, 0, 0))
		_blank_tex = ImageTexture.create_from_image(img)
	for ic in ["grabber", "grabber_highlight", "grabber_disabled", "tick"]:
		add_theme_icon_override(StringName(ic), _blank_tex)
	var empty := StyleBoxEmpty.new()
	for st in ["slider", "grabber_area", "grabber_area_highlight"]:
		add_theme_stylebox_override(StringName(st), empty)
	queue_redraw()


func _paint() -> void:
	if max_value <= min_value:
		return
	var w: float = size.x
	var h: float = size.y
	if w <= PAD * 2.0 + 1.0:
		return
	var cy: float = h * 0.5
	var x0: float = PAD
	var x1: float = w - PAD
	var span: float = x1 - x0
	var span_v: float = max_value - min_value
	var t: float = clampf((value - min_value) / span_v, 0.0, 1.0)
	var kx: float = x0 + span * t
	var surf: Color = GameConfig.page_surface()
	var ink: Color = GameConfig.ink_color()
	var acc: Color = GameConfig.accent_color()
	var dis: bool = not editable
	var hover: bool = _hover and not dis
	var light_surf: bool = surf.get_luminance() > 0.5
	var rad: int = int(TRACK_H * 0.5)

	# 凹槽
	var groove: Color = surf.lerp(Color(0, 0, 0) if light_surf else Color(1, 1, 1),
			0.16 if light_surf else 0.10)
	if dis:
		groove = groove.lerp(surf, 0.45)
	var gsb := StyleBoxFlat.new()
	gsb.bg_color = groove
	gsb.set_corner_radius_all(rad)
	gsb.anti_aliasing = true
	draw_style_box(gsb, Rect2(x0, cy - TRACK_H * 0.5, span, TRACK_H))

	# 已填充段（主题强调色）
	var fill_w: float = maxf(kx - x0, 0.0)
	if fill_w > 0.5:
		var fcol: Color = acc if not dis else acc.lerp(surf, 0.55)
		var fsb := StyleBoxFlat.new()
		fsb.bg_color = fcol
		fsb.corner_radius_top_left = rad
		fsb.corner_radius_bottom_left = rad
		var rr: int = int(minf(float(rad), fill_w * 0.5))
		fsb.corner_radius_top_right = rr
		fsb.corner_radius_bottom_right = rr
		fsb.anti_aliasing = true
		draw_style_box(fsb, Rect2(x0, cy - TRACK_H * 0.5, fill_w, TRACK_H))

	# 离散档位的刻度点（滑条只有几档时给个落点感）
	if span_v <= 6.0 and step >= 0.999:
		var n: int = int(round(span_v / step))
		for i in range(1, n):
			var px: float = x0 + span * (float(i) * step / span_v)
			if absf(px - kx) > KNOB_R * 0.7:
				var dc: Color = ink
				dc.a = (0.35 if not dis else 0.18)
				draw_circle(Vector2(px, cy), 1.6, dc)

	# 棋子手柄：椭圆投影 + 白子 + 主题描边
	var r: float = KNOB_R + (0.6 if hover else 0.0)
	draw_set_transform(Vector2(kx, cy + 3.0), 0.0, Vector2(1.0, 0.5))
	draw_circle(Vector2.ZERO, r * 1.04, Color(0, 0, 0, 0.30 if not dis else 0.16))
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
	var stone: Color = GameConfig.stone_color_white
	if dis:
		stone = stone.lerp(surf, 0.55)
	BoardPanel.round_stone(self, Vector2(kx, cy), stone, r)
	var rim: Color = acc if not dis else ink
	rim.a = (0.85 if hover else 0.45) * (0.5 if dis else 1.0)
	draw_arc(Vector2(kx, cy), r + 0.8, 0.0, TAU, 40, rim, 1.5, true)
