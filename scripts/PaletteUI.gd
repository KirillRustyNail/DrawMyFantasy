class_name PaletteUI
extends Panel

# Глобальная панель «Цвета» для выбранного объекта.
# Закреплена в левом нижнем углу экрана в UI-слое (screen space) и НЕ следует
# за объектом по карте (в отличие от старой панели, которая была дочерним
# элементом объекта в мировых координатах и «ехала» вместе с ним).
# Если у объекта больше VISIBLE_ROWS цветов — список прокручивается.

const MARGIN := 8.0         # отступ панели от краёв экрана
const PANEL_WIDTH := 156.0  # ширина панели
const ROW_H := 22.0         # высота строки (свотч/пикер)
const ROW_SEP := 3.0        # расстояние между строками
const VISIBLE_ROWS := 5     # сколько строк видно без прокрутки
const PICKER_W := 230.0     # компактное окно пикера цвета (вместо почти полэкрана)
const PICKER_H := 210.0
const PANEL_MIN_H := PICKER_H + 30.0  # панель всегда «вмещает» окно пикера по высоте

var target: MapObject = null   # объект, чью палитру редактируем
var _dirty: bool = false
var _pending_old: Array = []   # цели ДО изменений текущей сессии панели

func _ready() -> void:
	# Панель добавлена напрямую в CanvasLayer «UI», поэтому якоря считаются от
	# видимого прямоугольника вьюпорта: нижний левый угол остаётся закреплённым
	# при любом размере окна, и UI не «плывёт».
	set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	offset_left = MARGIN
	offset_right = MARGIN + PANEL_WIDTH
	offset_bottom = -MARGIN

func show_for(obj: MapObject) -> void:
	if obj == null or not is_instance_valid(obj):
		close()
		return
	target = obj
	if target.palette_sources.is_empty():
		target.analyze_palette_from_texture()
	_pending_old = target.palette_targets.duplicate()
	_dirty = false
	_rebuild()
	visible = true

func toggle_for(obj: MapObject) -> void:
	if visible and target == obj:
		close()
	else:
		show_for(obj)

func close() -> void:
	# Незакоммиченные правки фиксируем одним действием при закрытии
	if target != null and is_instance_valid(target):
		_commit_if_dirty()
	target = null
	_dirty = false
	visible = false
	for child in get_children():
		child.queue_free()

# Обновить строки после undo/redo/сети (палитра объекта изменилась извне)
func refresh() -> void:
	if target == null or not is_instance_valid(target):
		return
	_pending_old = target.palette_targets.duplicate()
	_dirty = false
	_rebuild()

func _rebuild() -> void:
	if target == null:
		return
	for child in get_children():
		child.queue_free()
	var vbox = VBoxContainer.new()
	vbox.name = "PaletteRoot"
	vbox.set_anchors_preset(Control.PRESET_FULL_RECT)
	vbox.offset_left = 6
	vbox.offset_top = 6
	vbox.offset_right = -6
	vbox.offset_bottom = -6
	vbox.add_theme_constant_override("separation", 3)
	add_child(vbox)
	var title = Label.new()
	title.text = "Цвета:"
	title.add_theme_font_size_override("font_size", 11)
	title.mouse_filter = MOUSE_FILTER_IGNORE
	vbox.add_child(title)

	# Список в прокрутке: видно максимум VISIBLE_ROWS строк
	var scroll = ScrollContainer.new()
	scroll.name = "ColorScroll"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vbox.add_child(scroll)
	var rows = VBoxContainer.new()
	rows.name = "PaletteRows"
	rows.add_theme_constant_override("separation", ROW_SEP)
	rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(rows)

	var n: int = target.palette_sources.size()
	var list_h: float = 0.0
	if n == 0:
		var empty = Label.new()
		empty.text = "не найдены"
		empty.add_theme_font_size_override("font_size", 10)
		empty.add_theme_color_override("font_color", Color(0.6, 0.6, 0.6))
		empty.mouse_filter = MOUSE_FILTER_IGNORE
		rows.add_child(empty)
		list_h = 18.0
	else:
		for i in n:
			rows.add_child(_make_row(i))
		# Высота зоны прокрутки — ровно под VISIBLE_ROWS строк (+запас, чтобы
		# ровно 5 строк не показывали пустой скроллбар из-за округления)
		var shown: int = mini(n, VISIBLE_ROWS)
		list_h = shown * ROW_H + (shown - 1) * ROW_SEP + 4.0
	scroll.custom_minimum_size = Vector2(0, list_h)

	# Высота панели подстраивается: поля + заголовок + список (макс. 5 строк),
	# но не меньше PANEL_MIN_H — окно пикера открывается правее панели на одном
	# с ней уровне, поэтому панель должна вмещать его по высоте
	var panel_h: float = maxf(6.0 + 18.0 + 3.0 + list_h + 6.0, PANEL_MIN_H)
	_set_panel_height(panel_h)

# Панель растёт вверх от нижнего края (нижняя кромка зафиксирована)
func _set_panel_height(h: float) -> void:
	offset_top = -MARGIN - h
	size = Vector2(PANEL_WIDTH, h)

func _make_row(i: int) -> HBoxContainer:
	var row = HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	var sw = ColorRect.new()
	sw.color = target.palette_sources[i]
	sw.custom_minimum_size = Vector2(20, 20)
	sw.size = Vector2(20, 20)
	sw.mouse_filter = MOUSE_FILTER_IGNORE
	sw.tooltip_text = "Найденный цвет"
	row.add_child(sw)
	var arrow = Label.new()
	arrow.text = "→"
	arrow.add_theme_font_size_override("font_size", 12)
	arrow.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	arrow.mouse_filter = MOUSE_FILTER_IGNORE
	row.add_child(arrow)
	var picker = ColorPickerButton.new()
	picker.color = target.palette_targets[i]
	picker.custom_minimum_size = Vector2(88, 22)
	picker.add_theme_font_size_override("font_size", 11)
	picker.tooltip_text = "Заменить на этот цвет"
	row.add_child(picker)
	picker.color_changed.connect(func(col: Color) -> void: _on_target_change(i, col))
	picker.popup_closed.connect(func() -> void: _on_picker_closed())
	# Пока открыт пикер, список цветов палитры должен оставаться видимым
	picker.get_popup().about_to_popup.connect(_on_picker_popup_open.bind(picker))
	return row

# Пикер открывается компактным окном правее панели, чтобы не перекрывать
# палитру (по умолчанию окно пикера занимает чуть ли не полэкрана)
func _on_picker_popup_open(picker: ColorPickerButton) -> void:
	_tune_picker_popup.call_deferred(picker)

func _tune_picker_popup(picker: ColorPickerButton) -> void:
	if picker == null or not is_instance_valid(picker):
		return
	var popup: PopupPanel = picker.get_popup()
	var cp := popup.get_child(0) as ColorPicker
	if cp == null:
		return
	# Компактный вид: только RGB-режим, скрыты переключатели режимов, пресеты,
	# строка сэмплера и альфа-слайдер. SV-поле выбора цвета (по умолчанию
	# 256x256 из темы) уменьшаем — именно оно растягивало окно на полэкрана
	cp.color_mode = ColorPicker.ColorModeType.MODE_RGB
	cp.color_modes_visible = false
	cp.presets_visible = false
	cp.sampler_visible = false
	cp.edit_alpha = false
	cp.add_theme_constant_override("sv_width", 120)
	cp.add_theme_constant_override("sv_height", 80)
	cp.add_theme_constant_override("h_width", 20)
	var pad := 8.0
	cp.custom_minimum_size = Vector2(PICKER_W, PICKER_H)
	cp.size = Vector2(PICKER_W, PICKER_H)
	popup.size = Vector2(PICKER_W + pad, PICKER_H + pad)
	# Окно — ВСЕГДА правее панели палитры, по её верхней кромке (не выше неё):
	# не зависит от того, на какой строке нажали (кнопка внутри палитры)
	var pal_rect := get_global_rect()
	var vp := get_viewport_rect().size
	popup.position = Vector2(
		clampf(pal_rect.end.x + 8.0, 8.0, maxf(8.0, vp.x - popup.size.x - 8.0)),
		pal_rect.position.y)

func _on_target_change(i: int, col: Color) -> void:
	if target == null or i >= target.palette_targets.size():
		return
	target.palette_targets[i] = col
	_dirty = true
	# Мгновенно показываем результат на объекте, пока открыт пикер
	if target.texture_rect:
		var mat = target.texture_rect.material as ShaderMaterial
		if mat:
			mat.set_shader_parameter("to_colors", MapObject._colors_to_vec4_array(target.palette_targets))

func _on_picker_closed() -> void:
	_commit_if_dirty()

# Одно действие на сессию панели: все замены отправляются при закрытии (пикера/панели)
func _commit_if_dirty() -> void:
	if not _dirty or target == null or not is_instance_valid(target):
		_dirty = false
		return
	_dirty = false
	target.commit_palette(_pending_old, target.palette_targets.duplicate())
	_pending_old = target.palette_targets.duplicate()
