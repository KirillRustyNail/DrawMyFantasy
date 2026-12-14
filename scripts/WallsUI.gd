class_name WallsUI
extends Control

# Инструмент «Стены»: рисование стен по граням сетки, как кисть, но текстурой
# стены из папки walls. Окно задано в сцене (UI/WallsLibraryWindow) — как
# библиотека текстур фона: кнопка «Стены» в тулбаре открывает/закрывает панель,
# сетка стен — в ScrollContainer/WallsGridContainer. Внутри окна кодом
# добавляются заголовок, чекбокс «Контур» (замкнутый контур БЕЗ заливки —
# просто стены по периметру), панель категорий (подпапки папки walls), ползунок
# толщины стены и нижняя панель (путь к папке, «Обновить», счётчик стен).
#
# Стены — это Line2D-штрихи (как рисование кистью): точки прижимаются к граням
# клеток сетки (мягкий снэп, как у кисти «По клеткам»), текстура тайлится вдоль
# линии (LINE_TEXTURE_TILE: высота текстуры = толщина стены). Режим «Контур»:
# клики ставят вершины у УЗЛОВ сетки, по замыкании рисуется замкнутая ломаная
# БЕЗ заливки. Стираются стены обычным ластиком кисти из тулбара — он режет
# все Line2D с line_id, включая стены.
#
# Каждое действие — "wall" (точки, ширина, текстура байтами): откат/повтор,
# сеть и загрузка сохранёнок воспроизводят стены одинаково на всех устройствах.
# Текстуры берутся из папки walls рядом с exe / в DCIM на Android / res:// в
# редакторе — как токены, включая подпапки: каждая подпапка становится
# категорией, файлы в корне — категория «Общие».

# Категория по умолчанию для стен, лежащих прямо в папке walls без подпапки
const DEFAULT_CATEGORY = "Общие"

@export var canvas: DrawingCanvas
@export var grid_container: GridContainer
@export var toggle_button: Button

var width_slider: HSlider     # толщина стены (мировые единицы)
var path_label: Label
var count_label: Label
var empty_hint: Label
var contour_check: CheckBox   # «Контур» — замкнутый контур без заливки
var snap_check: CheckBox      # «По клеткам» — прижимать штрих к граням клеток
var join_option: OptionButton # «Соединения» — тип стыка стен в углах
var selected_rel: String = "" # выбранная стена (подсвечена в сетке)
var _ui_layer: CanvasLayer = null
var wall_map: Dictionary = {}  # rel_path -> {"texture": ImageTexture, "bytes": PackedByteArray}
var category_map: Dictionary = {} # категория -> Array[String] относительных путей
var categories: Array[String] = []
var current_category: String = ""
var category_selector: OptionButton # выпадающий список категорий (подпапки walls)
var _last_file_set: Array = []    # для refresh_if_changed (без мерцания сетки)

func _ready() -> void:
	if get_tree() and get_tree().current_scene:
		_ui_layer = get_tree().current_scene.get_node_or_null("UI") as CanvasLayer

	# Кнопка «Стены» из тулбара — переключатель окна и режима
	if toggle_button:
		toggle_button.toggle_mode = true
		toggle_button.button_pressed = false
		toggle_button.pressed.connect(_on_toggle_pressed)

	# Кисть/Ластик — закрывают окно стен и выходят из режима «Стены»
	if _ui_layer:
		var brush_btn = _ui_layer.get_node_or_null("Toolbar/BrushButton") as Button
		if brush_btn:
			brush_btn.pressed.connect(_leave_wall_mode)
		var eraser_btn = _ui_layer.get_node_or_null("Toolbar/EraserButton") as Button
		if eraser_btn:
			eraser_btn.pressed.connect(_leave_wall_mode)

	# Если canvas не проброшен через сцену — ищем по пути
	if canvas == null and get_tree() and get_tree().current_scene:
		canvas = get_tree().current_scene.get_node_or_null("DrawingCanvas") as DrawingCanvas
	if canvas:
		canvas.wall_ui = self

	visible = false
	_setup_layout()

	# При изменении папки стен (например, включили доступ к DCIM) — перечитываем.
	# Новые файлы подтягиваются вручную: кнопка «Обновить» или открытие окна.
	NetworkManager.walls_dir_changed.connect(load_wall_library)
	load_wall_library()

func _setup_layout() -> void:
	# Сдвигаем сетку стен: вниз под заголовок, строку режимов, выбор соединений
	# и панель категорий, вверх над ползунком толщины и нижней панелью
	if grid_container and grid_container.get_parent() is Control:
		var scroll := grid_container.get_parent() as Control
		scroll.offset_top = 134.0
		scroll.offset_bottom = -92.0

	# Заголовок окна
	var title = Label.new()
	title.text = "Стены"
	title.add_theme_font_size_override("font_size", 13)
	title.set_anchors_preset(Control.PRESET_TOP_WIDE)
	title.offset_left = 10.0
	title.offset_right = -10.0
	title.offset_top = 4.0
	title.offset_bottom = 30.0
	add_child(title)

	# Строка режимов: «Контур» и «По клеткам»
	var mode_row = HBoxContainer.new()
	mode_row.name = "WallModeRow"
	mode_row.set_anchors_preset(Control.PRESET_TOP_WIDE)
	mode_row.offset_left = 10.0
	mode_row.offset_right = -10.0
	mode_row.offset_top = 32.0
	mode_row.offset_bottom = 62.0
	mode_row.add_theme_constant_override("separation", 12)
	add_child(mode_row)

	# «Замкнутый контур» для стен: клики ставят вершины (снэп к узлам сетки),
	# по замыкании рисуется замкнутая ломаная БЕЗ заливки (действие "wall")
	contour_check = CheckBox.new()
	contour_check.name = "WallContourCheck"
	contour_check.text = "Контур"
	contour_check.tooltip_text = "Замкнутый контур: клики ставят вершины по узлам сетки, замыкание — клик у первой вершины или Enter. Рисуются только стены по периметру, заливки нет"
	contour_check.custom_minimum_size = Vector2(0, 26)
	contour_check.toggled.connect(func(on: bool):
		if canvas: canvas.set_wall_contour_mode(on)
	)
	mode_row.add_child(contour_check)
	if canvas:
		contour_check.button_pressed = canvas.wall_contour_mode

	# «По клеткам»: прижимать штрих стен к граням клеток при рисовании.
	# Выключено — стены рисуются свободно, как обычная линия кисти.
	snap_check = CheckBox.new()
	snap_check.name = "WallSnapCheck"
	snap_check.text = "По клеткам"
	snap_check.tooltip_text = "Прижимать линию стен к граням клеток при рисовании. Выключено — стены рисуются свободно. Контур всегда рисуется по узлам сетки"
	snap_check.custom_minimum_size = Vector2(0, 26)
	snap_check.toggled.connect(func(on: bool):
		if canvas: canvas.set_wall_snap_to_cells(on)
	)
	mode_row.add_child(snap_check)
	if canvas:
		snap_check.button_pressed = canvas.wall_snap_to_cells

	# Выбор типа соединения стен в углах: без соединений / круглые /
	# квадратные / под 45°. Работает и для свободного рисования, и для контура.
	var join_row = HBoxContainer.new()
	join_row.name = "WallJoinRow"
	join_row.set_anchors_preset(Control.PRESET_TOP_WIDE)
	join_row.offset_left = 10.0
	join_row.offset_right = -10.0
	join_row.offset_top = 64.0
	join_row.offset_bottom = 96.0
	join_row.add_theme_constant_override("separation", 6)
	add_child(join_row)

	var join_lbl = Label.new()
	join_lbl.text = "Соединения:"
	join_lbl.add_theme_font_size_override("font_size", 12)
	join_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	join_row.add_child(join_lbl)

	join_option = OptionButton.new()
	join_option.name = "WallJoinOption"
	join_option.tooltip_text = "Как соединяются стены в углах: без соединений (разрыв), круглые, квадратные, под 45° (фаска). Работает и для рисования контуром"
	join_option.add_theme_font_size_override("font_size", 12)
	# Индексы пунктов соответствуют DrawingCanvas.WallJoinMode:
	# NONE=0, ROUND=1, SQUARE=2, BEVEL=3
	join_option.add_item("Нет")
	join_option.add_item("Круглые")
	join_option.add_item("Квадратные")
	join_option.add_item("Под 45°")
	join_option.custom_minimum_size = Vector2(0, 26)
	join_option.item_selected.connect(func(idx: int):
		if canvas: canvas.set_wall_join_mode(idx)
	)
	join_row.add_child(join_option)
	if canvas:
		join_option.selected = int(canvas.wall_join_mode)

	# Выпадающий список категорий: подпапки папки walls, файлы в корне — «Общие»
	category_selector = OptionButton.new()
	category_selector.name = "WallCategorySelector"
	category_selector.set_anchors_preset(Control.PRESET_TOP_WIDE)
	category_selector.offset_left = 10.0
	category_selector.offset_right = -10.0
	category_selector.offset_top = 98.0
	category_selector.offset_bottom = 130.0
	category_selector.custom_minimum_size = Vector2(0, 26)
	category_selector.add_theme_font_size_override("font_size", 13)
	category_selector.item_selected.connect(_on_category_selected)
	add_child(category_selector)

	# Блок ползунков у нижнего края окна
	var sliders = VBoxContainer.new()
	sliders.name = "WallSliders"
	sliders.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	sliders.offset_left = 10.0
	sliders.offset_right = -10.0
	sliders.offset_top = -86.0
	sliders.offset_bottom = -34.0
	sliders.add_theme_constant_override("separation", 2)
	add_child(sliders)

	# Толщина стены
	var lbl = Label.new()
	lbl.text = "Толщина стены:"
	lbl.add_theme_font_size_override("font_size", 11)
	sliders.add_child(lbl)
	width_slider = HSlider.new()
	width_slider.min_value = 8.0
	width_slider.max_value = 64.0
	width_slider.step = 2.0
	width_slider.value = canvas.wall_width if canvas else 24.0
	width_slider.custom_minimum_size = Vector2(0, 20)
	width_slider.value_changed.connect(func(v: float):
		if canvas: canvas.set_wall_width(v)
	)
	sliders.add_child(width_slider)

	# Подсказка, когда в папке walls нет PNG (в верхней части сетки)
	empty_hint = Label.new()
	empty_hint.text = "PNG в папке walls не найдены"
	empty_hint.visible = false
	empty_hint.add_theme_font_size_override("font_size", 11)
	empty_hint.add_theme_color_override("font_color", Color(0.85, 0.6, 0.4, 0.95))
	empty_hint.set_anchors_preset(Control.PRESET_TOP_WIDE)
	empty_hint.offset_left = 10.0
	empty_hint.offset_right = -10.0
	empty_hint.offset_top = 140.0
	empty_hint.offset_bottom = 164.0
	empty_hint.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(empty_hint)

	# Нижняя панель: путь к папке стен, кнопка обновления, счётчик
	var bottom_bar = HBoxContainer.new()
	bottom_bar.name = "WallBottomBar"
	bottom_bar.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	bottom_bar.offset_left = 8.0
	bottom_bar.offset_right = -8.0
	bottom_bar.offset_top = -30.0
	bottom_bar.offset_bottom = -4.0
	bottom_bar.add_theme_constant_override("separation", 8)
	add_child(bottom_bar)

	path_label = Label.new()
	path_label.name = "WallPathLabel"
	path_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	path_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	path_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	path_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	path_label.add_theme_color_override("font_color", Color(0.6, 0.6, 0.68, 0.9))
	path_label.add_theme_font_size_override("font_size", 11)
	path_label.mouse_filter = MOUSE_FILTER_IGNORE
	bottom_bar.add_child(path_label)

	var refresh_btn = Button.new()
	refresh_btn.text = "Обновить"
	refresh_btn.tooltip_text = "Перечитать папку стен"
	refresh_btn.add_theme_font_size_override("font_size", 12)
	refresh_btn.pressed.connect(load_wall_library)
	bottom_bar.add_child(refresh_btn)

	count_label = Label.new()
	count_label.name = "WallCountLabel"
	count_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	count_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	count_label.add_theme_color_override("font_color", Color(0.78, 0.78, 0.84, 0.9))
	count_label.add_theme_font_size_override("font_size", 12)
	count_label.mouse_filter = MOUSE_FILTER_IGNORE
	bottom_bar.add_child(count_label)

func _on_toggle_pressed() -> void:
	if toggle_button == null:
		return
	var on: bool = toggle_button.button_pressed
	if on:
		# При открытии окна подтягиваем новые стены (дешёвая проверка имён,
		# без декодирования картинок — фонового опроса больше нет)
		refresh_if_changed()
	visible = on
	if canvas:
		if on:
			canvas.set_tool_mode(DrawingCanvas.ToolMode.WALL)
			_sync_toolbar(true)
		elif canvas.current_mode == DrawingCanvas.ToolMode.WALL:
			canvas.set_tool_mode(DrawingCanvas.ToolMode.BRUSH)
			_sync_toolbar(false)

# В режиме «Стены» кнопки Кисть/Ластик отжаты, их окна скрыты.
# При выходе из режима «Стены» активной снова становится Кисть.
func _sync_toolbar(wall_active: bool) -> void:
	if _ui_layer == null:
		return
	var bb = _ui_layer.get_node_or_null("Toolbar/BrushButton") as Button
	if bb:
		bb.button_pressed = not wall_active
	var eb = _ui_layer.get_node_or_null("Toolbar/EraserButton") as Button
	if eb:
		eb.button_pressed = false
	if wall_active:
		var bw = _ui_layer.get_node_or_null("BrushSettingsWindow") as Control
		if bw:
			bw.visible = false
		var ew = _ui_layer.get_node_or_null("EraserSettingsWindow") as Control
		if ew:
			ew.visible = false

func _leave_wall_mode() -> void:
	visible = false
	if toggle_button:
		toggle_button.button_pressed = false
	if canvas and canvas.current_mode == DrawingCanvas.ToolMode.WALL:
		canvas.set_tool_mode(DrawingCanvas.ToolMode.BRUSH)

# --- Сканирование папок стен (включая подпапки) ---

# Категория стены: первая подпапка пути. Файлы в корне — «Общие».
func _category_of(rel_path: String) -> String:
	var parts := rel_path.split("/")
	return parts[0] if parts.size() > 1 else DEFAULT_CATEGORY

# Рекурсивный обход папки: подпапки — категории, файлы в корне — «Общие».
# Дубли по полному относительному пути пропускаем (файл может встретиться
# в нескольких источниках — берём первый).
func _scan_directory_into(dir: DirAccess, prefix: String, root: String,
		data: Dictionary, tm: Dictionary, cats: Array[String], seen: Dictionary) -> void:
	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		if name.begins_with("."):
			name = dir.get_next()
			continue
		var rel := (prefix + "/" + name) if prefix != "" else name
		if dir.current_is_dir():
			var sub := DirAccess.open(root.path_join(rel))
			if sub:
				_scan_directory_into(sub, rel, root, data, tm, cats, seen)
		elif name.get_extension().to_lower() == "png" and not seen.has(rel):
			seen[rel] = true
			var path := root.path_join(rel)
			var img := Image.load_from_file(path)
			if img and img.get_width() > 0:
				data[rel] = {
					"texture": ImageTexture.create_from_image(img),
					"bytes": img.save_png_to_buffer(),
				}
				var cat := _category_of(rel)
				if not tm.has(cat):
					tm[cat] = []
					cats.append(cat)
				tm[cat].append(rel)
		name = dir.get_next()
	dir.list_dir_end()

# Полное сканирование со всеми источниками. Возвращает:
# {"data": rel->{texture,bytes}, "map": категория->[rel], "categories": Array}
func _scan_walls() -> Dictionary:
	var data: Dictionary = {}
	var tm: Dictionary = {}
	var cats: Array[String] = []
	var seen := {}
	for root in NetworkManager.wall_scan_roots:
		var dir := DirAccess.open(root)
		if dir:
			_scan_directory_into(dir, "", root, data, tm, cats, seen)
	return {"data": data, "map": tm, "categories": cats}

# Дешёвая проверка состава папки: только имена файлов (рекурсивно), без
# декодирования картинок — используется refresh_if_changed и load_wall_library.
func _wall_keys() -> Array:
	var keys: Array = []
	var seen := {}
	for root in NetworkManager.wall_scan_roots:
		var dir := DirAccess.open(root)
		if dir:
			_collect_names(dir, "", root, keys, seen)
	keys.sort()
	return keys

func _collect_names(dir: DirAccess, prefix: String, root: String, keys: Array, seen: Dictionary) -> void:
	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		if name.begins_with("."):
			name = dir.get_next()
			continue
		var rel := (prefix + "/" + name) if prefix != "" else name
		if dir.current_is_dir():
			var sub := DirAccess.open(root.path_join(rel))
			if sub:
				_collect_names(sub, rel, root, keys, seen)
		elif name.get_extension().to_lower() == "png" and not seen.has(rel):
			seen[rel] = true
			keys.append(rel)
		name = dir.get_next()
	dir.list_dir_end()

# Полная перезагрузка библиотеки (старт, добавление файла, сигнал сети, «Обновить»)
func load_wall_library() -> void:
	var lib := _scan_walls()
	wall_map = lib["data"]
	category_map = lib["map"]
	categories = lib["categories"]
	_last_file_set = _wall_keys()
	# Категорию стараемся сохранить; если её больше нет — «Общие» или первая
	if category_map.is_empty():
		current_category = DEFAULT_CATEGORY
	elif not category_map.has(current_category):
		if category_map.has(DEFAULT_CATEGORY):
			current_category = DEFAULT_CATEGORY
		else:
			current_category = categories[0]
	_apply_grid()

# Проверка папки по запросу (кнопка «Обновить», открытие окна): если состав
# изменился — перезагружаем, иначе ничего не трогаем (нет мерцания сетки).
func refresh_if_changed() -> void:
	var keys := _wall_keys()
	if keys == _last_file_set:
		return
	load_wall_library()

func _apply_grid() -> void:
	if grid_container == null:
		return
	if path_label:
		path_label.text = "Папка: %s" % NetworkManager.walls_dir
	for child in grid_container.get_children():
		child.queue_free()
	_rebuild_category_bar()
	if empty_hint:
		empty_hint.visible = wall_map.is_empty()
	if count_label:
		var total := 0
		for arr in category_map.values():
			total += (arr as Array).size()
		var parts: Array[String] = []
		for cat in categories:
			parts.append("%s: %d" % [cat, category_map[cat].size()])
		if parts.is_empty():
			count_label.text = ""
		else:
			var s := "%d · " % total
			for p in parts:
				s += p + ", "
			count_label.text = s.substr(0, s.length() - 2)
	for rel in category_map.get(current_category, []):
		var data: Dictionary = wall_map[rel]
		var btn := Button.new()
		btn.icon = data["texture"]
		btn.flat = true
		btn.expand_icon = true
		btn.custom_minimum_size = Vector2(64, 64)
		btn.tooltip_text = rel
		btn.set_meta("rel", rel)
		# Переключатели: выбранная стена остаётся подсвеченной
		btn.toggle_mode = true
		btn.button_pressed = (rel == selected_rel)
		# bind() копирует значения в момент вызова — каждая кнопка выбирает СВОЮ стену
		btn.pressed.connect(_on_wall_pressed.bind(rel, data))
		grid_container.add_child(btn)

# Выпадающий список категорий: по пункту на подпапку + «Общие»
func _rebuild_category_bar() -> void:
	if category_selector == null:
		return
	category_selector.clear()
	for cat in categories:
		category_selector.add_item(cat)
	# Отмечаем текущую категорию — это и есть подсветка выбранной в списке
	category_selector.selected = max(0, categories.find(current_category))

func _select_category(cat: String) -> void:
	if not category_map.has(cat):
		return
	current_category = cat
	if category_selector:
		category_selector.selected = max(0, categories.find(cat))
	_apply_grid()

# Выбор категории из выпадающего списка
func _on_category_selected(index: int) -> void:
	if category_selector == null:
		return
	_select_category(category_selector.get_item_text(index))

func _update_selection_highlight() -> void:
	if grid_container == null:
		return
	for child in grid_container.get_children():
		if child is Button:
			(child as Button).button_pressed = (child.get_meta("rel", "") == selected_rel)

func _on_wall_pressed(rel: String, data: Dictionary) -> void:
	selected_rel = rel
	_update_selection_highlight()
	if canvas:
		canvas.set_wall_stamp(data["texture"], rel, data["bytes"])
		canvas.set_wall_width(width_slider.value if width_slider else canvas.wall_width)
		canvas.set_tool_mode(DrawingCanvas.ToolMode.WALL)

# Папка walls пополнилась новым файлом (стена применена на другом устройстве):
# перечитываем библиотеку и переключаемся на категорию нового файла
func notify_wall_file_added(rel_path: String) -> void:
	load_wall_library()
	var cat = _category_of(rel_path)
	if cat != current_category and category_map.has(cat):
		_select_category(cat)