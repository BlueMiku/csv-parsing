class_name IzakayaLevelsProcessor
extends RefCounted

## Processor untuk IzakayaLevels CSV -> izakaya_levels.json (file baru)
## Format CSV: no, lvl, slot decor, home_lv, table_size, table_sprite,
##             gameplay setting name, operation, value, required_items
## Kolom dideteksi dari header (header-mapped).
## Output: array, satu object per baris (tanpa wrapper key), bentuknya mirip GameplayEvents.json:
##   [ { "No", "lvl", "slot_decor": [...], "home_lv", "table_size", "table_sprite",
##       "required_items": ["key_items", 30], "targets": [ { "setting", "op", "value" } ] } ]
## gameplay setting name / operation / value adalah parallel comma-separated lists
## (elemen ke-N saling berkaitan), sama seperti di GameplayEvents.
## Sel kosong -> nilai kosong sesuai tipenya: array [], string "", angka 0.
## Nilai operation ditulis apa adanya dari sheet (tidak divalidasi atau diubah).

const REQUIRED_HEADERS := ["no", "lvl", "slot decor", "home_lv", "table_size", "table_sprite", "gameplay setting name", "operation", "value", "required_items"]

var _errors: Array[String] = []


func process(csv_path: String) -> Dictionary:
	_errors.clear()

	var file := FileAccess.open(csv_path, FileAccess.READ)
	if file == null:
		return _fail("Gagal membuka file CSV: " + csv_path)

	# get_csv_line() membaca satu record utuh, termasuk sel dengan newline di dalam kutip
	var raw_headers := file.get_csv_line()
	if raw_headers.size() > 0:
		raw_headers[0] = raw_headers[0].trim_prefix("﻿")  # buang BOM jika ada

	var hmap: Dictionary = {}
	for i in range(raw_headers.size()):
		hmap[raw_headers[i].strip_edges().to_lower()] = i

	var missing: Array[String] = []
	for header in REQUIRED_HEADERS:
		if not hmap.has(header):
			missing.append(header)
	if not missing.is_empty():
		file.close()
		return _fail("Header CSV tidak sesuai — kolom tidak ditemukan: %s." % ", ".join(missing))

	var rows: Array = []
	var seen_numbers: Dictionary = {}
	var skipped := 0
	var record_num := 1  # header = baris 1, sama seperti nomor baris di sheet

	while not file.eof_reached():
		var cols := Array(file.get_csv_line())
		record_num += 1
		if _is_blank_record(cols):
			continue

		var no_cell := _str(cols, hmap, "no")
		if not no_cell.is_valid_int():
			# baris pemisah/catatan: kolom no harus integer
			if not _row_is_empty(cols):
				_errors.append("Baris %d: kolom no bukan integer ('%s'), baris dilewati." % [record_num, no_cell])
				skipped += 1
			continue

		var no := no_cell.to_int()
		if seen_numbers.has(no):
			_errors.append("Baris %d: no %d duplikat dengan baris %d." % [record_num, no, seen_numbers[no]])
		else:
			seen_numbers[no] = record_num

		# Urutan key mengikuti urutan kolom di sheet
		rows.append({
			"No": no,
			"lvl": _int(cols, hmap, "lvl", record_num),
			"slot_decor": _split_trim(_str(cols, hmap, "slot decor")),
			"home_lv": _int(cols, hmap, "home_lv", record_num),
			"table_size": _int(cols, hmap, "table_size", record_num),
			"table_sprite": _str(cols, hmap, "table_sprite"),
			"required_items": _parse_required_items(_str(cols, hmap, "required_items"), record_num),
			"targets": _parse_targets(_str(cols, hmap, "gameplay setting name"), _str(cols, hmap, "operation"), _str(cols, hmap, "value"), record_num)
		})

	file.close()

	if rows.is_empty():
		return _fail("Tidak ada baris dengan kolom no yang valid di CSV.")

	# sort_keys=false supaya urutan key mengikuti urutan kolom sheet
	var json_str := JSON.stringify(rows, "\t", false)

	return {
		"success": true,
		"json_string": json_str,
		"rows": rows,
		"rows_count": rows.size(),
		"skipped_count": skipped,
		"errors": _errors.duplicate()
	}


func process_to_file(csv_path: String, output_path: String) -> Dictionary:
	var result := process(csv_path)
	if not result.get("success", false):
		return result

	var out_file := FileAccess.open(output_path, FileAccess.WRITE)
	if out_file == null:
		return _fail("Gagal menulis file output: " + output_path)

	out_file.store_string(result["json_string"])
	out_file.close()

	result["output_path"] = output_path
	return result


func get_errors() -> Array[String]:
	return _errors


## "key_items,9901" -> ["key_items", 9901]. Elemen pertama String, sisanya int. Kosong -> [].
func _parse_required_items(raw: String, row_num: int) -> Array:
	var parts := _split_trim(raw)
	var result: Array = []
	for i in range(parts.size()):
		var part: String = parts[i]
		if i == 0:
			result.append(part)
		elif part.is_valid_int():
			result.append(part.to_int())
		else:
			_errors.append("Baris %d: elemen ke-%d pada required_items harus int, ditemukan '%s'. Memakai 0." % [row_num, i + 1, part])
			result.append(0)
	return result


## gameplay setting name / operation / value (parallel comma-lists) -> array of {setting, op, value}.
## Operation ditulis apa adanya. Operation atau value yang tidak ada -> "" atau 0, plus peringatan.
func _parse_targets(settings_raw: String, operation_raw: String, value_raw: String, row_num: int) -> Array:
	var settings := _split_trim(settings_raw)
	var operations := _split_trim(operation_raw)
	var values := _split_trim(value_raw)

	if settings.is_empty():
		if not operations.is_empty() or not values.is_empty():
			_errors.append("Baris %d: operation/value terisi tetapi gameplay setting name kosong, diabaikan." % row_num)
		return []

	if operations.size() != settings.size():
		_errors.append("Baris %d: jumlah operation (%d) tidak sama dengan jumlah gameplay setting name (%d) — operation '%s'." % [row_num, operations.size(), settings.size(), operation_raw.strip_edges()])
	if values.size() != settings.size():
		_errors.append("Baris %d: jumlah value (%d) tidak sama dengan jumlah gameplay setting name (%d)." % [row_num, values.size(), settings.size()])

	var targets: Array = []
	for i in range(settings.size()):
		var op: String = operations[i] if i < operations.size() else ""
		var value_str: String = values[i] if i < values.size() else ""
		var value = 0
		if value_str.is_valid_float():
			var f := value_str.to_float()
			value = int(f) if int(f) == f else f
		elif not value_str.is_empty():
			_errors.append("Baris %d: value tidak valid '%s' untuk setting '%s', memakai 0." % [row_num, value_str, settings[i]])
		targets.append({"setting": settings[i], "op": op, "value": value})
	return targets


## Split by comma lalu strip_edges tiap elemen, buang elemen kosong
func _split_trim(field: String) -> Array:
	var result: Array = []
	for part in str(field).split(","):
		var trimmed := str(part).strip_edges()
		if not trimmed.is_empty():
			result.append(trimmed)
	return result


# ── Column helpers ────────────────────────────────────────────────────────────

func _str(cols: Array, h: Dictionary, key: String) -> String:
	if not h.has(key):
		return ""
	var idx: int = h[key]
	if idx >= cols.size():
		return ""
	return str(cols[idx]).strip_edges()


## Angka: sel kosong -> 0 tanpa peringatan; bukan integer -> 0 plus peringatan.
func _int(cols: Array, h: Dictionary, key: String, row_num: int) -> int:
	var s := _str(cols, h, key)
	if s.is_empty():
		return 0
	if s.is_valid_int():
		return s.to_int()
	_errors.append("Baris %d: kolom %s bukan integer ('%s'), memakai 0." % [row_num, key, s])
	return 0


## Record tanpa isi sama sekali (mis. baris terakhir file).
func _is_blank_record(cols: Array) -> bool:
	return cols.is_empty() or (cols.size() == 1 and str(cols[0]).strip_edges().is_empty())


## Baris yang semua selnya kosong (baris pemisah ",,,,").
func _row_is_empty(cols: Array) -> bool:
	for col in cols:
		if not str(col).strip_edges().is_empty():
			return false
	return true


func _fail(msg: String) -> Dictionary:
	_errors.append(msg)
	return {"success": false, "errors": _errors.duplicate()}
