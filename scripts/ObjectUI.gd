class_name ObjectUI
extends Control

# Библиотека объектов (инструмент «Объекты»): как библиотека токенов —
# сетка PNG из папки objects, категории = подпапки (файлы в корне — «Общие»),
# выбор категории — выпадающим списком. Выбор объекта НЕ спавнит его сразу:
# включается режим размещения (курсор — полупрозрачный силуэт), объект
# появляется по клику на поле в точке клика (MapObject, без характеристик).
# Окно библиотеки при выборе остаётся открытым — можно ставить несколько
# объектов подряд или выбирать другой объект без лишнего открытия/закрытия.

# Категория по умолчанию для объектов, лежащих прямо в папке objects без подпапки
const DEFAULT_CATEGORY = "Общие"

@export var canvas: DrawingCanvas
@export var grid_container: GridContainer
@export var toggle_button: Button

var category_selector: OptionButton  # выпадающий список категорий (подпапки objects)
var count_label: Label  # счётчик объектов в папке (обновляется при каждой загрузке)
var path_label: Label   # какой путь реально сканируется (DCIM или приватная папка)

# category -> Array[String] относительных путей (с категорией внутри)
var object_map: Dictionary = {}
var categories: Array[String] = []
var current_category: String = ""

func _ready() -> void:
	if toggle_button:
		# Кнопка-переключатель из тулбара: закрытое/открытое состояние окна
		toggle_button.toggle_mode = true
		toggle_button.button_pressed = false
		toggle_button.pressed.connect(_on_toggle_pressed)

	if canvas:
		canvas.object_ui = self

	# Если папка объектов изменилась (например, включили доступ к DCIM) — перечитываем
	NetworkManager.objects_dir_changed.connect(load_object_library)

	visible = false
	_setup_category_bar()
	load_object_library()

func _on_toggle_pressed() -> void:
	if toggle_button == null:
		return
	# При открытии панели сразу подтягиваем новые файлы (проверка дешёвая —
	# только список файлов, без декодирования картинок)
	if toggle_button.button_pressed:
		refresh_if_changed()
		# Открыли библиотеку — прерываем режим размещения объекта (если был)
		if canvas:
			canvas.cancel_placing_object()
	visible = toggle_button.button_pressed

func _setup_category_bar() -> void:
	# Выпадающий список категорий (подпапки папки objects)
	category_selector = OptionButton.new()
	category_selector.name = "ObjectCategorySelector"
	category_selector.set_anchors_preset(Control.PRESET_TOP_WIDE)
	category_selector.offset_left = 8.0
	category_selector.offset_right = -8.0
	category_selector.offset_top = 8.0
	category_selector.offset_bottom = 40.0
	category_selector.custom_minimum_size = Vector2(0, 26)
	category_selector.add_theme_font_size_override("font_size", 13)
	category_selector.item_selected.connect(_on_category_selected)
	add_child(category_selector)

	# Сдвигаем таблицу объектов вниз, чтобы её не перекрывал список категорий
	if grid_container and grid_container.get_parent() is Control:
		(grid_container.get_parent() as Control).offset_top = 44.0

	# Нижняя панель: путь к папке объектов, кнопка обновления, счётчик
	var bottom_bar = HBoxContainer.new()
	bottom_bar.name = "ObjectBottomBar"
	bottom_bar.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	bottom_bar.offset_left = 8.0
	bottom_bar.offset_right = -8.0
	bottom_bar.offset_top = -30.0
	bottom_bar.offset_bottom = -4.0
	bottom_bar.add_theme_constant_override("separation", 8)
	add_child(bottom_bar)

	path_label = Label.new()
	path_label.name = "ObjectPathLabel"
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
	refresh_btn.tooltip_text = "Перечитать папку объектов"
	refresh_btn.add_theme_font_size_override("font_size", 12)
	refresh_btn.pressed.connect(load_object_library)
	bottom_bar.add_child(refresh_btn)

	count_label = Label.new()
	count_label.name = "ObjectCountLabel"
	count_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	count_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	count_label.add_theme_color_override("font_color", Color(0.78, 0.78, 0.84, 0.9))
	count_label.add_theme_font_size_override("font_size", 12)
	count_label.mouse_filter = MOUSE_FILTER_IGNORE
	bottom_bar.add_child(count_label)

# Полная перезагрузка библиотеки (старт программы, добавление файла по сети)
func load_object_library() -> void:
	_apply_library(_scan_library())

# Проверка папки по запросу (кнопка «Обновить», открытие окна): если состав
# изменился — перестраиваем интерфейс, иначе ничего не трогаем (нет мерцания).
func refresh_if_changed() -> void:
	var lib = _scan_library()
	if _library_is_same(lib):
		return
	_apply_library(lib)

# Сканирует все источники (пишемую папку + res://objects) и собирает библиотеку.
# Возвращает {"map": category -> Array[String], "categories": Array[String]}.
func _scan_library() -> Dictionary:
	var tm: Dictionary = {}
	var cats: Array[String] = []
	var seen: Dictionary = {}
	# Один и тот же файл может встретиться в нескольких источниках — берём первый
	for root in NetworkManager.object_scan_roots:
		var dir = DirAccess.open(root)
		if dir:
			_scan_directory_into(dir, "", root, tm, cats, seen)
		else:
			print("Не удалось открыть папку: ", root)
	return {"map": tm, "categories": cats}

# Совпадает ли новая библиотека с текущей (по категориям и спискам файлов)
func _library_is_same(lib: Dictionary) -> bool:
	var new_map: Dictionary = lib["map"]
	var new_cats: Array[String] = lib["categories"]
	if new_cats.size() != categories.size():
		return false
	for i in new_cats.size():
		if new_cats[i] != categories[i]:
			return false
		var a: Array = new_map[new_cats[i]]
		var b: Array = object_map[categories[i]]
		if a.size() != b.size():
			return false
		for j in a.size():
			if a[j] != b[j]:
				return false
	return true

# Применяет библиотеку к интерфейсу (категории + сетка + счётчик)
func _apply_library(lib: Dictionary) -> void:
	if not grid_container:
		return
	object_map = lib["map"]
	categories = lib["categories"]
	if path_label:
		var root0: String = NetworkManager.object_scan_roots[0] if not NetworkManager.object_scan_roots.is_empty() else NetworkManager.objects_dir
	var total := 0
	var counts: Array[String] = []
	for cat in lib["categories"]:
		var n: int = lib["map"][cat].size()
		total += n
		counts.append("%s=%d" % [cat, n])
	# Выбираем категорию: текущую, если она ещё есть, иначе "Общие"/первую
	if object_map.is_empty():
		current_category = DEFAULT_CATEGORY
	elif not object_map.has(current_category):
		if object_map.has(DEFAULT_CATEGORY):
			current_category = DEFAULT_CATEGORY
		else:
			current_category = categories[0]
	_rebuild_category_bar()
	_populate_grid()
	_update_count_label()

func _update_count_label() -> void:
	var total := 0
	for arr in object_map.values():
		total += (arr as Array).size()
	var cat_parts: Array[String] = []
	for cat in categories:
		cat_parts.append("%s: %d" % [cat, object_map[cat].size()])
		

# Рекурсивный обход папки objects: подпапки — категории, файлы в корне — "Общие"
func _scan_directory_into(dir: DirAccess, prefix: String, root: String, tm: Dictionary, cats: Array[String], seen: Dictionary) -> void:
	dir.list_dir_begin()
	var file_name = dir.get_next()
	while file_name != "":
		# Пропускаем ".", ".." и скрытые файлы
		if file_name.begins_with("."):
			file_name = dir.get_next()
			continue
		var full_rel = (prefix + "/" + file_name) if prefix != "" else file_name
		if dir.current_is_dir():
			var sub = DirAccess.open(root.path_join(full_rel))
			if sub:
				_scan_directory_into(sub, full_rel, root, tm, cats, seen)
		elif file_name.get_extension().to_lower() == "png":
			_add_object_into(full_rel, tm, cats, seen)
		file_name = dir.get_next()
	dir.list_dir_end()

func _add_object_into(rel_path: String, tm: Dictionary, cats: Array[String], seen: Dictionary) -> void:
	if seen.has(rel_path):
		return
	seen[rel_path] = true
	var category = _category_of(rel_path)
	if not tm.has(category):
		tm[category] = []
		cats.append(category)
	tm[category].append(rel_path)

func _category_of(rel_path: String) -> String:
	var parts = rel_path.split("/")
	return parts[0] if parts.size() > 1 else DEFAULT_CATEGORY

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
	if not object_map.has(cat):
		return
	current_category = cat
	if category_selector:
		category_selector.selected = max(0, categories.find(cat))
	_populate_grid()

func _on_category_selected(index: int) -> void:
	if category_selector == null:
		return
	_select_category(category_selector.get_item_text(index))

func _populate_grid() -> void:
	if not grid_container:
		return
	for child in grid_container.get_children():
		child.queue_free()
	var files: Array = object_map.get(current_category, [])
	for rel in files:
		_create_object_button(rel)

func _create_object_button(rel_path: String) -> void:
	var file_path = NetworkManager.get_object_path(rel_path)
	# Загружаем изображение напрямую через Image (надежно для внешних файлов в exe)
	var image = Image.load_from_file(file_path)
	if not image:
		return
	var texture = ImageTexture.create_from_image(image)

	var btn = Button.new()
	btn.icon = texture
	btn.flat = true
	btn.expand_icon = true
	btn.custom_minimum_size = Vector2(64, 64)
	btn.tooltip_text = rel_path

	btn.pressed.connect(func():
		# Выбор в библиотеке НЕ создаёт объект сразу — включается режим размещения:
		# курсор становится полупрозрачным силуэтом объекта, а сам объект появится
		# по клику на поле — в точке клика. Повторный клик ставит ещё один экземпляр.
		# Окно библиотеки при этом НЕ закрывается: можно сразу ставить несколько
		# объектов или выбрать другой объект, не открывая библиотеку заново.
		if canvas:
			canvas.set_placing_object(rel_path)
	)
	grid_container.add_child(btn)

# Папка objects пополнилась новым файлом (объект спавнился на другом устройстве):
# перечитываем библиотеку и переключаемся на категорию нового файла
func notify_object_file_added(rel_path: String) -> void:
	load_object_library()
	var cat = _category_of(rel_path)
	if cat != current_category and object_map.has(cat):
		_select_category(cat)
