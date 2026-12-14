class_name CameraControl
extends Camera2D

@export var min_zoom: float = 0.1
@export var max_zoom: float = 3.0
@export var zoom_sensitivity: float = 0.005
@export var pan_sensitivity: float = 1.0
@export var wheel_zoom_speed: float = 0.1

var active_touches: Dictionary = {}
var last_pinch_distance: float = 0.0
var last_pinch_center: Vector2 = Vector2.ZERO
var is_dragging_mouse: bool = false

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_MIDDLE or event.button_index == MOUSE_BUTTON_RIGHT:
			is_dragging_mouse = event.pressed
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_apply_zoom(wheel_zoom_speed, get_global_mouse_position())
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_apply_zoom(-wheel_zoom_speed, get_global_mouse_position())

	if event is InputEventMouseMotion and is_dragging_mouse:
		position -= (event.relative / zoom) * pan_sensitivity

	if event is InputEventScreenTouch:
		if event.pressed:
			active_touches[event.index] = event.position
		else:
			active_touches.erase(event.index)
			if active_touches.size() < 2: last_pinch_distance = 0.0

	elif event is InputEventScreenDrag:
		active_touches[event.index] = event.position
		if active_touches.size() == 2:
			var p1 = active_touches.values()[0]
			var p2 = active_touches.values()[1]
			var current_dist = p1.distance_to(p2)
			var current_center = (p1 + p2) / 2
			
			if last_pinch_distance > 0:
				var dist_delta = current_dist - last_pinch_distance
				var zoom_delta = dist_delta * zoom_sensitivity * zoom.x
				var center_world_pos = get_canvas_transform().affine_inverse() * current_center
				_apply_zoom(zoom_delta, center_world_pos)
				
				var drag_delta = current_center - last_pinch_center
				position -= (drag_delta / zoom) * pan_sensitivity
				
			last_pinch_distance = current_dist
			last_pinch_center = current_center

func _apply_zoom(delta_amount: float, anchor_pos: Vector2) -> void:
	var old_zoom = zoom.x
	var new_zoom_val = clamp(old_zoom + delta_amount, min_zoom, max_zoom)
	if old_zoom != new_zoom_val:
		var fraction = (old_zoom / new_zoom_val) - 1.0
		position += (anchor_pos - position) * -fraction
		zoom = Vector2(new_zoom_val, new_zoom_val)
