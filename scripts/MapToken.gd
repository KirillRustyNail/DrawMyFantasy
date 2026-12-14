class_name MapToken
extends Control

# Масштаб токена при создании: одна клетка сетки (128×128).
# Базовая текстура токена 64×64, клетка сетки 128 — поэтому масштаб 2.
const DEFAULT_TOKEN_SCALE := Vector2(2.0, 2.0)

var token_id: String = ""
var src_file: String = ""    # относительный путь в папке tokens (с категорией)

var texture_rect: TextureRect
var name_edit: LineEdit
var color_picker_btn: ColorPickerButton
var delete_btn: Button
var selection_border: ReferenceRect
var resize_handle: Control

# Кнопка-шестерёнка и панель характеристик (ХП / Врем / Щит)
var gear_btn: Button
var stats_panel: Control
var stats_hp_label: Label
var stats_temp_label: Label
var stats_shield_edit: LineEdit
var stats_panel_open: bool = false
var stats_hp: int = 0
var stats_temp: int = 0
var stats_shield: int = 0
var _updating_stats_ui: bool = false

# Режим "минимального UI" (клавиша H): скрываем всё, кроме имени токена
var ui_minimal: bool = false

var is_dragging: bool = false
var is_resizing: bool = false
var drag_offset: Vector2 = Vector2.ZERO
var touch_points: Dictionary = {}
var initial_pinch_distance: float = 0.0
var initial_scale_value: Vector2 = Vector2.ONE
var is_selected: bool = false

var initial_mouse_pos: Vector2 = Vector2.ZERO

# Стартовые значения жеста — для undo/redo трансформации
var _gesture_start_pos: Vector2 = Vector2.ZERO
var _gesture_start_scale: Vector2 = Vector2.ONE

# Цвет/имя: старое значение фиксируем в начале редактирования и отправляем
# одно действие при закрытии пикера / потере фокуса
var _has_pending_color: bool = false
var _pending_old_color: Color = Color.WHITE
var _has_pending_name: bool = false
var _pending_old_name: String = ""

func _ready() -> void:
	# Возвращаем STOP, чтобы мышь нормально определялась над токеном и курсор не пропадал
	mouse_filter = MOUSE_FILTER_STOP

func setup_token(texture: Texture2D) -> void:
	custom_minimum_size = Vector2(64, 96)
	size = custom_minimum_size
	
	selection_border = ReferenceRect.new()
	selection_border.set_anchors_preset(Control.PRESET_FULL_RECT)
	selection_border.border_color = Color.CYAN
	selection_border.border_width = 2.0
	selection_border.visible = false
	selection_border.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(selection_border)

	texture_rect = TextureRect.new()
	texture_rect.texture = texture
	texture_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	texture_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	texture_rect.custom_minimum_size = Vector2(64, 64)
	texture_rect.size = Vector2(64, 64)
	texture_rect.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(texture_rect)

	name_edit = LineEdit.new()
	name_edit.placeholder_text = "Имя..."
	name_edit.size = Vector2(80, 28)
	name_edit.position = Vector2(-8, 68)
	name_edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
	name_edit.text_changed.connect(_on_name_text_changed)
	name_edit.focus_entered.connect(_on_name_focus_entered)
	name_edit.focus_exited.connect(_flush_name_action)
	name_edit.text_submitted.connect(func(_t): _flush_name_action())
	add_child(name_edit)

	color_picker_btn = ColorPickerButton.new()
	color_picker_btn.size = Vector2(28, 28)
	color_picker_btn.position = Vector2(68, 0)
	color_picker_btn.visible = false
	color_picker_btn.pressed.connect(_on_color_picker_open)
	color_picker_btn.color_changed.connect(_on_color_picker_changed)
	color_picker_btn.popup_closed.connect(_on_color_picker_closed)
	add_child(color_picker_btn)

	delete_btn = Button.new()
	delete_btn.text = "❌"
	delete_btn.size = Vector2(32, 32)
	delete_btn.position = Vector2(64, 32)
	delete_btn.flat = true
	delete_btn.mouse_filter = MOUSE_FILTER_STOP
	delete_btn.visible = false
	delete_btn.pressed.connect(_on_delete_pressed)
	add_child(delete_btn)

	resize_handle = Control.new()
	resize_handle.size = Vector2(24, 24)
	resize_handle.position = Vector2(48, 48)
	resize_handle.mouse_filter = MOUSE_FILTER_STOP
	resize_handle.visible = false
	
	var handle_bg = ColorRect.new()
	handle_bg.color = Color.CYAN
	handle_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	handle_bg.mouse_filter = MOUSE_FILTER_IGNORE
	resize_handle.add_child(handle_bg)
	
	resize_handle.gui_input.connect(_on_resize_handle_input)
	add_child(resize_handle)

	# Кнопка-шестерёнка: открывает панель характеристик (левый верхний угол)
	gear_btn = Button.new()
	gear_btn.text = "⚙"
	gear_btn.size = Vector2(28, 28)
	gear_btn.position = Vector2(-10, -10)
	gear_btn.flat = true
	gear_btn.toggle_mode = true
	gear_btn.mouse_filter = MOUSE_FILTER_STOP
	gear_btn.visible = false
	gear_btn.pressed.connect(_on_gear_pressed)
	add_child(gear_btn)

	# Панель характеристик: ХП (красное поле), Врем. (синее поле), КД (в значке щита)
	stats_panel = Panel.new()
	stats_panel.position = Vector2(-18, 98)
	stats_panel.size = Vector2(100, 115)
	stats_panel.custom_minimum_size = Vector2(100, 100)
	stats_panel.mouse_filter = MOUSE_FILTER_STOP
	stats_panel.visible = false
	var panel_sb = StyleBoxFlat.new()
	panel_sb.bg_color = Color(0.318, 0.325, 0.365, 0.357)
	panel_sb.set_corner_radius_all(4)
	panel_sb.content_margin_left = 6.0
	panel_sb.content_margin_right = 6.0
	panel_sb.content_margin_top = 4.0
	panel_sb.content_margin_bottom = 4.0
	stats_panel.add_theme_stylebox_override("panel", panel_sb)
	var stats_vbox = VBoxContainer.new()
	stats_vbox.position = Vector2(6, 4)
	stats_vbox.size = Vector2(128, 94)
	stats_vbox.add_theme_constant_override("separation", 2)
	stats_panel.add_child(stats_vbox)

	# ХП (красное поле): "-" наносит урон, "+" лечит
	var hp_row = _make_stat_row(Color(1.0, 0.25, 0.25), true)
	stats_hp_label = hp_row[1] as Label
	hp_row[2].pressed.connect(func(): set_stat("hp", stats_hp - 1))
	hp_row[3].pressed.connect(func(): set_stat("hp", stats_hp + 1))
	stats_vbox.add_child(hp_row[0])

	# Врем. (синее поле) — как ХП
	var temp_row = _make_stat_row(Color(0.3, 0.6, 1.0), true)
	stats_temp_label = temp_row[1] as Label
	temp_row[2].pressed.connect(func(): set_stat("temp", stats_temp - 1))
	temp_row[3].pressed.connect(func(): set_stat("temp", stats_temp + 1))
	stats_vbox.add_child(temp_row[0])

	# КД: строка ввода внутри значка щита (без подписи)
	var shield_row = _make_shield_row()
	stats_shield_edit = shield_row[1] as LineEdit
	shield_row[1].text_changed.connect(func(t: String):
		if _updating_stats_ui:
			return
		set_stat("shield", clampi(t.to_int(), 0, 999))
	)
	stats_vbox.add_child(shield_row[0])
	# Ряд КД по центру панели характеристик
	shield_row[0].size_flags_horizontal = Control.SIZE_SHRINK_CENTER

	add_child(stats_panel)

# Ряд характеристики без подписи: [−][цветное поле значения][+].
# Возвращает [row, label_значения, кнопка_минус, кнопка_плюс].
# Поле значений и кнопки окрашиваются в цвет ряда (красный/синий).
func _make_stat_row(col: Color, with_buttons: bool) -> Array:
	var row = HBoxContainer.new()
	row.add_theme_constant_override("separation", 3)
	if not with_buttons:
		return [row, null, null, null]
	var minus = Button.new()
	minus.text = "-"
	minus.custom_minimum_size = Vector2(22, 22)
	minus.flat = true
	minus.add_theme_color_override("font_color", col)
	minus.add_theme_color_override("font_hover_color", col)
	minus.add_theme_color_override("font_pressed_color", col)
	minus.add_theme_color_override("font_focus_color", col)
	row.add_child(minus)
	var val = Label.new()
	val.text = "0"
	val.custom_minimum_size = Vector2(40, 24)
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	val.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	val.add_theme_color_override("font_color", Color.WHITE)
	# Цветное «поле»: заливка и рамка в цвет ряда
	var sb = StyleBoxFlat.new()
	sb.bg_color = Color(col.r, col.g, col.b, 0.8)
	sb.border_color = Color(col.r, col.g, col.b, 1.0)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	val.add_theme_stylebox_override("normal", sb)
	row.add_child(val)
	var plus = Button.new()
	plus.text = "+"
	plus.custom_minimum_size = Vector2(22, 22)
	plus.flat = true
	plus.add_theme_color_override("font_color", col)
	plus.add_theme_color_override("font_hover_color", col)
	plus.add_theme_color_override("font_pressed_color", col)
	plus.add_theme_color_override("font_focus_color", col)
	row.add_child(plus)
	return [row, val, minus, plus]

# Ряд КД: значок щита (SVG) размером примерно с текст, число по центру значка.
# Возвращает [контейнер, LineEdit].
func _make_shield_row() -> Array:
	var container = Control.new()
	container.custom_minimum_size = Vector2(48, 30)
	container.size = Vector2(48, 30)
	container.mouse_filter = MOUSE_FILTER_STOP
	container.tooltip_text = "КД (класс доспеха)"
	var tex = _load_shield_texture()
	if tex:
		var tex_rect = TextureRect.new()
		tex_rect.texture = tex
		# ВАЖНО: без EXPAND_IGNORE_SIZE TextureRect растягивается до нативного
		# размера текстуры (SVG = 207px) и игнорирует любой заданный size.
		tex_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tex_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		tex_rect.size = Vector2(45, 45)
		tex_rect.position = Vector2(-18, -5)
		tex_rect.mouse_filter = MOUSE_FILTER_IGNORE
		container.add_child(tex_rect)
	var edit = LineEdit.new()
	edit.text = "0"
	edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
	edit.max_length = 3
	edit.size = Vector2(38, 26)
	# Строка ввода и значок имеют одинаковый центр — цифры ложатся на середину щита
	edit.position = Vector2(-29, 3)
	edit.mouse_filter = MOUSE_FILTER_STOP
	var sb = StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0)
	sb.set_corner_radius_all(6)
	edit.add_theme_stylebox_override("normal", sb)
	container.add_child(edit)
	return [container, edit]

# Значок щита: импортированная текстура, в крайнем случае читаем сам SVG
func _load_shield_texture() -> Texture2D:
	var tex = load("res://icons/shield.svg")
	if tex is Texture2D:
		return tex
	if FileAccess.file_exists("res://icons/shield.svg"):
		var svg = FileAccess.get_file_as_bytes("res://icons/shield.svg")
		if not svg.is_empty():
			var img = Image.new()
			if img.load_svg_from_buffer(svg, 4.0) == OK:
				return ImageTexture.create_from_image(img)
	return null

# --- Характеристики ---

# Пользователь изменил значение (кнопки +/- или поле Щита):
# применяем и отправляем действие (undo/redo + синхронизация по сети)
func set_stat(stat: String, new_value: int) -> void:
	var old_h = stats_hp
	var old_t = stats_temp
	var old_s = stats_shield
	match stat:
		"hp": stats_hp = clampi(new_value, -9999, 9999)
		"temp": stats_temp = clampi(new_value, -9999, 9999)
		"shield": stats_shield = clampi(new_value, 0, 999)
	_refresh_stats_display()
	if old_h == stats_hp and old_t == stats_temp and old_s == stats_shield:
		return
	var canvas_node = get_parent() as DrawingCanvas
	if canvas_node == null:
		return
	var action = {
		"id": NetworkManager.new_action_id(),
		"type": "stats",
		"token_id": token_id,
		"old_hp": old_h, "old_temp": old_t, "old_shield": old_s,
		"new_hp": stats_hp, "new_temp": stats_temp, "new_shield": stats_shield,
	}
	canvas_node.apply_action(action)
	NetworkManager.send_action(action)

# Применение значений (локально или из действия по сети) — без отправки нового действия
func apply_stats(hp: int, temp: int, shield: int) -> void:
	stats_hp = hp
	stats_temp = temp
	stats_shield = shield
	_refresh_stats_display()

func get_stats() -> Dictionary:
	return {"hp": stats_hp, "temp": stats_temp, "shield": stats_shield}

func _refresh_stats_display() -> void:
	_updating_stats_ui = true
	if stats_hp_label:
		stats_hp_label.text = str(stats_hp)
	if stats_temp_label:
		stats_temp_label.text = str(stats_temp)
	if stats_shield_edit and stats_shield_edit.text != str(stats_shield):
		stats_shield_edit.text = str(stats_shield)
	_updating_stats_ui = false

func _on_gear_pressed() -> void:
	stats_panel_open = gear_btn.button_pressed
	_update_aux_visibility()

# Имя: только локальное изменение размера поля; отправка — по действию
func _on_name_text_changed(new_text: String) -> void:
	var font = name_edit.get_theme_font("font")
	var font_size = name_edit.get_theme_font_size("font_size")
	if not font: font = ThemeDB.fallback_font
	if font_size <= 0: font_size = 16
	
	var text_width = font.get_string_size(new_text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	name_edit.size.x = max(60, text_width + 30)
	name_edit.position.x = 32 - (name_edit.size.x / 2)

func _on_name_focus_entered() -> void:
	_pending_old_name = name_edit.text
	_has_pending_name = true

func _flush_name_action() -> void:
	if not _has_pending_name:
		return
	var old_n = _pending_old_name
	_has_pending_name = false
	var new_n = name_edit.text
	if old_n != new_n:
		var canvas_node = get_parent() as DrawingCanvas
		if canvas_node == null:
			return
		var action = {
			"id": NetworkManager.new_action_id(),
			"type": "name",
			"token_id": token_id,
			"old_name": old_n,
			"new_name": new_n,
		}
		canvas_node.apply_action(action)
		NetworkManager.send_action(action)

# Цвет: красим локально, отправляем одно действие при закрытии пикера
func _on_color_picker_open() -> void:
	_pending_old_color = color_picker_btn.color
	_has_pending_color = true

func _on_color_picker_changed(col: Color) -> void:
	if texture_rect:
		texture_rect.modulate = col

func _on_color_picker_closed() -> void:
	if not _has_pending_color:
		return
	var old_c = _pending_old_color
	_has_pending_color = false
	var new_c = color_picker_btn.color
	if old_c != new_c:
		var canvas_node = get_parent() as DrawingCanvas
		if canvas_node == null:
			return
		var action = {
			"id": NetworkManager.new_action_id(),
			"type": "color",
			"token_id": token_id,
			"old_color": old_c,
			"new_color": new_c,
		}
		canvas_node.apply_action(action)
		NetworkManager.send_action(action)

# --- Логика скрытия настроек при клике в пустоту ---
func _input(event: InputEvent) -> void:
	if not is_selected: return
	
	var is_click = (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT) \
				or (event is InputEventScreenTouch and event.pressed)
				
	if is_click:
		var global_pos = event.global_position if event is InputEventMouseButton else event.position
		# Токен лежит в мировых координатах, а event.position / global_position — экранные.
		# При сдвинутой или отзумленной камере они не совпадают — переводим в мировые,
		# иначе клик по кнопкам токена будет считаться кликом "в пустоту" (кнопки сбросятся).
		global_pos = get_canvas_transform().affine_inverse() * global_pos
		# Если клик был внутри этого токена или его элементов — ничего не делаем
		if _is_point_inside_control_tree(self, global_pos):
			return
		# Клик снаружи — снимаем выделение
		set_selected(false)

func _is_point_inside_control_tree(node: Control, global_pos: Vector2) -> bool:
	if node is Control and node.visible:
		if node.get_global_rect().has_point(global_pos):
			return true
	for child in node.get_children():
		if child is Control and _is_point_inside_control_tree(child, global_pos):
			return true
	return false

func deselect() -> void:
	set_selected(false)

# Обработка клика непосредственно по самому токену (выделение и перетаскивание)
func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		# ПКМ/средняя (пан камеры) и колесо над НЕвыделенным токеном (зум камеры)
		# токен не использует — пробрасываем дальше, иначе Control со STOP —
		# фильтром проглотил бы событие и камера не двигалась бы над токеном
		var pan_btn: bool = event.button_index == MOUSE_BUTTON_RIGHT or event.button_index == MOUSE_BUTTON_MIDDLE
		var wheel: bool = event.button_index == MOUSE_BUTTON_WHEEL_UP or event.button_index == MOUSE_BUTTON_WHEEL_DOWN
		if pan_btn or (wheel and not is_selected):
			_forward_to_unhandled(event)
			return
		if event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				_begin_transform_gesture()
				set_selected(true)
				is_dragging = true
				drag_offset = get_local_mouse_position()
				accept_event()
			else:
				if is_dragging:
					is_dragging = false
					_sync_transform()
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP and is_selected:
			_begin_transform_gesture()
			scale_token(1.1)
			_sync_transform()
			accept_event()
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN and is_selected:
			_begin_transform_gesture()
			scale_token(0.9)
			_sync_transform()
			accept_event()

	elif event is InputEventMouseMotion:
		# Движение мыши над токеном без активного жеста (например, пан камеры
		# зажатой ПКМ/средней) — тоже пробрасываем в _unhandled_input
		if not is_dragging and not is_resizing:
			_forward_to_unhandled(event)
			return
		if is_dragging and not is_resizing:
			global_position = get_global_mouse_position() - (drag_offset * scale)
			accept_event()

	elif event is InputEventScreenTouch:
		# Экранные координаты касания переводим в мировые (камера может быть сдвинута/зумирована)
		var touch_world = get_canvas_transform().affine_inverse() * event.position
		if event.pressed:
			_begin_transform_gesture()
			set_selected(true)
			touch_points[event.index] = touch_world
			if touch_points.size() == 1 and not is_resizing:
				is_dragging = true
				drag_offset = (touch_world - global_position) / scale
			elif touch_points.size() == 2:
				is_dragging = false
				is_resizing = false
				initial_pinch_distance = touch_points.values()[0].distance_to(touch_points.values()[1])
				initial_scale_value = scale
			accept_event()
		else:
			touch_points.erase(event.index)
			if is_dragging or is_resizing:
				_sync_transform()
			is_dragging = false
			is_resizing = false
			if touch_points.size() < 2: initial_pinch_distance = 0.0
			accept_event()

	elif event is InputEventScreenDrag:
		var drag_world = get_canvas_transform().affine_inverse() * event.position
		touch_points[event.index] = drag_world
		if touch_points.size() == 2:
			var current_dist = touch_points.values()[0].distance_to(touch_points.values()[1])
			if initial_pinch_distance > 0:
				var factor = current_dist / initial_pinch_distance
				scale = clamp(initial_scale_value * factor, Vector2(0.4, 0.4), Vector2(4.0, 4.0))
			accept_event()
		elif is_dragging and not is_resizing:
			global_position = drag_world - (drag_offset * scale)
			accept_event()

# Проброс события мыши в _unhandled_input (камера: пан ПКМ/средней, зум колесом).
# Без этого Control со STOP-фильтром «съедает» событие, и камера не реагирует,
# когда курсор наведён на токен
func _forward_to_unhandled(event: InputEvent) -> void:
	var viewport = get_viewport()
	if viewport:
		viewport.push_unhandled_input(event)
	accept_event()

func _on_resize_handle_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_begin_transform_gesture()
			is_resizing = true
			is_dragging = false
			initial_mouse_pos = get_global_mouse_position()
			initial_scale_value = scale
		else:
			is_resizing = false
			_sync_transform()
		accept_event()
	elif event is InputEventScreenTouch:
		if event.pressed:
			_begin_transform_gesture()
			is_resizing = true
			is_dragging = false
			initial_mouse_pos = get_canvas_transform().affine_inverse() * event.position
			initial_scale_value = scale
		else:
			is_resizing = false
			_sync_transform()
		accept_event()
	elif event is InputEventMouseMotion and is_resizing:
		var current_mouse_pos = get_global_mouse_position()
		var delta_x = (current_mouse_pos - initial_mouse_pos).x
		var factor = clamp(1.0 + (delta_x / 100.0), 0.4, 4.0)
		scale = initial_scale_value * factor
		accept_event()

func scale_token(factor: float) -> void:
	scale = clamp(scale * factor, Vector2(0.4, 0.4), Vector2(4.0, 4.0))

# Запоминаем стартовые позицию/масштаб жеста — они станут "old" в экшене transform
func _begin_transform_gesture() -> void:
	_gesture_start_pos = global_position
	_gesture_start_scale = scale

# Отправляем изменение позиции/масштаба как действие (undo/redo ходит по сети)
func _sync_transform() -> void:
	if global_position == _gesture_start_pos and scale == _gesture_start_scale:
		return
	var canvas_node = get_parent() as DrawingCanvas
	if canvas_node == null:
		return
	var action = {
		"id": NetworkManager.new_action_id(),
		"type": "transform",
		"token_id": token_id,
		"old_pos": _gesture_start_pos,
		"old_scale": _gesture_start_scale,
		"new_pos": global_position,
		"new_scale": scale,
	}
	canvas_node.apply_action(action)
	NetworkManager.send_action(action)
	_gesture_start_pos = global_position
	_gesture_start_scale = scale

func set_selected(selected: bool) -> void:
	is_selected = selected
	_update_aux_visibility()
	if selected: move_to_front()

# Режим "минимального UI" (клавиша H): скрываем всё, кроме имени токена
func set_ui_minimal(minimal: bool) -> void:
	ui_minimal = minimal
	_update_aux_visibility()

# Показываем/прячем вспомогательные контролы токена
# (рамку, кнопки, шестерёнку и панель характеристик). Имя всегда видно.
func _update_aux_visibility() -> void:
	var show_sel: bool = is_selected and not ui_minimal
	if selection_border: selection_border.visible = show_sel
	if color_picker_btn: color_picker_btn.visible = show_sel
	if delete_btn: delete_btn.visible = show_sel
	if resize_handle: resize_handle.visible = show_sel
	if gear_btn: gear_btn.visible = show_sel
	if stats_panel: stats_panel.visible = show_sel and stats_panel_open

func _on_delete_pressed() -> void:
	var canvas_node = get_parent() as DrawingCanvas
	if canvas_node == null:
		queue_free()
		return
	var action = {
		"id": NetworkManager.new_action_id(),
		"type": "delete",
		"token_id": token_id,
		"file_path_rel": src_file,
		"pos": global_position,
		"scale": scale,
		"color": texture_rect.modulate if texture_rect else Color.WHITE,
		"name": name_edit.text if name_edit else "",
		"stats": get_stats(),
	}
	# Сначала применяем у себя (мгновенное удаление), потом отправляем
	canvas_node.apply_action(action)
	NetworkManager.send_action(action)
