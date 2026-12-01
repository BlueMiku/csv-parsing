class_name ShopSetsProcessor
extends RefCounted

## Processor untuk ShopSet CSV
## Kolom dideteksi dari header (header-mapped), bukan posisi tetap, jadi menambah
## kolom di sheet tidak menggeser data. Kolom available_days dan required_story
## opsional (sheet versi lama tidak punya).
## Format output:
##   { "set_name": { "available_days": [...], "required_story": "...",
##                   "item_list": { "shop": [...], "exchange": [...] } } }
## - set_name selalu huruf kecil (game mencari shop lewat shop_name.to_lower())
## - available_days diambil dari baris pertama set; kosong/tidak ada -> semua hari
## - required_story hanya ditulis jika set punya nilai
## Setiap item adalah tuple: [category, product_id, sale_price, requirement]

const REQUIRED_HEADERS := ["set_shop_name", "product name", "product_category", "product_id", "sale_price", "transaction_type", "product_requirement"]
const ALL_DAYS := [0, 1, 2, 3, 4, 5, 6]

var _errors: Array[String] = []


func process(csv_path: String) -> Dictionary:
	_errors.clear()

	var file := FileAccess.open(csv_path, FileAccess.READ)
	if file == null:
		return _fail("Gagal membuka file CSV: " + csv_path)

	# get_csv_line() membaca satu record utuh (kutip, koma, dan newline di dalam kutip)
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

	var result: Dictionary = {}
	var current_set := ""
	var has_data := false
	var record_num := 1  # header = baris 1, sama seperti nomor baris di sheet

	while not file.eof_reached():
		var cols := Array(file.get_csv_line())
		record_num += 1
		if _is_blank_record(cols):
			continue
		has_data = true

		var set_name := _str(cols, hmap, "set_shop_name")
		if not set_name.is_empty():
			current_set = set_name.to_lower()
			if not result.has(current_set):
				result[current_set] = _new_set(cols, hmap, current_set, record_num)

		if current_set.is_empty():
			continue

		# Skip baris tanpa nama produk DAN tanpa product_id
		var name_s := _str(cols, hmap, "product name")
		var pid_s := _str(cols, hmap, "product_id")
		if name_s.is_empty() and pid_s.is_empty():
			continue

		var category := _str(cols, hmap, "product_category")
		if category == "Drinks":
			category = "Beverages"
		var category_val = category if not category.is_empty() else null

		var product_id = null
		if pid_s.is_valid_int():
			product_id = pid_s.to_int()
		elif not pid_s.is_empty():
			_errors.append("Baris %d: product_id '%s' untuk '%s' (set %s) bukan integer, memakai null." % [record_num, pid_s, name_s, current_set])

		var sale_price_s := _str(cols, hmap, "sale_price")
		var sale_price := 0
		if sale_price_s.is_valid_int():
			sale_price = sale_price_s.to_int()
		elif not sale_price_s.is_empty():
			_errors.append("Baris %d: sale_price '%s' untuk '%s' (set %s) bukan integer, memakai 0." % [record_num, sale_price_s, name_s, current_set])

		var tx_type := _str(cols, hmap, "transaction_type")
		if tx_type.is_empty():
			tx_type = "shop"
		elif tx_type != "shop" and tx_type != "exchange":
			_errors.append("Baris %d: transaction_type '%s' untuk '%s' (set %s) tidak dikenal, dianggap 'shop'." % [record_num, tx_type, name_s, current_set])

		var req_s := _str(cols, hmap, "product_requirement")
		var requirement = req_s if not req_s.is_empty() else null

		var item = [category_val, product_id, sale_price, requirement]

		if tx_type == "exchange":
			result[current_set]["item_list"]["exchange"].append(item)
		else:
			result[current_set]["item_list"]["shop"].append(item)

	file.close()

	if not has_data:
		return _fail("CSV tidak memiliki cukup baris.")

	var json_str := _stringify_shopset(result)

	return {
		"success": true,
		"json_string": json_str,
		"sets": result,
		"sets_count": result.size(),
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


## Buat entri set baru dari baris pertamanya (available_days dan required_story).
func _new_set(cols: Array, hmap: Dictionary, set_key: String, row_num: int) -> Dictionary:
	var entry := {
		"available_days": _parse_days(_str(cols, hmap, "available_days"), set_key, row_num),
		"item_list": { "shop": [], "exchange": [] }
	}
	var story := _str(cols, hmap, "required_story")
	if not story.is_empty():
		entry["required_story"] = story
	return entry


## "0,1,2,3,4" -> [0, 1, 2, 3, 4]. Kosong -> semua hari. Hari harus 0-6 (0 = Minggu).
func _parse_days(raw: String, set_key: String, row_num: int) -> Array:
	if raw.is_empty():
		return ALL_DAYS.duplicate()

	var days: Array = []
	for part in raw.split(","):
		var token := part.strip_edges()
		if token.is_empty():
			continue
		if token.is_valid_int() and token.to_int() >= 0 and token.to_int() <= 6:
			if token.to_int() not in days:
				days.append(token.to_int())
		else:
			_errors.append("Baris %d: available_days '%s' untuk set %s berisi nilai tidak valid '%s' (harus 0-6), dilewati." % [row_num, raw, set_key, token])

	if days.is_empty():
		_errors.append("Baris %d: available_days untuk set %s tidak punya hari yang valid, memakai semua hari." % [row_num, set_key])
		return ALL_DAYS.duplicate()
	return days


# ── Custom JSON stringifier ───────────────────────────────────────────────────
# Item tuples dan available_days tetap satu baris untuk keterbacaan.

func _stringify_shopset(data: Dictionary) -> String:
	var lines: PackedStringArray = []
	lines.append("{")
	var set_names := data.keys()
	for si in range(set_names.size()):
		var sname: String = set_names[si]
		var sdata: Dictionary = data[sname]
		var set_comma := "," if si < set_names.size() - 1 else ""

		lines.append('\t%s:' % JSON.stringify(sname))
		lines.append("\t{")

		var days: Array = sdata["available_days"]
		var days_parts: PackedStringArray = []
		for d in days:
			days_parts.append(str(d))
		lines.append('\t\t"available_days": [%s],' % ",".join(days_parts))

		if sdata.has("required_story"):
			lines.append('\t\t"required_story": %s,' % JSON.stringify(sdata["required_story"]))

		lines.append('\t\t"item_list":')
		lines.append("\t\t{")
		var item_list: Dictionary = sdata["item_list"]
		var tx_keys := ["shop", "exchange"]
		for ti in range(tx_keys.size()):
			var tx: String = tx_keys[ti]
			var items: Array = item_list[tx]
			var tx_comma := "," if ti < tx_keys.size() - 1 else ""
			if items.is_empty():
				lines.append('\t\t\t"%s": []%s' % [tx, tx_comma])
			else:
				lines.append('\t\t\t"%s":' % tx)
				lines.append("\t\t\t[")
				for ii in range(items.size()):
					var item_comma := "," if ii < items.size() - 1 else ""
					lines.append("\t\t\t\t%s%s" % [_item_to_str(items[ii]), item_comma])
				lines.append("\t\t\t]%s" % tx_comma)
		lines.append("\t\t}")

		lines.append("\t}%s" % set_comma)
	lines.append("}")
	return "\n".join(lines)


func _item_to_str(item: Array) -> String:
	var parts: PackedStringArray = []
	for v in item:
		if v == null:
			parts.append("null")
		elif typeof(v) == TYPE_STRING:
			parts.append(JSON.stringify(v))
		else:
			parts.append(str(v))
	return "[" + ", ".join(parts) + "]"


# ── Column helpers ────────────────────────────────────────────────────────────

func _str(cols: Array, h: Dictionary, key: String) -> String:
	if not h.has(key):
		return ""
	var idx: int = h[key]
	if idx >= cols.size():
		return ""
	return str(cols[idx]).strip_edges()


## Record tanpa isi sama sekali (mis. baris terakhir file).
func _is_blank_record(cols: Array) -> bool:
	return cols.is_empty() or (cols.size() == 1 and str(cols[0]).strip_edges().is_empty())


func _fail(msg: String) -> Dictionary:
	_errors.append(msg)
	return {"success": false, "errors": _errors.duplicate()}
