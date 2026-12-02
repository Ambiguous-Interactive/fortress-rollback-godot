extends Node

const Host = preload("res://spectator_browser_host.gd")
const Remote = preload("res://spectator_browser_remote.gd")
const Replacement = preload("res://spectator_browser_replacement.gd")
const Viewer = preload("res://spectator_browser_viewer.gd")


func _ready() -> void:
	var role: String = JavaScriptBridge.eval("window.fortressSpectatorRuntime.role")
	match role:
		"host":
			add_child(Host.new())
		"remote", "departing":
			add_child(Remote.new())
		"viewer":
			add_child(Viewer.new())
		"replacement":
			add_child(Replacement.new())
