import 'dart:convert';
import 'dart:typed_data';

/// One message in the wire format of Protocol Buffers, read by the numbers
/// of its fields. Fields nobody asks for are passed over, as a service adds
/// new ones without a word.
class WireMessage {
  WireMessage._(this._fields);

  /// Throws a [FormatException] for bytes that are no message.
  factory WireMessage.parse(List<int> bytes) {
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final fields = <int, List<Object>>{};
    var at = 0;

    int varint() {
      var value = 0;
      for (var shift = 0; shift < 64; shift += 7) {
        if (at >= data.length) throw const FormatException('Cut off');
        final byte = data[at++];
        value |= (byte & 0x7f) << shift;
        if (byte < 0x80) return value;
      }
      throw const FormatException('Number without an end');
    }

    Uint8List take(int length) {
      if (length < 0 || length > data.length - at) {
        throw const FormatException('Cut off');
      }
      return Uint8List.sublistView(data, at, at += length);
    }

    while (at < data.length) {
      final tag = varint();
      final field = tag >>> 3;
      if (field == 0) throw const FormatException('No such field');
      final value = switch (tag & 7) {
        0 => varint(),
        1 => take(8),
        2 => take(varint()),
        5 => take(4),
        _ => throw const FormatException('No such kind'),
      };
      (fields[field] ??= []).add(value);
    }
    return WireMessage._(fields);
  }

  final Map<int, List<Object>> _fields;

  bool has(int field) => _fields.containsKey(field);

  Iterable<Uint8List> _all(int field) =>
      _fields[field]?.whereType<Uint8List>() ?? const [];

  /// The last one counts, as the format has it.
  Uint8List bytes(int field) => _all(field).lastOrNull ?? Uint8List(0);

  String text(int field) => utf8.decode(bytes(field), allowMalformed: true);

  Iterable<String> texts(int field) =>
      _all(field).map((bytes) => utf8.decode(bytes, allowMalformed: true));

  int number(int field) => _fields[field]?.whereType<int>().lastOrNull ?? 0;

  /// A number the service writes with its sign folded into the lowest bit.
  int signed(int field) {
    final value = number(field);
    return (value >>> 1) ^ -(value & 1);
  }

  bool flag(int field) => number(field) != 0;

  /// Empty when the field is not there.
  WireMessage message(int field) => WireMessage.parse(bytes(field));

  Iterable<WireMessage> messages(int field) =>
      _all(field).map(WireMessage.parse);
}

/// Writes a message field by field.
class WireWriter {
  final _bytes = BytesBuilder(copy: false);

  void _varint(int value) {
    var rest = value;
    while (rest & ~0x7f != 0) {
      _bytes.addByte(rest & 0x7f | 0x80);
      rest >>>= 7;
    }
    _bytes.addByte(rest);
  }

  void number(int field, int value) {
    _varint(field << 3);
    _varint(value);
  }

  void bytes(int field, List<int> value) {
    _varint(field << 3 | 2);
    _varint(value.length);
    _bytes.add(value);
  }

  void text(int field, String value) => bytes(field, utf8.encode(value));

  void message(int field, void Function(WireWriter message) write) {
    final inner = WireWriter();
    write(inner);
    bytes(field, inner.take());
  }

  Uint8List take() => _bytes.takeBytes();
}
