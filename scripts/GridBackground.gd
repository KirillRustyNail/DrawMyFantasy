class_name GridBackground
extends Node2D

@export var cell_size: int = 128

@export var bg_color: Color = Color(0.15, 0.15, 0.18, 1.0):
	set(value): bg_color = value; queue_redraw()

@export var grid_color: Color = Color(0.3, 0.3, 0.3, 0.4):
	set(value): grid_color = value; queue_redraw()

@export var grid_thickness: float = 1.0:
	set(value): grid_thickness = value; queue_redraw()

func _draw() -> void:
	var camera = get_viewport().get_camera_2d()
	if not camera: return
	
	var viewport_size = get_viewport_rect().size / camera.zoom
	var cam_pos = camera.global_position

	# Базовую заливку рисует DrawBackground (слой фона), здесь — только сетка,
	# чтобы текстурный фон оставался ПОД линиями сетки.
	
	var start_x = floor((cam_pos.x - viewport_size.x / 2) / cell_size) * cell_size
	var end_x = ceil((cam_pos.x + viewport_size.x / 2) / cell_size) * cell_size
	var start_y = floor((cam_pos.y - viewport_size.y / 2) / cell_size) * cell_size
	var end_y = ceil((cam_pos.y + viewport_size.y / 2) / cell_size) * cell_size
	
	var line_width = grid_thickness / camera.zoom.x
	
	var x = start_x
	while x <= end_x:
		draw_line(Vector2(x, start_y), Vector2(x, end_y), grid_color, line_width)
		x += cell_size
		
	var y = start_y
	while y <= end_y:
		draw_line(Vector2(start_x, y), Vector2(end_x, y), grid_color, line_width)
		y += cell_size

func _process(_delta: float) -> void:
	queue_redraw()
