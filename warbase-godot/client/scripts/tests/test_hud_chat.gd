extends Node

var failures := 0

func _ready() -> void:
	call_deferred("_run")

func check(ok: bool, label: String) -> void:
	if not ok:
		failures += 1
	print("PASS: " if ok else "FAIL: ", label)

func _run() -> void:
	var hud_script = load("res://scripts/ui/HUD.gd")
	var hud = hud_script.new()
	add_child(hud)
	await get_tree().process_frame

	GameState.practice_mode = false
	GameState.selected_mode = "CONQUEST"
	GameState.username = "PilotOne"

	check(not hud.is_chat_open(), "chat starts closed")
	check(not hud._chat_input_bar.visible, "chat input bar starts hidden")
	check(not hud._chat_history_panel.visible, "empty chat history starts hidden")

	# Opening TEAM chat in CONQUEST online mode selects TEAM channel
	hud.open_chat("TEAM")
	check(hud.is_chat_open(), "open_chat opens chat")
	check(hud._chat_input_bar.visible and hud._chat_channel == "TEAM", "open_chat TEAM enables TEAM channel in CONQUEST")
	check(hud._chat_channel_btn.text == "TEAM", "channel button displays TEAM")

	# Toggling channel switches TEAM <-> ALL
	hud._toggle_chat_channel()
	check(hud._chat_channel == "ALL" and hud._chat_channel_btn.text == "ALL", "toggle switches TEAM to ALL")

	# Receiving messages populates chat history
	hud.add_chat_message("Wingman", "A", "TEAM", "Covering point B", false)
	hud.add_chat_message("Rival", "B", "ALL", "Good shot", false)
	check(hud._chat_entries.size() == 2, "chat feed tracks received entries")
	check(hud._chat_history_panel.visible, "chat history panel becomes visible after messages arrive")

	# Submitting a valid line closes chat and emits chat_submitted(text, channel)
	var submitted := []
	hud.chat_submitted.connect(func(text: String, channel: String) -> void:
		submitted.append({"text": text, "channel": channel})
	)
	hud._on_chat_line_submitted("  On\nmy way  ")
	check(not hud.is_chat_open(), "submitting closes chat bar")
	check(submitted.size() == 1 and submitted[0]["text"] == "On my way" and submitted[0]["channel"] == "ALL", "submitting emits sanitized text and active channel")

	# Esc closes chat and emits chat_closed
	var closed_count := [0]
	hud.chat_closed.connect(func() -> void: closed_count[0] += 1)
	hud.open_chat("ALL")
	var esc := InputEventKey.new()
	esc.pressed = true
	esc.keycode = KEY_ESCAPE
	esc.physical_keycode = KEY_ESCAPE
	hud._on_chat_input_gui_input(esc)
	check(not hud.is_chat_open() and closed_count[0] == 1, "Esc key closes open chat cleanly")

	# FFA / Practice mode locks channel back to ALL
	GameState.selected_mode = "FFA"
	hud.open_chat("TEAM")
	check(hud._chat_channel == "ALL", "FFA mode forces ALL chat channel")

	# Historical chat message replay from ColyseusNetwork emits chat_received quietly
	var net = load("res://scripts/net/ColyseusNetwork.gd").new()
	add_child(net)
	await get_tree().process_frame
	var net_msgs := []
	net.chat_received.connect(func(sender: String, team: String, channel: String, text: String, historical: bool) -> void:
		net_msgs.append({"sender": sender, "team": team, "channel": channel, "text": text, "historical": historical})
	)
	net._emit_chat_entry({"sender": "Wingman", "team": "A", "channel": "TEAM", "text": "Ready"}, true)
	net._emit_chat_entry({"sender": "", "team": "A", "channel": "ALL", "text": "Ignored"}, false)
	check(net_msgs.size() == 1 and net_msgs[0]["historical"] == true and net_msgs[0]["sender"] == "Wingman", "network chat helper validates and forwards chat entries")

	hud.clear_chat()
	check(hud._chat_entries.is_empty() and not hud._chat_history_panel.visible, "clear_chat removes entries and hides history")

	remove_child(net)
	net.free()
	remove_child(hud)
	hud.free()
	await get_tree().process_frame
	print("HUD_CHAT_TEST failures=%d" % failures)
	get_tree().quit(failures)
