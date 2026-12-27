import 'dart:typed_data';

Uint8List androidProbeElfFixture({
  int flags1 = 0,
  int flags = 0,
  String? dependency,
}) {
  final elf = ByteData(512);
  const le = Endian.little;
  void u16(int address, int value) => elf.setUint16(address, value, le);
  void u32(int address, int value) => elf.setUint32(address, value, le);
  void u64(int address, int value) => elf.setUint64(address, value, le);
  elf.setUint32(0, 0x7f454c46);
  elf.setUint8(4, 2);
  elf.setUint8(5, 1);
  u16(16, 3);
  u64(32, 64);
  u16(54, 56);
  u16(56, 2);
  u32(64, 1);
  u64(96, elf.lengthInBytes);
  u32(120, 2);
  u64(128, 192);
  u64(152, 112);
  var cursor = 192;
  void dynamicEntry(int tag, int value) {
    u64(cursor, tag);
    u64(cursor + 8, value);
    cursor += 16;
  }

  dynamicEntry(0x6ffffffb, flags1);
  dynamicEntry(30, flags);
  if (dependency != null) {
    dynamicEntry(1, 0);
    dynamicEntry(5, 320);
    dynamicEntry(10, dependency.length + 1);
    elf.buffer.asUint8List().setAll(320, dependency.codeUnits);
  }
  dynamicEntry(0, 0);
  return elf.buffer.asUint8List();
}
