## Grade espacial uniforme para consulta de área de interesse (AOI).
##
## Reconstruída a cada tick: com algumas centenas de entidades isso custa O(n)
## e evita manter remoção/inserção incremental. A consulta varre só as células
## que tocam o quadrado do raio, então o custo por cliente é proporcional à
## densidade local, e não ao total de jogadores no servidor.
extends RefCounted

var tamanho_celula: float
var celulas: Dictionary = {}  # Vector2i -> Array[int] (ids)


func _init(tamanho: float) -> void:
	tamanho_celula = tamanho


func reconstruir(ids: PackedInt32Array, px: PackedFloat32Array, py: PackedFloat32Array) -> void:
	celulas.clear()
	for id in ids:
		var c := Vector2i(int(px[id] / tamanho_celula), int(py[id] / tamanho_celula))
		var lista = celulas.get(c)
		if lista == null:
			celulas[c] = [id]
		else:
			lista.append(id)


## Devolve os ids dentro do raio (distância euclidiana) em torno de (x, y).
func vizinhos(x: float, y: float, raio: float, px: PackedFloat32Array, py: PackedFloat32Array) -> Array:
	var saida: Array = []
	var r2 := raio * raio
	var c0x := int((x - raio) / tamanho_celula)
	var c1x := int((x + raio) / tamanho_celula)
	var c0y := int((y - raio) / tamanho_celula)
	var c1y := int((y + raio) / tamanho_celula)
	for cx in range(c0x, c1x + 1):
		for cy in range(c0y, c1y + 1):
			var lista = celulas.get(Vector2i(cx, cy))
			if lista == null:
				continue
			for id in lista:
				var ddx: float = px[id] - x
				var ddy: float = py[id] - y
				if ddx * ddx + ddy * ddy <= r2:
					saida.append(id)
	return saida
