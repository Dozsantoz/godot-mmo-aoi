## Gerador de carga: N clientes WebSocket headless num único processo.
##
## Uso:
##   godot --headless --path . -s res://bots/bots.gd -- --n=300 --duracao=50 --parados=0.3
##
## Cada bot conecta (em rampa), recebe o id e, se não estiver "parado", anda numa
## direção aleatória trocando de rumo a cada 1-3 s e mandando a entrada a 10 Hz.
## Os bots só contam bytes e mensagens recebidos; o bot 0 decodifica os pacotes
## para conferir que o protocolo está íntegro.
extends SceneTree

const Proto = preload("res://servidor/protocolo.gd")

var cfg := {
	"n": 300,
	"host": "127.0.0.1",
	"porta": 9080,
	"duracao": 50.0,
	"rampa": 3.0,
	"parados": 0.3,
	"envio_hz": 10.0,
	"semente": 42,
	"fps": 200,
}

var bots: Array = []
var inicio_us := 0
var bytes_rx := 0
var msgs_rx := 0
var conferidos := 0
var invalidos := 0


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if not a.begins_with("--") or not a.contains("="):
			continue
		var kv := a.substr(2).split("=", true, 1)
		if not cfg.has(kv[0]):
			continue
		match typeof(cfg[kv[0]]):
			TYPE_INT:
				cfg[kv[0]] = int(kv[1])
			TYPE_FLOAT:
				cfg[kv[0]] = float(kv[1])
			_:
				cfg[kv[0]] = kv[1]
	seed(cfg.semente)
	Engine.max_fps = cfg.fps
	for i in cfg.n:
		bots.append({
			"ws": null,
			"conectar_em": cfg.rampa * i / maxf(1.0, cfg.n),
			"parado": randf() < cfg.parados,
			"dir": Vector2.ZERO,
			"troca_em": 0.0,
			"envio_em": 0.0,
			"aberto": false,
		})
	inicio_us = Time.get_ticks_usec()


func _process(_delta: float) -> bool:
	var t := (Time.get_ticks_usec() - inicio_us) / 1_000_000.0
	for i in bots.size():
		var b: Dictionary = bots[i]
		if b.ws == null:
			if t >= b.conectar_em:
				var ws := WebSocketPeer.new()
				ws.inbound_buffer_size = 1 << 22
				ws.max_queued_packets = 1 << 16
				ws.connect_to_url("ws://%s:%d" % [cfg.host, cfg.porta])
				b.ws = ws
			continue
		var ws: WebSocketPeer = b.ws
		ws.poll()
		if ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
			continue
		while ws.get_available_packet_count() > 0:
			var p := ws.get_packet()
			bytes_rx += p.size()
			msgs_rx += 1
			if i == 0:
				_conferir(p, ws.was_string_packet())
		if not b.aberto:
			b.aberto = true
			ws.put_packet(Proto.entrada(0, 0))
		if b.parado:
			continue
		if t >= b.troca_em:
			b.dir = Vector2.from_angle(randf() * TAU)
			b.troca_em = t + randf_range(1.0, 3.0)
		if t >= b.envio_em:
			ws.put_packet(Proto.entrada(b.dir.x, b.dir.y))
			b.envio_em = t + 1.0 / cfg.envio_hz
	if t >= cfg.duracao:
		var abertos := 0
		for b in bots:
			if b.aberto:
				abertos += 1
		print("bots: %s" % JSON.stringify({
			"bots": cfg.n, "conectados": abertos, "bytes_rx": bytes_rx, "msgs_rx": msgs_rx,
			"pacotes_conferidos": conferidos, "pacotes_invalidos": invalidos,
		}))
		return true
	return false


func _conferir(p: PackedByteArray, texto: bool) -> void:
	if texto:
		var d = JSON.parse_string(p.get_string_from_utf8())
		if d is Dictionary and d.has("t") and d.has("e"):
			conferidos += 1
		else:
			invalidos += 1
		return
	if p.size() < 1:
		invalidos += 1
		return
	match p.decode_u8(0):
		Proto.TIPO_BOAS_VINDAS:
			conferidos += 1 if p.size() == 3 else 0
		Proto.TIPO_ESTADO, Proto.TIPO_RETRATO:
			var n := p.decode_u16(5)
			var m := p.decode_u16(7 + n * 6)
			if p.size() == 7 + n * 6 + 2 + m * 2:
				conferidos += 1
			else:
				invalidos += 1
		_:
			invalidos += 1
