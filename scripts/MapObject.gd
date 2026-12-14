class_name MapObject
extends Control

# Объект на карте (инструмент «Объекты»): как токен, но БЕЗ характеристик
# (ХП / Врем / КД) и без имени. Вместо панели статистики у объекта:
#  - поворот (ручка ↻ над объектом — вращение вокруг центра);
#  - слой (▲/▼ — выше/ниже других объектов, z_index);
#  - цвет — тонировкой (шейдер), не умножением, поэтому не чернеет.
# Перетаскивание, масштаб (пинч/колесо) и удаление — как у токенов.

# Масштаб объекта при создании: одна клетка сетки (128×128), как у токенов.
const DEFAULT_OBJECT_SCALE := Vector2(2.0, 2.0)

# Цвет объекта — тонировкой через шейдер (перекрашивает картинку в выбранный
# цвет, а не умножает её, поэтому объект не становится чёрным). Тот же шейдер
# отвечает за палитру: анализ цветов картинки и замена каждого цвета отдельно
const COLOR_SHADER: Shader = preload("res://scripts/object_color.gdshader")

var object_id: String = ""
var src_file: String = ""    # относительный путь в папке objects (с категорией)

var texture_rect: TextureRect
var color_picker_btn: ColorPickerButton
var delete_btn: Button
var selection_border: ReferenceRect
var resize_handle: Control
var rotation_handle: Control   # вращение объекта вокруг центра
var layer_up_btn: Button       # слой выше (над другими объектами)
var layer_down_btn: Button     # слой ниже

# Палитра: анализ цветов картинки и перекраска каждого цвета отдельно.
# Сама панель теперь ГЛОБАЛЬНАЯ (PaletteUI у левого края экрана), а здесь
# хранятся только данные: найденные цвета и замены.
var palette_btn: Button        # кнопка «🎨» — открыть палитру объекта в глобальной панели
var palette_sources: Array = []  # найденные цвета картинки (до 8) — «откуда»
var palette_targets: Array = []  # замены — «во что» (размер = sources)

# Кнопка «Копировать»: выбранный объект (с цветом/поворотом/размером) становится
# текущим создаваемым объектом — новые экземпляры появятся с теми же настройками
var copy_btn: Button

# Режим "минимального UI" (клавиша H): скрываем все вспомогательные кнопки
var ui_minimal: bool = false

var is_dragging: bool = false
var is_resizing: bool = false
var is_rotating: bool = false
var drag_offset: Vector2 = Vector2.ZERO
var touch_points: Dictionary = {}
var initial_pinch_distance: float = 0.0
var initial_scale_value: Vector2 = Vector2.ONE
var is_selected: bool = false

var initial_mouse_pos: Vector2 = Vector2.ZERO

# Стартовые значения жеста — для undo/redo трансформации
var _gesture_start_pos: Vector2 = Vector2.ZERO
var _gesture_start_scale: Vector2 = Vector2.ONE
var _gesture_start_rotation: float = 0.0

# Поворот жестом: угол считаем относительно центра объекта.
# ВАЖНО: вращается ТОЛЬКО картинка (TextureRect), сам Control не вращаем —
# ручки и кнопки управления остаются на своих местах в любом повороте.
var object_rotation: float = 0.0
var _rotate_center: Vector2 = Vector2.ZERO
var _rotate_start_world: Vector2 = Vector2.ZERO
var _rotate_start_angle: float = 0.0

# Цвет: старое значение фиксируем в начале редактирования и отправляем
# одно действие при закрытии пикера
var _has_pending_color: bool = false
var _pending_old_color: Color = Color.WHITE

func _ready() -> void:
	# Возвращаем STOP, чтобы мышь нормально определялась над объектом
	mouse_filter = MOUSE_FILTER_STOP

func setup_object(texture: Texture2D) -> void:
	custom_minimum_size = Vector2(64, 64)
	size = custom_minimum_size
	# Масштаб растёт от центра (поворот задаётся отдельно — только картинке)
	pivot_offset = Vector2(32, 32)

	selection_border = ReferenceRect.new()
	selection_border.set_anchors_preset(Control.PRESET_FULL_RECT)
	selection_border.border_color = Color(0.4, 1.0, 0.6)  # зелёная рамка — отличить от токенов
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
	# Цвет объекта — тонировкой (шейдер), а не умножением modulate: картинка
	# перекрашивается в выбранный цвет, не становясь чёрной
	var tint_mat = ShaderMaterial.new()
	tint_mat.shader = COLOR_SHADER
	tint_mat.set_shader_parameter("tint", Color.WHITE)
	tint_mat.set_shader_parameter("tint_strength", 0.0)
	tint_mat.set_shader_parameter("palette_count", 0)
	texture_rect.material = tint_mat
	# Вращается только картинка: поворот задаём текстурному прямоугольнику
	# вокруг его центра, а сам Control не вращаем — кнопки/ручки управления
	# не «уезжают» и попадание по ним не ломается
	texture_rect.pivot_offset = Vector2(32, 32)
	add_child(texture_rect)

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
	handle_bg.color = Color(0.4, 1.0, 0.6)
	handle_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	handle_bg.mouse_filter = MOUSE_FILTER_IGNORE
	resize_handle.add_child(handle_bg)
	resize_handle.gui_input.connect(_on_resize_handle_input)
	add_child(resize_handle)

	# Рукчка поворота над объектом: тянем — объект вращается вокруг центра
	rotation_handle = Control.new()
	rotation_handle.size = Vector2(26, 26)
	rotation_handle.position = Vector2(19, -36)
	rotation_handle.mouse_filter = MOUSE_FILTER_STOP
	rotation_handle.visible = false
	var rh_label = Label.new()
	rh_label.text = "↻"
	rh_label.set_anchors_preset(Control.PRESET_FULL_RECT)
	rh_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	rh_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	rh_label.add_theme_font_size_override("font_size", 18)
	rh_label.add_theme_color_override("font_color", Color(0.4, 1.0, 0.6))
	rh_label.mouse_filter = MOUSE_FILTER_IGNORE
	rotation_handle.add_child(rh_label)
	rotation_handle.gui_input.connect(_on_rotation_handle_input)
	add_child(rotation_handle)

	# Слой: ▲ — выше других объектов, ▼ — ниже
	layer_up_btn = Button.new()
	layer_up_btn.text = "▲"
	layer_up_btn.size = Vector2(30, 30)
	layer_up_btn.position = Vector2(96, -4)
	layer_up_btn.flat = true
	layer_up_btn.mouse_filter = MOUSE_FILTER_STOP
	layer_up_btn.visible = false
	layer_up_btn.tooltip_text = "Слой выше"
	layer_up_btn.pressed.connect(_on_layer_up_pressed)
	add_child(layer_up_btn)

	layer_down_btn = Button.new()
	layer_down_btn.text = "▼"
	layer_down_btn.size = Vector2(30, 30)
	layer_down_btn.position = Vector2(96, 26)
	layer_down_btn.flat = true
	layer_down_btn.mouse_filter = MOUSE_FILTER_STOP
	layer_down_btn.visible = false
	layer_down_btn.tooltip_text = "Слой ниже"
	layer_down_btn.pressed.connect(_on_layer_down_pressed)
	add_child(layer_down_btn)

	# Кнопка «Цвета объекта»: анализ цветов картинки и замена каждого отдельно
	palette_btn = Button.new()
	palette_btn.text = "🎨"
	palette_btn.size = Vector2(28, 28)
	palette_btn.position = Vector2(-6, -6)
	palette_btn.flat = true
	palette_btn.mouse_filter = MOUSE_FILTER_STOP
	palette_btn.visible = false
	palette_btn.tooltip_text = "Цвета объекта"
	palette_btn.pressed.connect(_on_palette_btn_pressed)
	add_child(palette_btn)

	# Кнопка «Копировать в создаваемые»: выбранный объект становится тем,
	# который будет создаваться по клику — с его цветом, поворотом и размером
	copy_btn = Button.new()
	copy_btn.text = "📋"
	copy_btn.size = Vector2(28, 28)
	copy_btn.position = Vector2(-38, -6)
	copy_btn.flat = true
	copy_btn.mouse_filter = MOUSE_FILTER_STOP
	copy_btn.visible = false
	copy_btn.tooltip_text = "Копировать объект: создавать его копии с этим цветом, поворотом и размером"
	copy_btn.pressed.connect(_on_copy_pressed)
	add_child(copy_btn)

# --- Слой: выше/ниже других объектов (z_index) ---

func _on_layer_up_pressed() -> void:
	_send_layer_change(z_index, z_index + 1)

func _on_layer_down_pressed() -> void:
	_send_layer_change(z_index, z_index - 1)

func _send_layer_change(old_layer: int, new_layer: int) -> void:
	var canvas_node = get_parent() as DrawingCanvas
	if canvas_node == null:
		z_index = new_layer
		return
	var action = {
		"id": NetworkManager.new_action_id(),
		"type": "o_layer",
		"object_id": object_id,
		"old_layer": old_layer,
		"new_layer": new_layer,
	}
	# Применяем у себя (мгновенно), потом отправляем
	canvas_node.apply_action(action)
	NetworkManager.send_action(action)

# --- Цвет ---

func _on_color_picker_open() -> void:
	_pending_old_color = color_picker_btn.color
	_has_pending_color = true

func _on_color_picker_changed(col: Color) -> void:
	_apply_tint(col)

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
			"type": "o_color",
			"object_id": object_id,
			"old_color": old_c,
			"new_color": new_c,
		}
		canvas_node.apply_action(action)
		NetworkManager.send_action(action)

# Тонирование объекта: перекрашиваем картинку в выбранный цвет шейдером.
# Белый цвет — «без окраски»: показываем исходную картинку (strength = 0).
func _apply_tint(col: Color) -> void:
	if texture_rect == null:
		return
	var mat = texture_rect.material as ShaderMaterial
	if mat == null:
		return
	mat.set_shader_parameter("tint", col)
	mat.set_shader_parameter("tint_strength", 0.0 if col.is_equal_approx(Color.WHITE) else 0.9)

# Текущий цвет объекта (из шейдера) — кладём в o_delete, чтобы восстановить при undo
func _current_tint() -> Color:
	if texture_rect == null:
		return Color.WHITE
	var mat = texture_rect.material as ShaderMaterial
	if mat:
		return mat.get_shader_parameter("tint") as Color
	return Color.WHITE

# Кнопка «Копировать»: выбранный объект (с его цветом/поворотом/размером)
# становится текущим создаваемым объектом — новые экземпляры появятся по клику
# с теми же настройками. Копируются и тонировка, и поцветная палитра.
func _on_copy_pressed() -> void:
	var canvas_node = get_parent() as DrawingCanvas
	if canvas_node == null:
		return
	canvas_node.set_placing_object_with_options(
		src_file,
		get_object_rotation(),
		scale,
		_current_tint(),
		get_palette_state(),
	)

# --- Дело: анализ цветов картинки и перекраска каждого цвета отдельно ---

# Находим до max_count самых частых непрозрачных цветов картинки
# (квантизация 5 бит/канал, затем усреднение каждой корзины)
static func analyze_dominant_colors(img: Image, max_count: int = 8) -> Array:
	if img == null:
		return []
	var buckets := {}
	for y in img.get_size().y:
		for x in img.get_size().x:
			var c = img.get_pixel(x, y)
			if c.a < 0.5:
				continue
			var key := (int(c.r * 31.0) << 10) | (int(c.g * 31.0) << 5) | int(c.b * 31.0)
			if not buckets.has(key):
				buckets[key] = {"sum": Vector3(c.r, c.g, c.b), "n": 1}
			else:
				var b: Dictionary = buckets[key]
				b["sum"] += Vector3(c.r, c.g, c.b)
				b["n"] = int(b["n"]) + 1
	var list: Array = buckets.values()
	list.sort_custom(func(a, b) -> bool:
		return int(a["n"]) > int(b["n"]))
	var out: Array = []
	for i in mini(list.size(), max_count):
		var b: Dictionary = list[i]
		var s: Vector3 = b["sum"]
		var n: int = int(b["n"])
		out.append(Color(s.x / n, s.y / n, s.z / n, 1.0))
	return out

func _on_palette_btn_pressed() -> void:
	var canvas_node = get_parent() as DrawingCanvas
	if canvas_node:
		canvas_node.toggle_object_palette(self)

func analyze_palette_from_texture() -> void:
	if texture_rect == null:
		return
	var tex = texture_rect.texture
	if tex is ImageTexture:
		var img = (tex as ImageTexture).get_image()
		palette_sources = analyze_dominant_colors(img)
		palette_targets = palette_sources.duplicate()
		# Тождественная палитра (замена = источник) виду не меняет
		apply_palette(palette_sources, palette_targets)
	elif not palette_sources.is_empty():
		palette_targets = palette_sources.duplicate()

# Одно действие на сессию панели: все замены отправляются при закрытии пикера
func commit_palette(old_targets: Array, new_targets: Array) -> void:
	var canvas_node = get_parent() as DrawingCanvas
	if canvas_node == null:
		return
	var action = {
		"id": NetworkManager.new_action_id(),
		"type": "o_palette",
		"object_id": object_id,
		"sources": palette_sources.duplicate(),
		"old_targets": old_targets,
		"new_targets": new_targets,
	}
	canvas_node.apply_action(action)
	NetworkManager.send_action(action)

# Применение палитры (своё изменение, undo/redo или из сети)
func apply_palette(sources: Array, targets: Array) -> void:
	palette_sources = sources.duplicate()
	palette_targets = targets.duplicate()
	if texture_rect == null:
		return
	var mat = texture_rect.material as ShaderMaterial
	if mat == null:
		return
	mat.set_shader_parameter("from_colors", _colors_to_vec4_array(sources))
	mat.set_shader_parameter("to_colors", _colors_to_vec4_array(targets))
	mat.set_shader_parameter("palette_count", sources.size())

# Палитра для o_delete — восстановить объект при undo удаления
func get_palette_state() -> Dictionary:
	if palette_sources.is_empty():
		return {}
	return {"sources": palette_sources.duplicate(), "targets": palette_targets.duplicate()}

static func _colors_to_vec4_array(colors: Array) -> PackedVector4Array:
	var out := PackedVector4Array()
	for c in colors:
		var col: Color = c
		out.append(Vector4(col.r, col.g, col.b, 1.0))
	return out

# --- Удаление ---

func _on_delete_pressed() -> void:
	var canvas_node = get_parent() as DrawingCanvas
	if canvas_node == null:
		queue_free()
		return
	var action = {
		"id": NetworkManager.new_action_id(),
		"type": "o_delete",
		"object_id": object_id,
		"file_path_rel": src_file,
		"pos": global_position,
		"scale": scale,
		"rotation": get_object_rotation(),
		"color": _current_tint(),
		"palette": get_palette_state(),
		"name": "",
	}
	# Сначала применяем у себя (мгновенное удаление), потом отправляем
	canvas_node.apply_action(action)
	NetworkManager.send_action(action)

# --- Снятие выделения при клике в пустоту ---

func _input(event: InputEvent) -> void:
	if not is_selected:
		return
	var is_click = (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT) \
				or (event is InputEventScreenTouch and event.pressed)
	if is_click:
		var screen_pos = event.global_position if event is InputEventMouseButton else event.position
		# Клик по глобальной палитре «Цвета» (панель в UI-слое у левого края
		# экрана) не снимает выделение с объекта
		var canvas_node = get_parent() as DrawingCanvas
		if canvas_node and canvas_node.is_click_on_palette_ui(screen_pos):
			return
		var global_pos = get_canvas_transform().affine_inverse() * screen_pos
		if _is_point_inside_control_tree(self, global_pos):
			return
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

# --- Перетаскивание / масштаб / выделение (как у токенов) ---

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		# ПКМ/средняя (пан камеры) и колесо над НЕвыделенным объектом (зум камеры)
		# объект не использует — пробрасываем дальше, иначе Control со STOP —
		# фильтром проглотил бы событие и камера не двигалась бы над объектом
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
			scale_object(1.1)
			_sync_transform()
			accept_event()
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN and is_selected:
			_begin_transform_gesture()
			scale_object(0.9)
			_sync_transform()
			accept_event()

	elif event is InputEventMouseMotion:
		# Движение мыши над объектом без активного жеста (например, пан камеры
		# зажатой ПКМ/средней) — тоже пробрасываем в _unhandled_input
		if not is_dragging and not is_resizing and not is_rotating:
			_forward_to_unhandled(event)
			return
		if is_dragging and not is_resizing:
			global_position = get_global_mouse_position() - (drag_offset * scale)
			accept_event()

	elif event is InputEventScreenTouch:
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
# когда курсор наведён на объект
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

# --- Поворот: ручка ↻ над объектом ---

func _on_rotation_handle_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_begin_rotation_gesture(get_global_mouse_position())
		else:
			_finish_rotation_gesture()
		accept_event()
	elif event is InputEventScreenTouch:
		if event.pressed:
			_begin_rotation_gesture(get_canvas_transform().affine_inverse() * event.position)
		else:
			_finish_rotation_gesture()
		accept_event()
	elif event is InputEventMouseMotion and is_rotating:
		_apply_rotation_to(get_global_mouse_position())
		accept_event()
	elif event is InputEventScreenDrag and is_rotating:
		_apply_rotation_to(get_canvas_transform().affine_inverse() * event.position)
		accept_event()

func _begin_rotation_gesture(world_pos: Vector2) -> void:
	_begin_transform_gesture()
	set_selected(true)
	is_rotating = true
	_rotate_center = _global_center()
	_rotate_start_world = world_pos
	_rotate_start_angle = get_object_rotation()

func _apply_rotation_to(world_pos: Vector2) -> void:
	var a := (_rotate_start_world - _rotate_center).angle()
	var b := (world_pos - _rotate_center).angle()
	set_object_rotation(_rotate_start_angle + (b - a))

func _finish_rotation_gesture() -> void:
	if not is_rotating:
		return
	is_rotating = false
	_sync_transform()

# Центр объекта в мировых координатах. Control не вращается (вращается только
# картинка), поэтому центр не зависит от поворота и остаётся в точке (32,32)*scale
func _global_center() -> Vector2:
	return global_position + (pivot_offset * scale)

# Установка поворота картинки: сам Control не вращается, элементы управления
# остаются на своих местах
func set_object_rotation(r: float) -> void:
	object_rotation = r
	if texture_rect:
		texture_rect.rotation = r

func get_object_rotation() -> float:
	return object_rotation

func scale_object(factor: float) -> void:
	scale = clamp(scale * factor, Vector2(0.4, 0.4), Vector2(4.0, 4.0))

# Запоминаем стартовые позицию/масштаб/поворот жеста — они станут "old" в экшене
func _begin_transform_gesture() -> void:
	_gesture_start_pos = global_position
	_gesture_start_scale = scale
	_gesture_start_rotation = get_object_rotation()

# Отправляем изменение позиции/масштаба/поворота как действие
func _sync_transform() -> void:
	if (global_position == _gesture_start_pos and scale == _gesture_start_scale
			and get_object_rotation() == _gesture_start_rotation):
		return
	var canvas_node = get_parent() as DrawingCanvas
	if canvas_node == null:
		return
	var action = {
		"id": NetworkManager.new_action_id(),
		"type": "o_transform",
		"object_id": object_id,
		"old_pos": _gesture_start_pos,
		"old_scale": _gesture_start_scale,
		"old_rotation": _gesture_start_rotation,
		"new_pos": global_position,
		"new_scale": scale,
		"new_rotation": get_object_rotation(),
	}
	canvas_node.apply_action(action)
	NetworkManager.send_action(action)
	_gesture_start_pos = global_position
	_gesture_start_scale = scale
	_gesture_start_rotation = get_object_rotation()

func set_selected(selected: bool) -> void:
	is_selected = selected
	if not selected:
		# Палитра глобальная, но при снятии выделения закрываем её, если она
		# показывала именно этот объект
		var canvas_node = get_parent() as DrawingCanvas
		if canvas_node:
			canvas_node.close_palette_for(self)
	_update_aux_visibility()
	if selected:
		move_to_front()

# Режим "минимального UI" (клавиша H): скрываем все вспомогательные кнопки
func set_ui_minimal(minimal: bool) -> void:
	ui_minimal = minimal
	_update_aux_visibility()

func _update_aux_visibility() -> void:
	var show_sel: bool = is_selected and not ui_minimal
	if selection_border: selection_border.visible = show_sel
	if color_picker_btn: color_picker_btn.visible = show_sel
	if delete_btn: delete_btn.visible = show_sel
	if resize_handle: resize_handle.visible = show_sel
	if rotation_handle: rotation_handle.visible = show_sel
	if layer_up_btn: layer_up_btn.visible = show_sel
	if layer_down_btn: layer_down_btn.visible = show_sel
	if palette_btn: palette_btn.visible = show_sel
	if copy_btn: copy_btn.visible = show_sel
