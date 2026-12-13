import 'dart:typed_data';

/// The real type of an upload from its first bytes (never trust the file name or claimed type).
String? sniffContentType(Uint8List bytes) {
  bool starts(List<int> magic) =>
      bytes.length >= magic.length &&
      Iterable<int>.generate(magic.length).every((i) => bytes[i] == magic[i]);
  if (starts([0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (starts([0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (starts([0x25, 0x50, 0x44, 0x46])) return 'application/pdf';
  return null;
}
