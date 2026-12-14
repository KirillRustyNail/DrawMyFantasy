class_name BrushUI
extends Node

@export var canvas: DrawingCanvas
@export var camera: Camera2D
@export var brush_btn: Button
@export var eraser_btn: Button
@export var color_picker: ColorPickerButton
@export var brush_win: Control
@export var eraser_win: Control
@export var add_token_btn: Button
@export var reset_camera_btn: Button

@export var brush_size_slider: HSlider
@export var eraser_size_slider: HSlider

func _ready() -> void:
	if not camera:
		camera = get_node_or_null("../../Camera2D") as Camera2D

	if brush_btn:
		brush_btn.toggle_mode = true
		brush_btn.pressed.connect(func():
			if canvas: canvas.set_tool_mode(DrawingCanvas.ToolMode.BRUSH)
			_update_visibility()
		)
		
	if eraser_btn:
		eraser_btn.toggle_mode = true
		eraser_btn.pressed.connect(func():
			if canvas: canvas.set_tool_mode(DrawingCanvas.ToolMode.ERASER)
			_update_visibility()
		)

	if color_picker and canvas:
		color_picker.color = canvas.brush_color
		color_picker.color_changed.connect(func(col): canvas.set_brush_color(col))

	if brush_size_slider and canvas:
		brush_size_slider.value_changed.connect(func(val): canvas.set_brush_width(val))
		brush_size_slider.value = canvas.brush_width

	# «Рисование по клеткам»: чекбокс в окне настроек кисти. Точки штриха прижимаются
	# к граням клеток сетки — получаются ровные линии по границам клеток.
	if brush_win:
		var vbox = brush_win.get_node_or_null("VBox")
		if vbox:
			var snap_check = CheckBox.new()
			snap_check.name = "SnapToCellsCheck"
			snap_check.text = "По клеткам"
			snap_check.tooltip_text = "Прижимать штрих к граням клеток сетки (ровные линии по границам клеток)"
			snap_check.toggled.connect(func(on: bool):
				if canvas: canvas.set_snap_to_cells(on)
			)
			vbox.add_child(snap_check)
			if canvas:
				snap_check.button_pressed = canvas.snap_to_cells

			# «Замкнутый контур»: клики ставят вершины (снэп к узлам сетки),
			# по замыкании область заливается цветом кисти
			var contour_check = CheckBox.new()
			contour_check.name = "ContourCheck"
			contour_check.text = "Контур"
			contour_check.tooltip_text = "Замкнутый контур: клики ставят вершины по узлам сетки, замыкание — клик у первой вершины или Enter, область заливается цветом кисти"
			contour_check.toggled.connect(func(on: bool):
				if canvas: canvas.set_contour_mode(on)
			)
			vbox.add_child(contour_check)
			if canvas:
				contour_check.button_pressed = canvas.contour_mode

	if eraser_size_slider and canvas:
		eraser_size_slider.value_changed.connect(func(val): canvas.set_eraser_width(val))
		eraser_size_slider.value = canvas.eraser_width

	if reset_camera_btn and camera:
		reset_camera_btn.pressed.connect(func():
			if camera.has_method("reset_camera"):
				camera.reset_camera()
			else:
				camera.position = Vector2.ZERO
				camera.zoom = Vector2.ONE
		)

	_update_visibility()

func _update_visibility() -> void:
	var mode: int = canvas.current_mode if canvas else DrawingCanvas.ToolMode.BRUSH
	var is_brush: bool = mode == DrawingCanvas.ToolMode.BRUSH
	var is_eraser: bool = mode == DrawingCanvas.ToolMode.ERASER
	if brush_win: brush_win.visible = is_brush
	if eraser_win: eraser_win.visible = is_eraser
	if brush_btn: brush_btn.button_pressed = is_brush
	if eraser_btn: eraser_btn.button_pressed = is_eraser
