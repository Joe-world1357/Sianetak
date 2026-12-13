import 'dart:math';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/util/file_sniff.dart';
import '../../../firebase/cloud/ctx.dart';
import '../domain/media_models.dart';

enum MediaPurpose { requestPhoto, technicianDocument }

/// Private files. On the free Firebase plan there is no Cloud Storage, so each photo is kept
/// as a small compressed file inside its own Firestore document (about 800 KB at most) that
/// only the owner, administrators and, for request photos, the people working on the request
/// can read.
abstract class MediaRepository {
  Future<UploadedMedia> upload(MediaPurpose purpose, PickedImage file);
  Future<void> remove(String id);
  Future<Uint8List> fetch(String id);
}

class FirebaseMediaRepository implements MediaRepository {
  FirebaseMediaRepository(this._db, this._uid);

  final FirebaseFirestore _db;
  final String? Function() _uid;
  final Map<String, Uint8List> _cache = {};

  static final _random = Random.secure();
  static const _alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';

  @override
  Future<UploadedMedia> upload(
    MediaPurpose purpose,
    PickedImage file,
  ) => guarded(() async {
    final uid =
        _uid() ??
        (throw const ApiException(code: 'UNAUTHENTICATED', statusCode: 401));
    final type = sniffContentType(file.bytes);
    if (type == null) {
      throw const ApiException(code: 'UNSUPPORTED_FILE_TYPE', statusCode: 415);
    }
    if (file.bytes.length > AppRules.maxPhotoBytes) {
      throw const ApiException(code: 'FILE_TOO_LARGE', statusCode: 413);
    }
    final id = List.generate(
      24,
      (_) => _alphabet[_random.nextInt(_alphabet.length)],
    ).join();
    await _db.doc('media/$id').set({
      'ownerId': uid,
      'purpose': purpose == MediaPurpose.requestPhoto
          ? 'request_photo'
          : 'technician_document',
      'contentType': type,
      'byteSize': file.bytes.length,
      'data': Blob(file.bytes),
      'createdAt': FieldValue.serverTimestamp(),
    });
    _cache[id] = file.bytes;
    return UploadedMedia(
      id: id,
      contentType: type,
      byteSize: file.bytes.length,
    );
  });

  @override
  Future<void> remove(String id) => guarded(() async {
    try {
      await _db.doc('media/$id').delete();
    } on FirebaseException catch (e) {
      // Already attached to a request (or gone): nothing to remove.
      if (e.code != 'permission-denied') rethrow;
    }
    _cache.remove(id);
  });

  @override
  Future<Uint8List> fetch(String id) => guarded(() async {
    final cached = _cache[id];
    if (cached != null) return cached;
    DocumentSnapshot<Map<String, dynamic>> snap;
    try {
      snap = await _db.doc('media/$id').get(Ctx.server);
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        throw const ApiException(code: 'MEDIA_NOT_FOUND', statusCode: 404);
      }
      rethrow;
    }
    final data = snap.data()?['data'];
    if (data is! Blob) {
      throw const ApiException(code: 'MEDIA_NOT_FOUND', statusCode: 404);
    }
    return _cache[id] = data.bytes;
  });
}
