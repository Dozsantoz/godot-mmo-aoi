## Servidor autoritativo headless por WebSocket.
##
## Uso:
##   godot --headless --path . -s res://servidor/servidor.gd -- --formato=bin --aoi=1 --freq=1 --delta=1 --lote=1
##
## Cada otimização é uma flag independente, para medir uma de cada vez na mesma cena:
##   --formato=json|bin   serialização do estado
##   --lote=0|1           1 mensagem por cliente por tick, ou 1 mensagem por entidade
##   --aoi=0|1            área de interesse por grade espacial (raio --raio)
##   --freq=0|1           frequência de atualização por distância (perto: todo tick; médio: 1/2; longe: 1/4)
##   --delta=0|1          só envia entidade que mudou desde o último envio àquele cliente (+ lista de saídas)
##   --canal=0|1          AOI por canal de célula: o conjunto visível, o delta e a serialização são feitos
##                        UMA vez por célula ocupada e o mesmo pacote vai para todos os clientes dela;
##                        quem muda de célula recebe um Retrato. Exige --aoi=1 (use --celula ~ raio/2).
##
## Métricas por segundo vão para --csv e o resumo da janela medida para <csv>.json.
extends SceneTree

const Grade = preload("res://servidor/grade.gd")
const Proto = preload("res://servidor/protocolo.gd")

const VELOCIDADE := 5.0  # m/s
const PERTO := 15.0
const MEDIO := 35.0

var cfg := {
	"porta": 9080,
	"bind": "127.0.0.1",
	"tick_hz": 20,
	"area": 150.0,
	"raio": 50.0,
	"celula": 10.0,
	"formato": "bin",
	"lote": true,
	"aoi": true,
	"freq": true,
	"delta": true,
	"canal": false,
	"duracao": 45.0,
	"aquecimento": 10.0,
	"fps": 250,
	"csv": "resultados/brutos/servidor.csv",
	"rotulo": "otimizado",
}

var tcp := TCPServer.new()
var pendentes: Array = []  # WebSocketPeer em handshake
var clientes: Array = []  # Dictionary por cliente conectado

var px := PackedFloat32Array()
var py := PackedFloat32Array()
var vx := PackedFloat32Array()
var vy := PackedFloat32Array()
var ativos := PackedInt32Array()
var proximo_id := 0

var grade
var vizinhanca: Array = []  # deslocamentos de célula cobertos pelo raio (modo canal)
var canais: Dictionary = {}  # Vector2i -> {"conhecidos": {}, "ultimo_tick": int}
var tick := 0
var inicio_us := 0
var proximo_tick_us := 0
var passo_us := 0

# Métricas do segundo corrente
var seg_idx := -1
var seg_ticks := PackedFloat32Array()
var seg_bytes := 0
var seg_msgs := 0
var seg_ocupado_us := 0
var seg_falhas := 0
# Métricas da janela medida (depois do aquecimento)
var jan_ticks := PackedFloat32Array()
var jan_linhas: Array = []
var jan_visiveis := 0
var jan_amostras_vis := 0
var csv: FileAccess


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if not a.begins_with("--") or not a.contains("="):
			continue
		var kv := a.substr(2).split("=", true, 1)
		var k := kv[0]
		if not cfg.has(k):
			push_error("opção desconhecida: " + k)
			continue
		var atual = cfg[k]
		match typeof(atual):
			TYPE_BOOL:
				cfg[k] = kv[1] in ["1", "true", "sim"]
			TYPE_INT:
				cfg[k] = int(kv[1])
			TYPE_FLOAT:
				cfg[k] = float(kv[1])
			_:
				cfg[k] = kv[1]
	Engine.max_fps = cfg.fps
	grade = Grade.new(cfg.celula)
	var r := int(ceil(cfg.raio / cfg.celula))
	for ox in range(-r, r + 1):
		for oy in range(-r, r + 1):
			if (ox * ox + oy * oy) * cfg.celula * cfg.celula <= cfg.raio * cfg.raio:
				vizinhanca.append(Vector2i(ox, oy))
	passo_us = int(1_000_000 / cfg.tick_hz)
	var erro := tcp.listen(cfg.porta, cfg.bind)
	if erro != OK:
		push_error("não consegui ouvir na porta %d" % cfg.porta)
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute(cfg.csv.get_base_dir())
	csv = FileAccess.open(cfg.csv, FileAccess.WRITE)
	csv.store_line("seg,jogadores,ticks,tick_p50_ms,tick_p95_ms,tick_p99_ms,tick_max_ms,bytes_s,msgs_s,carga_pct,falhas_envio")
	inicio_us = Time.get_ticks_usec()
	proximo_tick_us = inicio_us + passo_us
	print("servidor [%s] ouvindo em %s:%d  %s" % [cfg.rotulo, cfg.bind, cfg.porta, JSON.stringify(cfg)])


func _process(_delta: float) -> bool:
	var f0 := Time.get_ticks_usec()
	_aceitar()
	_ler_clientes()
	var agora := Time.get_ticks_usec()
	if agora >= proximo_tick_us:
		_executar_tick()
		proximo_tick_us += passo_us
		if Time.get_ticks_usec() > proximo_tick_us:
			# Atrasado: não tenta "recuperar" ticks perdidos, só registra a taxa real.
			proximo_tick_us = Time.get_ticks_usec() + passo_us
	var f1 := Time.get_ticks_usec()
	seg_ocupado_us += f1 - f0
	var s := int((f1 - inicio_us) / 1_000_000)
	if s != seg_idx:
		if seg_idx >= 0:
			_fechar_segundo()
		seg_idx = s
	if (f1 - inicio_us) / 1_000_000.0 >= cfg.duracao:
		_encerrar()
		return true
	return false


func _aceitar() -> void:
	while tcp.is_connection_available():
		var conn := tcp.take_connection()
		var ws := WebSocketPeer.new()
		ws.outbound_buffer_size = 1 << 22
		ws.inbound_buffer_size = 1 << 16
		ws.max_queued_packets = 1 << 16
		ws.accept_stream(conn)
		pendentes.append(ws)
	var i := pendentes.size() - 1
	while i >= 0:
		var ws: WebSocketPeer = pendentes[i]
		ws.poll()
		var st := ws.get_ready_state()
		if st == WebSocketPeer.STATE_OPEN:
			pendentes.remove_at(i)
			_novo_jogador(ws)
		elif st == WebSocketPeer.STATE_CLOSED:
			pendentes.remove_at(i)
		i -= 1


func _novo_jogador(ws: WebSocketPeer) -> void:
	var id := proximo_id
	proximo_id += 1
	if id >= px.size():
		var n := maxi(64, px.size() * 2)
		px.resize(n)
		py.resize(n)
		vx.resize(n)
		vy.resize(n)
	px[id] = randf() * cfg.area
	py[id] = randf() * cfg.area
	vx[id] = 0.0
	vy[id] = 0.0
	ativos.append(id)
	clientes.append({"ws": ws, "id": id, "conhecidos": {}, "celula": null})
	ws.put_packet(Proto.boas_vindas(id))


func _ler_clientes() -> void:
	var i := clientes.size() - 1
	while i >= 0:
		var c: Dictionary = clientes[i]
		var ws: WebSocketPeer = c.ws
		ws.poll()
		if ws.get_ready_state() == WebSocketPeer.STATE_CLOSED:
			_remover(i)
		else:
			while ws.get_available_packet_count() > 0:
				var p := ws.get_packet()
				if p.size() == 3 and p.decode_u8(0) == Proto.TIPO_ENTRADA:
					var d := Vector2(p.decode_s8(1), p.decode_s8(2)) / 127.0
					if d.length() > 1.0:
						d = d.normalized()
					vx[c.id] = d.x * VELOCIDADE
					vy[c.id] = d.y * VELOCIDADE
		i -= 1


func _remover(i: int) -> void:
	var id: int = clientes[i].id
	clientes.remove_at(i)
	var j := ativos.find(id)
	if j >= 0:
		ativos.remove_at(j)
	for c in clientes:
		c.conhecidos.erase(id)


func _simular(dt: float) -> void:
	var area: float = cfg.area
	for id in ativos:
		var x := px[id] + vx[id] * dt
		var y := py[id] + vy[id] * dt
		if x < 0.0 or x > area:
			vx[id] = -vx[id]
			x = clampf(x, 0.0, area)
		if y < 0.0 or y > area:
			vy[id] = -vy[id]
			y = clampf(y, 0.0, area)
		px[id] = x
		py[id] = y


func _executar_tick() -> void:
	var t0 := Time.get_ticks_usec()
	tick += 1
	_simular(1.0 / cfg.tick_hz)
	var difusao: bool = not cfg.aoi and not cfg.freq and not cfg.delta
	if difusao:
		_enviar_difusao()
	else:
		if cfg.aoi:
			grade.reconstruir(ativos, px, py)
		if cfg.aoi and cfg.canal:
			_enviar_por_canal()
		else:
			for c in clientes:
				_enviar_para(c)
	var ms := (Time.get_ticks_usec() - t0) / 1000.0
	seg_ticks.append(ms)
	if _medindo():
		jan_ticks.append(ms)


## Sem AOI, sem frequência e sem delta todo cliente recebe o mesmo estado:
## serializa uma vez e manda para todos (O(n) para montar, O(n²) bytes no fio).
func _enviar_difusao() -> void:
	var removidos := PackedInt32Array()
	var payloads: Array = []
	if cfg.lote:
		payloads.append(_serializar(ativos, removidos))
	else:
		for id in ativos:
			payloads.append(_serializar(PackedInt32Array([id]), removidos))
	for c in clientes:
		for p in payloads:
			_enviar(c.ws, p)
	if _medindo():
		jan_visiveis += ativos.size() * clientes.size()
		jan_amostras_vis += clientes.size()


## AOI por canal de célula: em vez de N consultas e N serializações por tick
## (uma por cliente), faz uma por célula ocupada. Com 300 jogadores em 36 células
## isso troca ~300 consultas por ~36. A distância usada na frequência é a do
## centro da célula, e o conjunto visível é o disco de células dentro do raio.
func _enviar_por_canal() -> void:
	var tam: float = cfg.celula
	var por_celula: Dictionary = {}
	for c in clientes:
		var cel := Vector2i(int(px[c.id] / tam), int(py[c.id] / tam))
		var lista = por_celula.get(cel)
		if lista == null:
			por_celula[cel] = [c]
		else:
			lista.append(c)
	for cel in por_celula:
		var ch = canais.get(cel)
		if ch == null:
			ch = {"conhecidos": {}, "ultimo_tick": -1}
			canais[cel] = ch
		var conhecidos: Dictionary = ch.conhecidos
		if ch.ultimo_tick != tick - 1:
			conhecidos.clear()  # canal ficou vazio: recomeça do zero
		ch.ultimo_tick = tick
		var visiveis := PackedInt32Array()
		for off in vizinhanca:
			var l = grade.celulas.get(cel + off)
			if l != null:
				visiveis.append_array(PackedInt32Array(l))
		var cx: float = (cel.x + 0.5) * tam
		var cy: float = (cel.y + 0.5) * tam
		var membros := {}
		var atualizar := PackedInt32Array()
		for o in visiveis:
			membros[o] = true
			var conhecido := conhecidos.has(o)
			if cfg.freq and conhecido:
				var ddx: float = px[o] - cx
				var ddy: float = py[o] - cy
				var d2: float = ddx * ddx + ddy * ddy
				var k := 1 if d2 < PERTO * PERTO else (2 if d2 < MEDIO * MEDIO else 4)
				if (tick + o) % k != 0:
					continue
			if cfg.delta:
				var q := (Proto.quantizar(px[o]) << 16) | (Proto.quantizar(py[o]) & 0xFFFF)
				if conhecidos.get(o, -1) == q:
					continue
				conhecidos[o] = q
			else:
				conhecidos[o] = 0
			atualizar.append(o)
		var removidos := PackedInt32Array()
		for o in conhecidos.keys():
			if not membros.has(o):
				removidos.append(o)
		for o in removidos:
			conhecidos.erase(o)
		var pacote = null
		if not atualizar.is_empty() or not removidos.is_empty():
			pacote = _serializar(atualizar, removidos)
		var retrato = null
		for c in por_celula[cel]:
			if c.celula != cel:
				c.celula = cel
				if retrato == null:
					retrato = Proto.estado_bin(tick, visiveis, px, py, PackedInt32Array(), Proto.TIPO_RETRATO)
				_enviar(c.ws, retrato)
			elif pacote != null:
				_enviar(c.ws, pacote)
		if _medindo():
			jan_visiveis += visiveis.size() * por_celula[cel].size()
			jan_amostras_vis += por_celula[cel].size()


func _enviar_para(c: Dictionary) -> void:
	var eu: int = c.id
	var visiveis: Array
	if cfg.aoi:
		visiveis = grade.vizinhos(px[eu], py[eu], cfg.raio, px, py)
	else:
		visiveis = Array(ativos)
	var conhecidos: Dictionary = c.conhecidos
	var membros := {}
	var atualizar := PackedInt32Array()
	var x0 := px[eu]
	var y0 := py[eu]
	for o in visiveis:
		if cfg.delta:
			membros[o] = true
		var conhecido: bool = cfg.delta and conhecidos.has(o)
		if cfg.freq and o != eu and (conhecido or not cfg.delta):
			var ddx := px[o] - x0
			var ddy := py[o] - y0
			var d2 := ddx * ddx + ddy * ddy
			var k := 1 if d2 < PERTO * PERTO else (2 if d2 < MEDIO * MEDIO else 4)
			if (tick + o) % k != 0:
				continue
		if cfg.delta:
			var q := (Proto.quantizar(px[o]) << 16) | (Proto.quantizar(py[o]) & 0xFFFF)
			if conhecidos.get(o, -1) == q:
				continue
			conhecidos[o] = q
		atualizar.append(o)
	var removidos := PackedInt32Array()
	if cfg.delta:
		for o in conhecidos.keys():
			if not membros.has(o):
				removidos.append(o)
		for o in removidos:
			conhecidos.erase(o)
	if _medindo():
		jan_visiveis += visiveis.size()
		jan_amostras_vis += 1
	if atualizar.is_empty() and removidos.is_empty():
		return
	if cfg.lote:
		_enviar(c.ws, _serializar(atualizar, removidos))
	else:
		for o in atualizar:
			_enviar(c.ws, _serializar(PackedInt32Array([o]), PackedInt32Array()))
		if not removidos.is_empty():
			_enviar(c.ws, _serializar(PackedInt32Array(), removidos))


func _serializar(ids: PackedInt32Array, removidos: PackedInt32Array):
	if cfg.formato == "json":
		return Proto.estado_json(tick, ids, px, py, removidos)
	return Proto.estado_bin(tick, ids, px, py, removidos)


func _enviar(ws: WebSocketPeer, payload) -> void:
	var erro: int
	var n: int
	if payload is String:
		erro = ws.send_text(payload)
		n = payload.length()  # JSON gerado é ASCII
	else:
		erro = ws.put_packet(payload)
		n = payload.size()
	if erro != OK:
		seg_falhas += 1
		return
	seg_bytes += n + Proto.cabecalho_ws(n)
	seg_msgs += 1


func _medindo() -> bool:
	return (Time.get_ticks_usec() - inicio_us) / 1_000_000.0 >= cfg.aquecimento


static func _percentil(v: PackedFloat32Array, p: float) -> float:
	if v.is_empty():
		return 0.0
	var s := v.duplicate()
	s.sort()
	return s[clampi(int(ceil(p / 100.0 * s.size())) - 1, 0, s.size() - 1)]


func _fechar_segundo() -> void:
	var linha := {
		"seg": seg_idx,
		"jogadores": clientes.size(),
		"ticks": seg_ticks.size(),
		"tick_p50_ms": _percentil(seg_ticks, 50),
		"tick_p95_ms": _percentil(seg_ticks, 95),
		"tick_p99_ms": _percentil(seg_ticks, 99),
		"tick_max_ms": _percentil(seg_ticks, 100),
		"bytes_s": seg_bytes,
		"msgs_s": seg_msgs,
		"carga_pct": seg_ocupado_us / 10_000.0,
		"falhas_envio": seg_falhas,
	}
	csv.store_line("%d,%d,%d,%.3f,%.3f,%.3f,%.3f,%d,%d,%.1f,%d" % [
		linha.seg, linha.jogadores, linha.ticks, linha.tick_p50_ms, linha.tick_p95_ms,
		linha.tick_p99_ms, linha.tick_max_ms, linha.bytes_s, linha.msgs_s, linha.carga_pct, linha.falhas_envio])
	csv.flush()
	if seg_idx >= cfg.aquecimento:
		jan_linhas.append(linha)
	seg_ticks = PackedFloat32Array()
	seg_bytes = 0
	seg_msgs = 0
	seg_ocupado_us = 0
	seg_falhas = 0


func _media(campo: String) -> float:
	if jan_linhas.is_empty():
		return 0.0
	var soma := 0.0
	for l in jan_linhas:
		soma += float(l[campo])
	return soma / jan_linhas.size()


func _encerrar() -> void:
	var jogadores := _media("jogadores")
	var bytes_s := _media("bytes_s")
	var resumo := {
		"rotulo": cfg.rotulo,
		"cfg": cfg,
		"segundos_medidos": jan_linhas.size(),
		"jogadores": jogadores,
		"ticks_por_s": _media("ticks"),
		"tick_p50_ms": _percentil(jan_ticks, 50),
		"tick_p95_ms": _percentil(jan_ticks, 95),
		"tick_p99_ms": _percentil(jan_ticks, 99),
		"tick_max_ms": _percentil(jan_ticks, 100),
		"bytes_s": bytes_s,
		"kbit_s_por_cliente": (bytes_s * 8.0 / 1000.0 / jogadores) if jogadores > 0 else 0.0,
		"msgs_s": _media("msgs_s"),
		"carga_pct": _media("carga_pct"),
		"falhas_envio": _media("falhas_envio"),
		"visiveis_por_cliente": (float(jan_visiveis) / jan_amostras_vis) if jan_amostras_vis > 0 else 0.0,
		"godot": Engine.get_version_info().string,
	}
	var f := FileAccess.open(cfg.csv + ".json", FileAccess.WRITE)
	f.store_string(JSON.stringify(resumo, "  "))
	f.close()
	csv.close()
	print("resumo [%s]: %s" % [cfg.rotulo, JSON.stringify(resumo)])
	for c in clientes:
		c.ws.close()
	tcp.stop()
