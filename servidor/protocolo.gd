## Protocolo de rede servidor <-> cliente.
##
## Binário (little-endian, PackedByteArray):
##   Boas-vindas   S->C  u8 tipo=0 | u16 id_do_jogador
##   Estado        S->C  u8 tipo=1 | u32 tick | u16 n | n x (u16 id, s16 x, s16 y) | u16 m | m x u16 id_removido
##   Entrada       C->S  u8 tipo=2 | s8 dir_x | s8 dir_y      (direção * 127)
##   Retrato       S->C  u8 tipo=3 | (mesmo layout do Estado) — conjunto visível completo:
##                       o cliente troca tudo o que conhece por esta lista (usado ao mudar de célula)
##
## Posições quantizadas em decímetros (s16 cobre +-3276,7 m): 6 bytes por
## entidade, contra ~25-35 bytes da mesma informação em JSON.
##
## JSON (modo de comparação, texto):
##   {"t": tick, "e": [[id, x, y], ...], "r": [ids_removidos]}
extends RefCounted

const TIPO_BOAS_VINDAS := 0
const TIPO_ESTADO := 1
const TIPO_ENTRADA := 2
const TIPO_RETRATO := 3

const ESCALA := 10.0  # 1 unidade quantizada = 0,1 m


static func quantizar(v: float) -> int:
	return clampi(int(roundf(v * ESCALA)), -32768, 32767)


static func boas_vindas(id: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(3)
	b.encode_u8(0, TIPO_BOAS_VINDAS)
	b.encode_u16(1, id)
	return b


static func estado_bin(tick: int, ids: PackedInt32Array, px: PackedFloat32Array, py: PackedFloat32Array, removidos: PackedInt32Array, tipo: int = TIPO_ESTADO) -> PackedByteArray:
	var n := ids.size()
	var m := removidos.size()
	var b := PackedByteArray()
	b.resize(7 + n * 6 + 2 + m * 2)
	b.encode_u8(0, tipo)
	b.encode_u32(1, tick)
	b.encode_u16(5, n)
	var o := 7
	for id in ids:
		b.encode_u16(o, id)
		b.encode_s16(o + 2, quantizar(px[id]))
		b.encode_s16(o + 4, quantizar(py[id]))
		o += 6
	b.encode_u16(o, m)
	o += 2
	for id in removidos:
		b.encode_u16(o, id)
		o += 2
	return b


static func estado_json(tick: int, ids: PackedInt32Array, px: PackedFloat32Array, py: PackedFloat32Array, removidos: PackedInt32Array) -> String:
	var e: Array = []
	for id in ids:
		e.append([id, px[id], py[id]])
	return JSON.stringify({"t": tick, "e": e, "r": Array(removidos)})


static func entrada(dx: float, dy: float) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(3)
	b.encode_u8(0, TIPO_ENTRADA)
	b.encode_s8(1, clampi(int(roundf(dx * 127.0)), -127, 127))
	b.encode_s8(2, clampi(int(roundf(dy * 127.0)), -127, 127))
	return b


## Tamanho do cabeçalho de quadro WebSocket servidor->cliente (sem máscara),
## para contar os bytes que de fato vão para o fio além do payload.
static func cabecalho_ws(tamanho_payload: int) -> int:
	if tamanho_payload < 126:
		return 2
	if tamanho_payload < 65536:
		return 4
	return 10
