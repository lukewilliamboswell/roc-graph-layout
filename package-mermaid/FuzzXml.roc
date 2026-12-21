## Lightweight XML well-formedness check shared by Mermaid SVG fuzz targets.
FuzzXml :: {}.{

	## Whether text is well-formed XML of the shape `Svg` writes: balanced
	## elements with quoted attributes, character data without raw `<` or bare
	## `&`, only known entities, and no characters XML cannot hold.
	well_formed : List(U8) -> Try({}, Str)
	well_formed = |bytes| {
		var $stack = []
		var $i = 0
		var $error = Ok({})
		var $root_closed = False
		while $i < bytes.len() and $error == Ok({}) {
			c = bytes.get($i) ?? 0
			if c < 0x20 and c != '\n' {
				$error = Err("control character")
			} else if c == 0xEF and (bytes.get($i + 1) ?? 0) == 0xBF and (bytes.get($i + 2) ?? 0) >= 0xBE {
				$error = Err("U+FFFE or U+FFFF")
			} else if c == '&' {
				match entity_len(bytes, $i) {
					Ok(len) => {
						$i = $i + len - 1
					}
					Err(_) => {
						$error = Err("bare ampersand")
					}
				}
			} else if c == '>' {
				$error = Err("raw >")
			} else if c == '<' {
				if $root_closed {
					$error = Err("content after the root element")
				} else {
					tag = read_tag(bytes, $i)
					match tag {
						Err(why) => {
							$error = Err(why)
						}
						Ok(t) => {
							if t.closing {
								match $stack.last() {
									Ok(open) if open == t.name => {
										$stack = $stack.drop_last(1)
										if $stack.is_empty() {
											$root_closed = True
										}
									}
									_ => {
										$error = Err("unbalanced closing tag")
									}
								}
							} else if !t.empty {
								$stack = $stack.append(t.name)
							}
							$i = t.end - 1
						}
					}
				}
			} else if !$root_closed and $stack.is_empty() and c != '\n' and c != ' ' {
				$error = Err("text outside the root element")
			}
			$i = $i + 1
		}
		match $error {
			Err(why) => Err(why)
			Ok({}) => if ($stack.is_empty() and $root_closed) Ok({}) else Err("unclosed element")
		}
	}
}

## Length of a known entity reference at `i`.
entity_len : List(U8), U64 -> Try(U64, [Unknown])
entity_len = |bytes, i| {
	known = ["&amp;", "&lt;", "&gt;", "&quot;", "&apos;"]
	found = known.find_first(|e| bytes.drop_first(i).take_first(e.to_utf8().len()) == e.to_utf8())
	match found {
		Ok(e) => Ok(e.to_utf8().len())
		Err(_) => Err(Unknown)
	}
}

## A start, end or empty-element tag at `i`: its name, and the index just
## past its `>`. Attribute values must be quoted and hold no `<` or bare `&`.
read_tag : List(U8), U64 -> Try({ name : List(U8), closing : Bool, empty : Bool, end : U64 }, Str)
read_tag = |bytes, start| {
	closing = (bytes.get(start + 1) ?? 0) == '/'
	var $i = if (closing) start + 2 else start + 1
	name_start = $i
	while $i < bytes.len() and is_name_byte(bytes.get($i) ?? 0) {
		$i = $i + 1
	}
	name = bytes.sublist({ start: name_start, len: $i - name_start })
	var $error = if (name.is_empty()) Err("tag without a name") else Ok({})
	var $done = False
	var $empty = False
	while !$done and $error == Ok({}) {
		c = bytes.get($i) ?? 0
		if $i >= bytes.len() {
			$error = Err("unterminated tag")
		} else if c == '>' {
			$done = True
			$i = $i + 1
		} else if c == '/' and (bytes.get($i + 1) ?? 0) == '>' and !closing {
			$done = True
			$empty = True
			$i = $i + 2
		} else if c == ' ' and !closing {
			$i = $i + 1
			attr_start = $i
			while $i < bytes.len() and is_name_byte(bytes.get($i) ?? 0) {
				$i = $i + 1
			}
			if $i == attr_start or (bytes.get($i) ?? 0) != '=' or (bytes.get($i + 1) ?? 0) != '"' {
				$error = Err("malformed attribute")
			} else {
				$i = $i + 2
				while $i < bytes.len() and (bytes.get($i) ?? 0) != '"' and $error == Ok({}) {
					v = bytes.get($i) ?? 0
					if v == '<' {
						$error = Err("< in an attribute value")
					} else if v == '&' {
						match entity_len(bytes, $i) {
							Ok(len) => {
								$i = $i + len - 1
							}
							Err(_) => {
								$error = Err("bare ampersand in an attribute value")
							}
						}
					} else if v < 0x20 {
						$error = Err("control character in an attribute value")
					}
					$i = $i + 1
				}
				if $i >= bytes.len() {
					$error = Err("unterminated attribute value")
				}
				$i = $i + 1
			}
		} else {
			$error = Err("unexpected byte in a tag")
		}
	}
	match $error {
		Err(why) => Err(why)
		Ok({}) => Ok({ name, closing, empty: $empty, end: $i })
	}
}

is_name_byte : U8 -> Bool
is_name_byte = |c| (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '-' or c == ':'

## The XML checker accepts an escaped ampersand and a self-closing path.
expect FuzzXml.well_formed("<svg a=\"1\">\n<path d=\"M0 0\"/>\n<text>a &amp; b</text>\n</svg>\n".to_utf8()) == Ok({})

## A bare ampersand invalidates the drawing.
expect FuzzXml.well_formed("<svg><text>a & b</text></svg>".to_utf8()) != Ok({})

## The closing tag must match the open element.
expect FuzzXml.well_formed("<svg><text>a</svg>".to_utf8()) != Ok({})
